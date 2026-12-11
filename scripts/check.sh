#!/usr/bin/env bash
# The gates, one subcommand each. CI calls the same subcommands, so a green local run means a green pipeline.
#
#     scripts/check.sh fast        # format, lint, string tables, build, unit tests, script tests (the pre-push hook)
#     scripts/check.sh all         # every gate that runs on Linux
#     scripts/check.sh <gate> ...  # format lint strings build test scripts coverage tsan asan analyze periphery adr lintorama spool xcode uitest
#                                  # device devicetest release archive upload shots trailer clips
#
# Each build variant (coverage, TSan, ASan, analyze) gets its own --scratch-path, so switching between them never
# rebuilds the plain debug tree. `.agents/context/commands.md` explains when to run which.

set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"

# This machine runs a lot besides Knit, so every build here is a considerate neighbour: at most $SWIFT_JOBS
# compilers at a time, at low CPU priority, the way the shared CI runners' containers are capped (.agents/rules/build-and-test.md).
# Raise them for one run with SWIFT_JOBS=16 KNIT_NICE=0 when the machine is otherwise idle.
swift_jobs=${SWIFT_JOBS:-8}
jobs=(-j "$swift_jobs")
# CI points SwiftPM's shared cache of package clones into the workspace (relative to it, or absolute), where its cache
# can keep it, so every scratch path below (.build, .build-cov, …) clones the dependencies from disk, not the network.
if [ -n "${KNIT_SWIFTPM_CACHE:-}" ]; then
	jobs+=(--cache-path "$KNIT_SWIFTPM_CACHE")
fi
if [ "${KNIT_NICE:-10}" != 0 ]; then
	renice -n "${KNIT_NICE:-10}" -p $$ >/dev/null 2>&1 || true
fi

# The cores this run may use: its CPU affinity, or fewer when its cgroup has a CPU quota, as the CI runners' containers
# do (`cpus = "8"`), which `nproc` cannot see.
available_cores() {
	local cores quota period
	cores=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)
	if read -r quota period 2>/dev/null <"/sys/fs/cgroup$(sed -n 's/^0:://p' /proc/self/cgroup 2>/dev/null)/cpu.max" &&
		[ "$quota" != max ]; then
		quota=$(((quota + period - 1) / period))
		((quota < cores)) && cores=$quota
	fi
	echo "$cores"
}

swift_sources=(Package.swift Sources Tests Fuzz/Package.swift Fuzz/Sources)

# SwiftLint looks for SourceKit beside the `swift` binary, which under swiftly is a proxy rather than the
# toolchain. Ask the compiler where its resources live instead.
if [ "$(uname -s)" = Linux ] && [ -z "${LINUX_SOURCEKIT_LIB_PATH:-}" ]; then
	resources=$(swift -print-target-info | python3 -c 'import json, sys; print(json.load(sys.stdin)["paths"]["runtimeResourcePath"])')
	LINUX_SOURCEKIT_LIB_PATH=$(readlink -f "$resources/..")
	export LINUX_SOURCEKIT_LIB_PATH
fi

step() { printf '\n== %s\n' "$*"; }

gate_format() {
	step "swift-format lint --strict"
	# `--parallel` keeps every file it lints open until the run ends. The tree has passed the 1024 descriptors of a
	# login shell's or Docker's soft limit, where it fails with "Unable to open", so lift it to the hard limit.
	ulimit -n "$(ulimit -Hn)" 2>/dev/null || true
	swift format lint --strict --recursive --parallel "${swift_sources[@]}"
}

gate_lint() {
	step "swiftlint lint --strict"
	swiftlint lint --strict --quiet
}

gate_build() {
	step "swift build (warnings are errors)"
	mkdir -p .build
	swift build "${jobs[@]}" --build-tests --only-use-versions-from-resolved-file 2>&1 | tee .build/build.log
	no_warnings .build/build.log
}

# Fails when the build that logged $1 warned in this repository's own code. -warnings-as-errors cannot promote a warning
# about a call into an API marked @preconcurrency: PhotosPicker's @Sendable label warned in every Xcode build and built
# anyway, until 2026-10-03 (ADR 2026-09.jgs6). Warnings from the packages we depend on, checked out under a .build
# directory, are theirs to fix.
no_warnings() {
	local found
	found=$(grep -E '^/[^ ]+:[0-9]+:[0-9]+: warning:' "$1" | grep -v -E '/\.build[^/]*/' | sort -u) || true
	if [ -n "$found" ]; then
		printf '%s\n' "$found" >&2
		echo "the build warned in this repository's code: fix the cause" >&2
		return 1
	fi
}

gate_test() {
	step "swift test"
	# Swift Testing appends -swift-testing to the name: CI reads .build/xunit-swift-testing.xml.
	swift test "${jobs[@]}" --disable-xctest --only-use-versions-from-resolved-file --xunit-output .build/xunit.xml
}

gate_coverage() {
	# The longest Linux gate, and often run while the machine has other work: it takes half the cores it may use, or
	# $KNIT_COVERAGE_CORES, for its compilers (never more than $SWIFT_JOBS) and llvm-cov. `swift test` runs one test
	# binary at a time, and each runs one test at a time, as said below.
	local cores=${KNIT_COVERAGE_CORES:-$(($(available_cores) / 2))}
	((cores < 1)) && cores=1
	local compilers=$((cores < swift_jobs ? cores : swift_jobs))
	step "coverage floors ($cores cores)"
	# One test at a time: the coverage counters are plain, and two tests running the same function lose increments. A
	# branch's count is often derived (a guard's fall-through is the entry count less the else count), so a lost
	# increment turned a branch run 5 times in 20,938 calls into 0 and failed a 100% floor on one runner but not
	# another (2026-11-16, AckSync.swept). One test can still run two engines at once, and did (2026-11-22, 2026-12-11,
	# MeshEngine.clearOversizePhotos), so KNIT_ATOMIC_COVERAGE also makes the counters atomic (Package.swift).
	KNIT_ATOMIC_COVERAGE=1 SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 swift test -j "$compilers" "${jobs[@]:2}" --disable-xctest \
		--only-use-versions-from-resolved-file --enable-code-coverage --scratch-path .build-cov
	python3 scripts/coverage-gate.py --scratch-path .build-cov --threads "$cores"
}

gate_tsan() {
	step "swift test --sanitize=thread"
	# As many tests at once as there are cores. Unbounded, every test starts at once and its time limit runs from then,
	# so under TSan's slowdown a test of milliseconds waited ~500 s behind the heavy ones and failed its one minute, no
	# report raised (CI on 2026-11-27, 11-29 and 12-11). A test's limit runs from when it is let in.
	SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$(available_cores) swift test "${jobs[@]}" --disable-xctest --only-use-versions-from-resolved-file --sanitize=thread --scratch-path .build-tsan
}

gate_asan() {
	step "swift test --sanitize=address"
	# The suppressions file hides one Swift Testing leak and says why; keep every other leak fatal.
	LSAN_OPTIONS="suppressions=$PWD/scripts/lsan-suppressions.txt:print_suppressions=0" \
		swift test "${jobs[@]}" --disable-xctest --only-use-versions-from-resolved-file --sanitize=address --scratch-path .build-asan
}

gate_analyze() {
	step "swiftlint analyze (one run per module)"
	# The compiler log must come from a fresh build, or SwiftLint sees no invocations to analyze.
	rm -rf .build-analyze
	local log=.build-analyze.log
	swift build "${jobs[@]}" -v --only-use-versions-from-resolved-file --scratch-path .build-analyze >"$log" 2>&1
	# The Linux override keeps `import Foundation`, which SourceKit misattributes here, and leaves out the Apple-only
	# modules and the one SourceKit crashes on; the file says why. The modules it leaves out get no run here.
	local configs=(--config .swiftlint.yml) skipped=()
	if [[ "$(uname -s)" == Linux ]]; then
		configs+=(--config scripts/swiftlint-analyze-linux.yml)
		mapfile -t skipped < <(sed -n 's|^  - \.\./Sources/||p' scripts/swiftlint-analyze-linux.yml)
	fi
	# SourceKit keeps every file's compiler instance, and the ten Clang modules it holds open, until the run ends.
	# Docker's soft limit of 1024 descriptors runs out a hundred files in, so lift it to the hard limit.
	ulimit -n "$(ulimit -Hn)" 2>/dev/null || true
	# One run over every module passed 28 GB and was killed (2026-10-19), so each module gets a run of its own, whose
	# compiler instances go when it ends. SwiftLint analyzes all `included` names whatever directories it is given (and
	# a child config's `included` adds to its parent's), but takes files as given, so each run names its module's files.
	# `unused_declaration` weighs only internal and private declarations, which nothing outside their module can use, so
	# a module's own run sees every use that counts.
	local module name file files output result analyzed status=0
	for module in "$root"/Sources/*/; do
		name=$(basename "$module")
		[[ " ${skipped[*]:-} " == *" $name "* ]] && continue
		# Absolute paths, as the compiler log names them: SwiftLint finds no arguments for a relative path, skips the
		# file and passes. So the run reports how many files it analyzed, and a count short of the module's fails.
		files=()
		while IFS= read -r file; do files+=("$file"); done < <(find "$module" -name '*.swift' | sort)
		((${#files[@]})) || continue
		echo "-- $name"
		result=0
		output=$(swiftlint analyze "${configs[@]}" --strict --compiler-log-path "$log" "${files[@]}" 2>&1) || result=$?
		grep -v -E "no such module|^[[:space:]]+(import|\^)|^Analyzing Swift files|^(Collecting|Analyzing) '|^Done analyzing" \
			<<<"$output" || true
		analyzed=$(sed -n -E 's/^Done analyzing!.* in ([0-9]+) files?\.$/\1/p' <<<"$output")
		if ((result == 0)) && [ "${analyzed:-0}" != "${#files[@]}" ]; then
			echo "swiftlint analyzed ${analyzed:-0} of $name's ${#files[@]} files" >&2
			result=1
		fi
		((result == 0)) || status=$result
	done
	return "$status"
}

gate_periphery() {
	step "periphery scan"
	if ! command -v periphery >/dev/null 2>&1; then
		echo "periphery is not installed; .agents/context/toolchain.md has the Linux build steps" >&2
		return 1
	fi
	# Swift Build writes the index store to .build/out, which Periphery does not look for by default.
	swift build "${jobs[@]}" --build-tests --only-use-versions-from-resolved-file
	local stores=(--index-store-path .build/out) excludes=()
	if [ "$(uname -s)" = Darwin ]; then
		# The host build compiles the app to an empty module, so the Mac also reads the index of the iPhone build
		# `check.sh xcode` leaves (CI runs that gate first). KnitBlueZ is Linux's to judge: its callers compile only
		# there, and on a Mac its D-Bus names all read as unused.
		if [ ! -d "$xcode_index" ]; then
			echo "no iPhone index at $xcode_index: run scripts/check.sh xcode periphery" >&2
			return 1
		fi
		stores+=(--index-store-path "$xcode_index")
		excludes=(--report-exclude 'Sources/KnitBlueZ/**' --report-exclude 'Tests/KnitBlueZTests/**')
	fi
	# A property of an Equatable type is read by its synthesized ==, which Periphery does not see.
	periphery scan --quiet --strict --retain-public --retain-equatable-properties "${stores[@]}" "${excludes[@]}"
}

# The spool plane against the reference daemon (ADR 2026-11.adrq, P5), never part of fast or all: two meshes over a test
# `ws://` socket, at the daemon's proof of work. It runs only when KNIT_SPOOL_URL names a daemon on this machine's loopback,
# which `scripts/spool-daemons.sh start` prints with the optional private, second and 24-bit daemons.
gate_spool() {
	step "spool daemon suite"
	if [ -z "${KNIT_SPOOL_URL:-}" ]; then
		echo "skipped: KNIT_SPOOL_URL is unset, so no daemon was dialled (eval \"\$(scripts/spool-daemons.sh start)\" sets it)" >&2
		return 0
	fi
	local name
	for name in KNIT_SPOOL_URL_2 KNIT_SPOOL_PRIVATE_URL KNIT_SPOOL_HEAVY_URL; do
		[ -n "${!name:-}" ] || echo "$name is unset: its case is skipped"
	done
	swift test "${jobs[@]}" --disable-xctest --only-use-versions-from-resolved-file --filter 'SpoolDaemon'
}

gate_adr() {
	step "ADR router is in sync"
	python3 scripts/adr.py index --check
}

# The app's string tables match the copy catalog (scripts/strings.py): a stale table would show old English on the phone.
gate_strings() {
	step "string tables match the copy catalog"
	python3 -I scripts/strings.py --check
}

# The scripts' own tests: symbolicate.py's, with the Mac's tools stubbed, so they run here.
gate_scripts() {
	step "script tests"
	python3 -m unittest discover -s scripts -p 'test_*.py'
}

gate_lintorama() {
	step "lintorama (markdown, YAML, shell, editorconfig)"
	# A worktree's .git is a file naming the main checkout's Git dir, so mount that at its host path too. Only when
	# git names one: docker would otherwise create an empty, root-owned directory there.
	local gitdir mounts=()
	if gitdir=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
		mounts=(-v "$gitdir":"$gitdir")
	fi
	docker run --rm -v "$root":/code "${mounts[@]}" zaventh/lintorama:7
}

# Only the Objective-C runtime calls these, so only Package.swift's -ObjC keeps them in the app. Without the
# restore ones, iOS stops Knit the moment Bluetooth is allowed; without the write one, the doorbell wakes Knit
# and nothing answers it.
check_delegates() {
	local selector
	for selector in centralManager:willRestoreState: peripheralManager:willRestoreState: \
		centralManager:didDiscoverPeripheral:advertisementData:RSSI: peripheralManager:didOpenL2CAPChannel:error: \
		peripheralManager:didReceiveWriteRequests:; do
		if ! grep -q -a -F "$selector" "$1"; then
			echo "$1 lacks the delegate method $selector: is -ObjC still in the Knit target's linkerSettings?" >&2
			return 1
		fi
	done
}

# The Xcode project, on the Mac only (ADR 2026-09.de8f): XcodeGen generates App/Knit.xcodeproj from
# App/project.yml. The project resolves its packages into a Package.resolved of its own, which is never committed,
# so seed it with the root package's pins; each build then forbids resolution and checks they held.
xcode_project() {
	if [ "$(uname -s)" != Darwin ]; then
		echo "this gate needs Xcode; run it on the Mac: scripts/mac.sh run scripts/check.sh $*" >&2
		return 1
	fi
	xcodegen generate --spec App/project.yml --quiet
	mkdir -p "$(dirname "$xcode_resolved")"
	cp Package.resolved "$xcode_resolved"
	xcode_pretty=(cat)
	if command -v xcbeautify >/dev/null 2>&1; then
		xcode_pretty=(xcbeautify --quiet)
	fi
}

xcode_resolved=App/Knit.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
xcode_app=.build-xcode/Build/Products/Debug-iphoneos/Knit.app
xcode_release_app=.build-xcode/Build/Products/Release-iphoneos/Knit.app
# The App Store build (ADR 2026-10.8cy5): the archive, and what exporting it leaves here.
xcode_archive=.build-xcode/Knit.xcarchive
xcode_export=.build-xcode/export
# Each archive's dSYMs, zipped under its version and build, where the next archive leaves them: a saved crash or hang
# report reads only against the dSYM of the build that failed (ADR 2026-10.qhsv). CI's release:testflight points this
# at a folder of the job's own and keeps it as an artifact.
xcode_dsyms=${KNIT_DSYM_DIR:-.build-xcode/dsyms}
# Xcode indexes while it builds; Periphery reads this store for the app's own code.
xcode_index=.build-xcode/Index.noindex/DataStore
# Each gate names its scheme: Knit for the app and the Simulator's UI tests, KnitDevice for the iPhone's device tests,
# KnitShots for the store's screenshots and video.
xcode_common=(-project App/Knit.xcodeproj -derivedDataPath .build-xcode -jobs "$swift_jobs" -disableAutomaticPackageResolution)
xcode_build=("${xcode_common[@]}" -configuration Debug)
xcode_release=("${xcode_common[@]}" -configuration Release)

# What every iPhone build must hold: the committed pins, App/Info.plist's version keys, KnitBLE's delegates and the photo
# model. The app is $1, or else the Debug build's.
check_xcode_app() {
	local app=${1:-$xcode_app}
	python3 - "$xcode_resolved" "$app/Info.plist" <<'PY'
import json, plistlib, sys
def pins(path):
	return {p["identity"]: p["state"] for p in json.load(open(path))["pins"]}
if pins(sys.argv[1]) != pins("Package.resolved"):
	sys.exit(f"{sys.argv[1]} drifted from Package.resolved: the app built other package versions")
built, ours = (plistlib.load(open(path, "rb")) for path in (sys.argv[2], "App/Info.plist"))
for key in ("CFBundleShortVersionString", "CFBundleVersion"):
	if built.get(key) != ours[key]:
		sys.exit(f"the Xcode build's {key} is {built.get(key)!r}, App/Info.plist's is {ours[key]!r}: "
			"update MARKETING_VERSION or CURRENT_PROJECT_VERSION in App/project.yml")
PY
	# Every build carries the relays' background refresh (ADR 2026-11.adrq, G3a and G6b): App/Info.plist
	# lists Bluetooth's two background modes and `fetch`, exactly, and the identifier RelayBackgroundRefresh registers, which
	# BGTaskScheduler traps without. A lost Bluetooth mode would leave a backgrounded Knit with no links, and App Review
	# refuses a mode an app declares and doesn't use.
	python3 - "$app/Info.plist" Sources/Knit/App/RelayBackgroundRefresh.swift <<'PY'
import plistlib, re, sys
info = plistlib.load(open(sys.argv[1], "rb"))
identifier = re.search(r'static let identifier = "([^"]+)"', open(sys.argv[2]).read()).group(1)
modes = sorted(info.get("UIBackgroundModes", []))
if modes != ["bluetooth-central", "bluetooth-peripheral", "fetch"]:
	sys.exit(f"{sys.argv[1]} declares background modes {modes!r}, not Bluetooth's two and fetch (ADR 2026-11.adrq, G6b)")
if info.get("BGTaskSchedulerPermittedIdentifiers") != [identifier]:
	sys.exit(f"{sys.argv[1]} lists {info.get('BGTaskSchedulerPermittedIdentifiers')!r}, not [{identifier!r}]: BGTaskScheduler would trap (ADR 2026-11.adrq, G3a)")
PY
	check_string_tables "$app"
	# A Debug build keeps the app's code in Knit.debug.dylib, and Knit is a launcher for it.
	if [ -f "$app/Knit.debug.dylib" ]; then
		check_delegates "$app/Knit.debug.dylib"
		# And the pseudolocales, for checking a layout in long text and right to left (scripts/strings.py).
		local locale table
		for locale in en-XA ar-XB; do
			for table in Localizable.strings Localizable.stringsdict InfoPlist.strings; do
				if [ ! -s "$app/$locale.lproj/$table" ]; then
					echo "$app lacks $locale.lproj/$table: a debug build carries the pseudolocales (App/Pseudo)" >&2
					return 1
				fi
			done
		done
		# A debug build carries the demo's faces and voice notes, every one App/DemoMedia holds (ADR 2026-10.2acj).
		if [ "$(find "$app/DemoMedia" \( -name '*.jpg' -o -name '*.aac' \) 2>/dev/null | wc -l)" -ne \
			"$(find App/DemoMedia \( -name '*.jpg' -o -name '*.aac' \) | wc -l)" ]; then
			echo "$app lacks App/DemoMedia's faces or sound: the demo would show initials and no voice notes" >&2
			return 1
		fi
	else
		check_delegates "$app/Knit"
	fi
	# Every build carries the sample chats' photos and voice notes (ADR 2026-11.pydf, ADR 2026-11.9847). Without them the
	# room's flagged photo is an empty post, App Review, who reach the sample through it, find nothing for the filter to
	# hide, and the sample's voice notes are empty messages.
	if [ "$(find "$app/SampleMedia" \( -name '*.jpg' -o -name '*.aac' \) 2>/dev/null | wc -l)" -ne \
		"$(find App/SampleMedia \( -name '*.jpg' -o -name '*.aac' \) | wc -l)" ]; then
		echo "$app lacks App/SampleMedia's photos or voice notes: the sample chats would show none" >&2
		return 1
	fi
	# The content filter's photo model, compiled (ADR 2026-10.rpmq). Without it every photo goes through and nothing says
	# so; its float16 weights come to about 8.6 MB.
	local weights="$app/NSFW.mlmodelc/weights/weight.bin"
	if [ ! -f "$weights" ] || [ $(($(wc -c <"$weights"))) -lt 8000000 ]; then
		echo "$app has no whole NSFW.mlmodelc: the content filter would let every photo through" >&2
		return 1
	fi
	# Its text model, tokenizer and word lists (ADR 2026-10.e4kz), and the name screen's lists (knit-next ADR 2026-11.y4pc).
	# The float16 weights come to about 23 MB, and the tokenizer and the lists are Android's files, byte for byte.
	weights="$app/Toxicity.mlmodelc/weights/weight.bin"
	if [ ! -f "$weights" ] || [ $(($(wc -c <"$weights"))) -lt 20000000 ]; then
		echo "$app has no whole Toxicity.mlmodelc: the content filter would let every message through" >&2
		return 1
	fi
	local file
	for file in ToxicityTokenizer.json Profanity.txt Slurs.txt NameEmbeddable.txt NameExclusions.txt NameAllowed.txt; do
		if ! cmp -s "$app/$file" "App/Models/$file"; then
			echo "$app/$file is missing or is not App/Models/$file: the content filter would screen words without it" >&2
			return 1
		fi
	done
}

# What a store build must hold beyond that (ADR 2026-10.8cy5): no debug-only code, a privacy manifest in the app and in
# every resource bundle, the export-compliance answer, and the iPhone alone. The app is $1.
check_release_app() {
	local app=$1 marker
	check_xcode_app "$app"
	# Strings only debug code holds, each long enough to be stored whole rather than inline: the bridge's queue label
	# (Sources/Knit/Debug/), the demo's launch line (AppEnvironment.demo), the defaults key that keeps a debug build's
	# ratchet switch (Launch.options, ADR 2026-10.5sk9) and its post-quantum switch beside it (the pqxdh contract, §2),
	# the blinded advert writer's defaults key and the line its debug factory logs as it opens the gate
	# (AppEnvironment.blindAdvert), since a store build has the writer, always on, and no switch (ADR 2026-11.prsp's phase 8),
	# and the line KnitBLE logs as the bridge arms its skipped unpublish (BLERadio.skipNextUnpublish, knit/knit-ios#53).
	# Any one here means a debug path ships.
	for marker in app.getknit.knit.bridge "running the demo on seeded stores in memory" debug.launch.ratchet \
		debug.launch.postQuantum debug.launch.blind "the blinded advert writer is on in this debug build" \
		"ble will skip the next unpublish"; do
		if grep -q -a -F "$marker" "$app/Knit"; then
			echo "$app/Knit holds debug-only code: it contains \"$marker\"" >&2
			return 1
		fi
	done
	# The Release build carries Internet relays, for TestFlight and the App Store (KNIT_RELAYS, ADR 2026-11.adrq, G6b):
	# the line the spool's socket factory logs as it is made (URLSessionSpoolSocketFactory), the relay settings' own (the
	# line their composition logs in AppEnvironment.startRelays, the line a relay invite logs as it opens in
	# Launch.open(url:), the defaults key of the relay list in DefaultsPreferences and the Keychain service of relay
	# addresses in KeychainRelayStore), and the background refresh (the line RelayBackgroundRefresh logs as it registers,
	# its identifier and BackgroundTasks' own classes). Each must be in the binary: a missing one means a part was dropped.
	for marker in "spool sockets are on in this build" "internet relays are on in this build" \
		"a relay invite opened in this build" debug.spool.relays app.getknit.knit.spool-relay \
		"relay refresh is on in this build" app.getknit.knit.relays.refresh BGTaskScheduler BGAppRefreshTaskRequest; do
		if ! grep -q -a -F "$marker" "$app/Knit"; then
			echo "$app/Knit lacks \"$marker\": the Release build must carry Internet relays (ADR 2026-11.adrq, G6b)" >&2
			return 1
		fi
	done
	# Sending a location ships (ADR 2026-11.j45a): CoreLocation's grant request and service session (DeviceLocation) are in
	# the store build, which also shows these names reach the binary whole. The usage string promises Knit never reads the
	# location in the background, so no background or Always API may: the Always grant, a background activity session or
	# updates, significant changes, visits, or a monitor. `llowsBackgroundLocationUpdates` matches the getter's selector and
	# the setter's (`setAllowsBackgroundLocationUpdates:`) alike.
	for marker in requestWhenInUseAuthorization CLServiceSession; do
		if ! grep -q -a -F "$marker" "$app/Knit"; then
			echo "$app/Knit lacks \"$marker\": the store build can't send a location (ADR 2026-11.j45a)" >&2
			return 1
		fi
	done
	for marker in requestAlwaysAuthorization CLBackgroundActivitySession llowsBackgroundLocationUpdates \
		startMonitoringSignificantLocationChanges startMonitoringVisits CLMonitor; do
		if grep -q -a -F "$marker" "$app/Knit"; then
			echo "$app/Knit holds \"$marker\": Knit promises it never reads the location in the background (ADR 2026-11.j45a)" >&2
			return 1
		fi
	done
	# Post-quantum is off by default in a store build until a later order turns releases on (the pqxdh contract, §2,
	# revision 43). The default is a Bool the compiler inlines, so the gate reads the line logged beside it
	# (LaunchOptions.postQuantumDefaultLine), which each arm of the same #if DEBUG sets: the release arm's line must be in
	# the binary and the debug arm's must not.
	if grep -q -a -F "post-quantum is on by default in this debug build" "$app/Knit" ||
		! grep -q -a -F "post-quantum is off by default in this release build" "$app/Knit"; then
		echo "$app/Knit does not default post-quantum off: a store build must, until releases turn it on (pqxdh, revision 43)" >&2
		return 1
	fi
	check_string_tables "$app"
	# The pseudolocales are a debug build's alone: a store build offers only real languages.
	if [ -n "$(find "$app" -maxdepth 1 \( -name '*-XA.lproj' -o -name '*-XB.lproj' \) -print -quit)" ]; then
		echo "$app holds a pseudolocale (App/Pseudo), which only a debug build bundles" >&2
		return 1
	fi
	# The demo's faces are a debug build's alone (ADR 2026-10.2acj): their licence doesn't reach a store build.
	if [ -e "$app/DemoMedia" ]; then
		echo "$app holds DemoMedia, the demo's faces, which only a debug build bundles" >&2
		return 1
	fi
	python3 - "$app" <<'PY'
import pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
info = plistlib.load(open(app / "Info.plist", "rb"))
if info.get("ITSAppUsesNonExemptEncryption") is not False:
	sys.exit(f"{app}/Info.plist lacks ITSAppUsesNonExemptEncryption = NO: Knit's encryption is iOS's CryptoKit (ADR 2026-10.nwt2)")
if not info.get("NSLocationWhenInUseUsageDescription"):
	sys.exit(f"{app}/Info.plist lacks NSLocationWhenInUseUsageDescription: iOS refuses Send Your Location's grant without it (ADR 2026-11.j45a)")
for key in ("NSLocationAlwaysAndWhenInUseUsageDescription", "NSLocationAlwaysUsageDescription"):
	if key in info:
		sys.exit(f"{app}/Info.plist holds {key}: Knit never reads the location in the background (ADR 2026-11.j45a)")
if "location" in info.get("UIBackgroundModes", []):
	sys.exit(f"{app}/Info.plist declares the location background mode: Knit never reads the location in the background (ADR 2026-11.j45a)")
# The background modes and the refresh's identifier are check_xcode_app's: Bluetooth's two and `fetch`, exactly, since
# the Release build carries the relays' background refresh (ADR 2026-10.8cy5, ADR 2026-11.adrq, G6b).
# Link previews fetch over HTTPS alone (ADR 2026-11.hcvg); an exception to App Transport Security would let a looser
# connection through.
if "NSAppTransportSecurity" in info:
	sys.exit(f"{app}/Info.plist holds NSAppTransportSecurity: link previews fetch over HTTPS alone, with no exception (ADR 2026-11.j45a)")
if not info.get("NSMicrophoneUsageDescription"):
	sys.exit(f"{app}/Info.plist lacks NSMicrophoneUsageDescription: iOS ends Knit when a voice note asks for the microphone (ADR 2026-11.9847)")
if info.get("UIDeviceFamily") != [1]:
	sys.exit(f"{app} is built for device families {info.get('UIDeviceFamily')}, not the iPhone alone (ADR 2026-10.kedu)")
# GRDB and swift-crypto each bring a manifest in a resource bundle; App/PrivacyInfo.xcprivacy is the app's own.
for place in [app, *sorted(app.glob("*.bundle"))]:
	path = place / "PrivacyInfo.xcprivacy"
	if not path.is_file():
		sys.exit(f"{place} has no PrivacyInfo.xcprivacy")
	manifest = plistlib.load(open(path, "rb"))
	if manifest.get("NSPrivacyTracking") is not False or manifest.get("NSPrivacyTrackingDomains"):
		sys.exit(f"{path} declares tracking")
print(f"{app.name}: no debug code; privacy manifests in the app and {len(list(app.glob('*.bundle')))} bundles")
PY
}

# The signed app $1 claims getknit.app's contact links (ADR 2026-10.tpr5): App/Knit.entitlements' associated domains
# reached its signature. A profile without Associated Domains fails the signing before this, and an unsigned build
# carries no entitlements at all.
check_associated_domains() {
	local signed status=0
	signed=$(mktemp)
	codesign -d --entitlements - --xml "$1" 2>/dev/null >"$signed"
	python3 - "$1" "$signed" <<'PY' || status=$?
import plistlib, sys
app, path = sys.argv[1:]
key = "com.apple.developer.associated-domains"
wanted = plistlib.load(open("App/Knit.entitlements", "rb"))[key]
data = open(path, "rb").read()
signed = plistlib.loads(data).get(key) if data else None
if signed != wanted:
	sys.exit(f"{app} is signed with associated domains {signed}, while App/Knit.entitlements names {wanted}")
print(f"{app}: associated domains {wanted}")
PY
	rm -f "$signed"
	return "$status"
}

# The app's English tables, which scripts/strings.py writes from the copy catalog, land in every build, current: iOS shows a
# table's English over the code's, so a stale table would show old words.
check_string_tables() {
	local app=$1 table
	# On the Mac, every translation is also read with CoreFoundation, the phone's own parser, so the placeholder check
	# judges what the phone will read (ADR 2026-12.48ge).
	python3 -I scripts/strings.py --check --phone
	for table in Localizable.strings Localizable.stringsdict InfoPlist.strings; do
		if [ ! -s "$app/en.lproj/$table" ]; then
			echo "$app lacks en.lproj/$table: the app's words would come only from the code, and Weblate's from nowhere" >&2
			return 1
		fi
	done
}

# The unsigned build any Mac can run: the iPhone and the Simulator, into .build-xcode.
gate_xcode() {
	step "xcodebuild App/Knit.xcodeproj (iOS and Simulator, unsigned)"
	xcode_project xcode
	local destination log=.build-xcode/xcode.log
	mkdir -p .build-xcode
	: >"$log"
	for destination in 'generic/platform=iOS' 'generic/platform=iOS Simulator'; do
		xcodebuild "${xcode_build[@]}" -scheme Knit -destination "$destination" CODE_SIGNING_ALLOWED=NO build |
			tee -a "$log" | "${xcode_pretty[@]}"
	done
	check_xcode_app
	# The device tests compile here too, unsigned, so a change that breaks them fails in CI rather than at the phone.
	xcodebuild "${xcode_build[@]}" -scheme KnitDevice -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO \
		build-for-testing | tee -a "$log" | "${xcode_pretty[@]}"
	# So do the store's screenshot walk and video, which only `check.sh shots` and `trailer` run (ADR 2026-10.5u39,
	# ADR 2026-10.g3k9).
	xcodebuild "${xcode_build[@]}" -scheme KnitShots -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO \
		build-for-testing | tee -a "$log" | "${xcode_pretty[@]}"
	no_warnings "$log"
}

# The Release build for the iPhone, unsigned, held to what a store build must hold (ADR 2026-10.8cy5). It needs no
# Keychain, so it runs over ssh, and CI runs it on every pipeline: a debug path that stops compiling out shows here
# rather than at upload.
gate_release() {
	step "xcodebuild App/Knit.xcodeproj (iPhone, Release, unsigned)"
	xcode_project release
	local log=.build-xcode/release.log
	mkdir -p .build-xcode
	xcodebuild "${xcode_release[@]}" -scheme Knit -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build |
		tee "$log" | "${xcode_pretty[@]}"
	no_warnings "$log"
	check_release_app "$xcode_release_app"
}

# The UI tests and the accessibility audit, in the Simulator (MVP item 12): every MVP screen on -seedDemo's stores,
# each through performAccessibilityAudit. The Simulator build signs to run locally, which needs no Keychain, so this
# runs over ssh too. The result bundle keeps each failing audit's screenshot.
#
# CI and a run over ssh each get a Simulator of their own, "Knit CI" and "Knit local", or the one KNIT_SIMULATOR
# names. When they shared one, a local run started during CI's lost its test runner at once, and two of CI's tests
# failed (2026-09-28).
gate_uitest() {
	step "xcodebuild test (UI tests and the accessibility audit, in the Simulator)"
	xcode_project uitest
	local simulator=${KNIT_SIMULATOR:-}
	if [ -z "$simulator" ]; then
		simulator="Knit local"
		[ -n "${CI:-}" ] && simulator="Knit CI"
		simulator_named "$simulator"
	fi
	# KNIT_UI_TESTS narrows the run to one walk while iterating, as KNIT_DEVICE_TESTS does on the iPhone.
	local only=()
	if [ -n "${KNIT_UI_TESTS:-}" ]; then
		only=("-only-testing:$KNIT_UI_TESTS")
	fi
	local results=.build-xcode/uitest.xcresult
	rm -rf "$results"
	# KNIT_UI_LANGUAGES (`en-XA ar-XB`) also walks every screen in Android's pseudolocales, keeping each screen's picture
	# (ADR 2026-12.48ge). It is off unless named: CI's walk is at its time limit (ADR 2026-11.aykf).
	TEST_RUNNER_KNIT_UI_LANGUAGES=${KNIT_UI_LANGUAGES:-} xcodebuild "${xcode_build[@]}" -scheme Knit \
		-destination "platform=iOS Simulator,name=$simulator" "${only[@]}" \
		-resultBundlePath "$results" -collect-test-diagnostics never test | "${xcode_pretty[@]}"
}

# Makes a Simulator named $1 unless one exists, on the newest iOS runtime: the model $2, or an iPhone 18 Pro, the model
# the audit was set on (ADR 2026-09.jcdx).
simulator_named() {
	if ! xcrun simctl list devices available | grep -qF -- "    $1 ("; then
		xcrun simctl create "$1" "${2:-iPhone 18 Pro}" >/dev/null
	fi
}

# The Simulator the store's pictures are taken in, booted afresh: "Knit shots", an iPhone 18 Pro Max, whose 6.9-inch
# screen is the size App Store Connect asks for, so nothing is scaled. Its own, so it never takes CI's or "Knit local".
# The status bar is frozen: 9:41, a full battery, and no cellular or Wi-Fi bars, since Knit needs neither. Each gate sets
# the appearance with `simctl ui`, which a running Simulator draws at once. In this Simulator, XCUIDevice.appearance set
# from a test changed what it reported and nothing it drew: every dark shot came out byte for byte the light one (iOS
# 27.0, 2026-10-07), though KnitUITests' dark walk draws dark in "Knit local".
store_simulator() {
	simulator_named "$1" "iPhone 18 Pro Max"
	xcrun simctl shutdown "$1" 2>/dev/null || true
	xcrun simctl boot "$1"
	xcrun simctl bootstatus "$1" -b >/dev/null
	xcrun simctl status_bar "$1" override --time 9:41 --batteryState discharging --batteryLevel 100 \
		--cellularMode notSupported --wifiBars 0 --dataNetwork hide
}

# The store's screenshots (ADR 2026-10.5u39): KnitShots walks the screens the listing shows on the marketing scene, in
# light and dark, in store_simulator's Simulator, and each lands in .build-xcode/shots/ as <light|dark>_<shot>.png. The
# walk is built once and run once per appearance. KNIT_SHOTS narrows the run to some of KnitShots' tests by name
# (testChatList testNearby), and KNIT_SHOT_MODES to one appearance (light or dark). Nothing here checks the app, so no
# CI job runs it.
gate_shots() {
	step "xcodebuild test (KnitShots, the store's screenshots, in the Simulator)"
	xcode_project shots
	local simulator=${KNIT_SIMULATOR:-Knit shots}
	store_simulator "$simulator"
	# The KnitShots class alone: the scheme also holds KnitTrailer, which only `trailer` runs.
	local only=(-only-testing:KnitShots/KnitShots) test
	if [ -n "${KNIT_SHOTS:-}" ]; then
		only=()
		for test in $KNIT_SHOTS; do
			only+=("-only-testing:KnitShots/KnitShots/$test")
		done
	fi
	local destination="platform=iOS Simulator,name=$simulator" out=.build-xcode/shots status=0 mode language results
	rm -rf "$out" .build-xcode/shots-*.xcresult
	xcodebuild "${xcode_build[@]}" -scheme KnitShots -destination "$destination" build-for-testing | "${xcode_pretty[@]}"
	# KNIT_SHOT_LANGUAGES adds Android's pseudolocales, en-XA (long text) and ar-XB (right to left), to read each store
	# screen's layout in (ADR 2026-12.48ge); `en` is the store's own.
	for language in ${KNIT_SHOT_LANGUAGES:-en}; do
		for mode in ${KNIT_SHOT_MODES:-light dark}; do
			xcrun simctl ui "$simulator" appearance "$mode"
			results=.build-xcode/shots-$mode-$language.xcresult
			# xcodebuild hands a TEST_RUNNER_ variable to the test runner without its prefix. A shot whose screen never
			# appeared fails its test, and the rest are still worth keeping, so the run goes on to export them.
			TEST_RUNNER_KNIT_SHOT_MODE=$mode TEST_RUNNER_KNIT_SHOT_LANGUAGE=$language xcodebuild "${xcode_build[@]}" \
				-scheme KnitShots -destination "$destination" "${only[@]}" -resultBundlePath "$results" \
				-collect-test-diagnostics never test-without-building | "${xcode_pretty[@]}" || status=$?
			xcrun xcresulttool export attachments --path "$results" --output-path "$out/$mode-$language" >/dev/null
		done
	done
	xcrun simctl ui "$simulator" appearance light
	# The export names each file by a UUID; manifest.json maps it back to the attachment's name, which XCTest suffixes.
	# A heredoc at the margin, so Python's indentation can be tabs, as .editorconfig asks of shell files.
	python3 - "$out" <<'PY'
import json, pathlib, re, shutil, sys
out = pathlib.Path(sys.argv[1])
for manifest in out.glob("*/manifest.json"):
	for test in json.loads(manifest.read_text()):
		for attachment in test["attachments"]:
			name = re.match(r"(?:light|dark)_(?:[a-z]{2}-[A-Z]{2}_)?[a-z-]+", attachment["suggestedHumanReadableName"])
			if name:
				shutil.copy(manifest.parent / attachment["exportedFileName"], out / f"{name[0]}.png")
PY
	local count
	count=$(find "$out" -maxdepth 1 -name "*.png" | wc -l | tr -d " ")
	echo "$count screenshots in $out/"
	return "$status"
}

# The store's video (ADR 2026-10.g3k9): films store_simulator's screen while KnitTrailer plays the user's part in
# `-demoScene trailer`, whose DemoDirector plays everyone else's. Each appearance in KNIT_SHOT_MODES (dark, unless it
# names others) lands in .build-xcode/trailer/ as <mode>_trailer.mov, with <mode>_trailer.marks beside it: the seconds
# at which the test launched the app, opened the room, reached the photo and ended, counted from the recording's first
# change. Both clocks are the Mac's, since a Simulator's processes run on it. Nothing here checks the app, so no CI job
# runs it.
gate_trailer() {
	step "xcodebuild test (KnitTrailer, the store's video, filmed in the Simulator)"
	xcode_project trailer
	local simulator=${KNIT_SIMULATOR:-Knit shots} out=.build-xcode/trailer status=0 mode
	store_simulator "$simulator"
	rm -rf "$out" .build-xcode/trailer-*.xcresult
	mkdir -p "$out"
	xcodebuild "${xcode_build[@]}" -scheme KnitShots -destination "platform=iOS Simulator,name=$simulator" build-for-testing |
		"${xcode_pretty[@]}"
	for mode in ${KNIT_SHOT_MODES:-dark}; do
		film_take "$simulator" "$mode" KnitShots/KnitTrailer "$out" trailer || status=$?
	done
	xcrun simctl ui "$simulator" appearance light
	return "$status"
}

# App Review's clips (ADR 2026-10.yddp): each one a KnitClips test filmed as the trailer is, on a scripted scene of its
# own. KNIT_CLIPS names the clips (all of them unless it says otherwise), each the test's name less its `test`, so
# `block` is testBlock. Each clip and appearance lands in .build-xcode/clips/ as <mode>_<clip>.mov and .marks.
gate_clips() {
	step "xcodebuild test (KnitClips, App Review's clips, filmed in the Simulator)"
	xcode_project clips
	local simulator=${KNIT_SIMULATOR:-Knit shots} out=.build-xcode/clips status=0 mode clip test
	store_simulator "$simulator"
	rm -rf "$out" .build-xcode/clips-*.xcresult
	mkdir -p "$out"
	xcodebuild "${xcode_build[@]}" -scheme KnitShots -destination "platform=iOS Simulator,name=$simulator" build-for-testing |
		"${xcode_pretty[@]}"
	for clip in ${KNIT_CLIPS:-block filter}; do
		# The Mac's bash is 3.2, which has no ${clip^}.
		test=test$(printf %s "${clip:0:1}" | tr '[:lower:]' '[:upper:]')${clip:1}
		for mode in ${KNIT_SHOT_MODES:-dark}; do
			film_take "$simulator" "$mode" "KnitShots/KnitClips/$test" "$out" "$clip" || status=$?
		done
	done
	xcrun simctl ui "$simulator" appearance light
	return "$status"
}

# film_take <simulator> <mode> <test> <out> <name>: films the Simulator while <test> runs in <mode>, into
# <out>/<mode>_<name>.mov, and turns the test's `<name>_marks` attachment into <out>/<mode>_<name>.marks.
#
# simctl's "Recording started" is not the recording's zero: on a still screen its first frame came 4 s later
# (2026-10-08), and the marks with it. So the gate makes the first change itself: it records the home screen in the
# other appearance, waits, switches to the take's, and reads the time. That switch is the first frame after the wait,
# which the builders read as the marks' zero. It is usually the second, but a home screen still drawing its icons as the
# recording starts writes a few frames first (2026-10-10).
film_take() {
	local simulator=$1 mode=$2 test=$3 out=$4 name=$5 status=0 recorder started waited results film
	local destination="platform=iOS Simulator,name=$simulator"
	results=.build-xcode/$(basename "$out")-$name-$mode.xcresult
	film=$out/${mode}_$name.mov
	rm -rf "$results"
	if [ "$mode" = dark ]; then
		xcrun simctl ui "$simulator" appearance light
	else
		xcrun simctl ui "$simulator" appearance dark
	fi
	xcrun simctl io "$simulator" recordVideo --codec=h264 --force "$film" 2>"$out/$mode-$name-record.log" &
	recorder=$!
	waited=0
	until grep -q "Recording started" "$out/$mode-$name-record.log"; do
		if ! kill -0 "$recorder" 2>/dev/null || [ "$waited" -ge 100 ]; then
			cat "$out/$mode-$name-record.log" >&2
			echo "the Simulator's recording never started" >&2
			return 1
		fi
		sleep 0.1
		waited=$((waited + 1))
	done
	sleep 6
	# The switch shows as the command returns, which can take seconds: on 2026-10-10 a clip's marks, read before it,
	# ran 2.3 s late. So the clock is read after, and the command's own time is logged beside the recording's.
	asked=$(python3 -c 'import time; print(time.time())')
	xcrun simctl ui "$simulator" appearance "$mode"
	started=$(python3 -c 'import time; print(time.time())')
	python3 -c "print(f'the appearance switch took {$started - $asked:.2f} s')" >>"$out/$mode-$name-record.log"
	xcodebuild "${xcode_build[@]}" -scheme KnitShots -destination "$destination" "-only-testing:$test" \
		-resultBundlePath "$results" -collect-test-diagnostics never test-without-building |
		"${xcode_pretty[@]}" || status=$?
	# An interrupt is how simctl is told to finish the file.
	kill -INT "$recorder"
	wait "$recorder" || true
	xcrun xcresulttool export attachments --path "$results" --output-path "$out/$mode-$name" >/dev/null
	python3 - "$out/$mode-$name" "$started" "$out/${mode}_$name.marks" "${name}_marks" <<'PY'
import json, pathlib, sys
exported, started, marks, wanted = pathlib.Path(sys.argv[1]), float(sys.argv[2]), pathlib.Path(sys.argv[3]), sys.argv[4]
for test in json.loads((exported / "manifest.json").read_text()):
	for attachment in test["attachments"]:
		if attachment["suggestedHumanReadableName"].startswith(wanted):
			lines = (exported / attachment["exportedFileName"]).read_text().split()
			at = dict(line.split("=") for line in lines)
			marks.write_text("".join(f"{name}={float(when) - started:.2f}\n" for name, when in at.items()))
			print(f"{marks}: " + " ".join(marks.read_text().split()))
PY
	return "$status"
}

# The signed iPhone build (ADR 2026-09.zawh). Signing needs the login Keychain, which only the desktop session has
# unlocked, so xcodebuild runs there through scripts/mac-desktop.sh, from ssh and CI alike. -allowProvisioningUpdates
# lets it renew the team's profile. The team comes from App/Local.xcconfig or $KNIT_DEVELOPMENT_TEAM, and the App
# Store Connect API key that renews it without Xcode's account from signing_key.
gate_device() {
	step "xcodebuild App/Knit.xcodeproj (iPhone, signed in the desktop session)"
	xcode_project device
	local team key
	signing_team
	signing_key
	# An incremental build that fetches a new profile copies it into the app without signing again, which leaves a
	# broken seal (2026-09-28). The objects stay cached, so linking, copying and signing a fresh bundle is cheap.
	rm -rf "$xcode_app"
	scripts/mac-desktop.sh xcodebuild "${xcode_build[@]}" -scheme Knit -destination 'generic/platform=iOS' \
		-allowProvisioningUpdates "${team[@]}" "${key[@]}" build | "${xcode_pretty[@]}"
	check_xcode_app
	codesign --verify --strict --deep "$xcode_app"
	check_associated_domains "$xcode_app"
	# The profile's end date, so a renewal that stopped working shows here days before installs fail.
	security cms -D -i "$xcode_app/embedded.mobileprovision" >"$xcode_app.profile.plist"
	python3 - "$xcode_app.profile.plist" <<'PY'
import datetime, plistlib, sys
profile = plistlib.load(open(sys.argv[1], "rb"))
left = profile["ExpirationDate"].replace(tzinfo=datetime.timezone.utc) - datetime.datetime.now(datetime.timezone.utc)
print(f"signed for team {profile['TeamIdentifier'][0]}; profile {profile['Name']!r} "
	f"covers {len(profile.get('ProvisionedDevices', []))} devices and expires in {left.days} days {left.seconds // 3600} hours")
PY
	rm -f "$xcode_app.profile.plist"
}

# The signing team, into the caller's `team`: the build setting for $KNIT_DEVELOPMENT_TEAM, or nothing when
# App/Local.xcconfig names one, which the project reads itself.
signing_team() {
	team=()
	if [ -n "${KNIT_DEVELOPMENT_TEAM:-}" ]; then
		team=("DEVELOPMENT_TEAM=$KNIT_DEVELOPMENT_TEAM")
	elif ! grep -qs '^DEVELOPMENT_TEAM *= *[A-Z0-9]' App/Local.xcconfig; then
		echo "no signing team: set KNIT_DEVELOPMENT_TEAM, or DEVELOPMENT_TEAM in App/Local.xcconfig" >&2
		return 1
	fi
}

# The App Store Connect API key, into the caller's `key`: xcodebuild's flags for $KNIT_ASC_KEY_ID and
# $KNIT_ASC_ISSUER_ID, or for the same names in App/Local.xcconfig. With them, -allowProvisioningUpdates makes and
# renews profiles without an Xcode account, which the command line lost on 2026-09-28 (ADR 2026-09.zawh). The .p8 is
# $KNIT_ASC_KEY_PATH, or else ~/.appstoreconnect/private_keys/AuthKey_<key id>.p8. With neither name set, the flags
# stay empty and xcodebuild falls back to Xcode's account.
signing_key() {
	key=()
	local id=${KNIT_ASC_KEY_ID:-} issuer=${KNIT_ASC_ISSUER_ID:-} path
	[ -n "$id" ] || id=$(local_setting KNIT_ASC_KEY_ID)
	[ -n "$issuer" ] || issuer=$(local_setting KNIT_ASC_ISSUER_ID)
	if [ -z "$id$issuer" ]; then
		echo "no App Store Connect API key: only Xcode's account can make or renew a profile" >&2
		return 0
	fi
	if [ -z "$id" ] || [ -z "$issuer" ]; then
		echo "an App Store Connect API key needs KNIT_ASC_KEY_ID and KNIT_ASC_ISSUER_ID both" >&2
		return 1
	fi
	path=${KNIT_ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$id.p8}
	if [ ! -r "$path" ]; then
		echo "no App Store Connect API key at $path" >&2
		return 1
	fi
	key=(-authenticationKeyPath "$path" -authenticationKeyID "$id" -authenticationKeyIssuerID "$issuer")
}

# The value App/Local.xcconfig gives the setting $1, or nothing.
local_setting() {
	[ -f App/Local.xcconfig ] || return 0
	sed -n "s/^$1 *= *\([^ ]*\) *\$/\1/p" App/Local.xcconfig | tail -n 1
}

# The iPhone's device tests (KnitDeviceTests): Knit launched live on the phone, on the real radio and permission, with
# the Settings app and SpringBoard driven beside it. Driving the phone needs the maintainer's go-ahead every session
# (.agents/rules/devices.md), so no CI job runs this. The phone is $KNIT_DEVICE, or else the one iPhone the Mac sees
# connected. It stays unlocked for the run, with Auto-Lock off and Settings > Developer > Enable UI Automation on.
# $KNIT_DEVICE_TESTS narrows the run, as in KnitDeviceTests/RadioTests/testBluetoothOffAndOn. Signing, and the
# runner's profile, come from the desktop session and the API key, as gate_device's do.
#
# $KNIT_DEVICE_KEEP_KNIT runs a step that must leave the running Knit alone, such as BackgroundTests for interop.py's
# AND-3 trial: `build` builds for testing and writes an xctestrun without Knit in it, and `1` runs that, installing
# only the runner and opening nothing after. A test run otherwise installs Knit, which ends its process and every link.
gate_devicetest() {
	step "xcodebuild test on the iPhone (KnitDeviceTests, signed in the desktop session)"
	xcode_project devicetest
	local team key
	signing_team
	signing_key
	local udid=${KNIT_DEVICE:-}
	if [ -z "$udid" ]; then
		udid=$(connected_iphone)
	fi
	local only=()
	if [ -n "${KNIT_DEVICE_TESTS:-}" ]; then
		only=("-only-testing:$KNIT_DEVICE_TESTS")
	fi
	case ${KNIT_DEVICE_KEEP_KNIT:-} in
	'' | 0) ;;
	build)
		devicetest_build_keeping_knit "$udid"
		return
		;;
	*)
		devicetest_keeping_knit "$udid" "${only[@]}"
		return
		;;
	esac
	local results=.build-xcode/devicetest.xcresult status=0
	# A fresh bundle for the same broken-seal reason as gate_device's.
	rm -rf "$xcode_app" "$results"
	scripts/mac-desktop.sh xcodebuild "${xcode_build[@]}" -scheme KnitDevice -destination "platform=iOS,id=$udid" \
		-allowProvisioningUpdates "${team[@]}" "${key[@]}" "${only[@]}" -resultBundlePath "$results" test |
		"${xcode_pretty[@]}" ||
		status=$?
	# XCTest ends the apps it launched as the run finishes, which left Knit closed and the mesh down (2026-09-29).
	# Open it again, pass or fail, so the phone runs as interop.py expects.
	if ! xcrun devicectl device process launch --device "$udid" app.getknit.knit.dev >/dev/null; then
		echo "could not open Knit again on $udid: open it on the phone" >&2
	fi
	return "$status"
}

# Where KNIT_DEVICE_KEEP_KNIT=build leaves the device tests' xctestrun with Knit taken out.
keep_knit_xctestrun=.build-xcode/Build/Products/keep-knit.xctestrun

# Builds the device tests for the iPhone $1, signed, and writes $keep_knit_xctestrun: the build's xctestrun without Knit
# among the products a run installs, and with the runner as the tests' target app. A step run from it reaches Knit by
# its bundle id alone.
devicetest_build_keeping_knit() {
	local udid=$1 products=.build-xcode/Build/Products xctestrun
	# A fresh runner, for the broken-seal reason gate_device gives.
	rm -rf "$products"/Debug-iphoneos/KnitDeviceTests-Runner.app "$products"/KnitDevice_*.xctestrun "$keep_knit_xctestrun"
	scripts/mac-desktop.sh xcodebuild "${xcode_build[@]}" -scheme KnitDevice -destination "platform=iOS,id=$udid" \
		-allowProvisioningUpdates "${team[@]}" "${key[@]}" build-for-testing | "${xcode_pretty[@]}"
	xctestrun=$(find "$products" -maxdepth 1 -name 'KnitDevice_*.xctestrun' | head -n 1)
	if [ -z "$xctestrun" ]; then
		echo "build-for-testing left no KnitDevice xctestrun in $products" >&2
		return 1
	fi
	python3 - "$xctestrun" "$keep_knit_xctestrun" <<'PY'
import plistlib, sys
run = plistlib.load(open(sys.argv[1], "rb"))
# Format 2 lists the targets under TestConfigurations; format 1 keys each target at the top.
if "TestConfigurations" in run:
	targets = [target for configuration in run["TestConfigurations"] for target in configuration["TestTargets"]]
else:
	targets = [value for key, value in run.items() if key != "__xctestrun_metadata__" and isinstance(value, dict)]
dropped = 0
for target in targets:
	# xcodebuild wants a target app for UI tests, and installs it: the runner stands in, since it installs anyway.
	target["UITargetAppPath"] = target["TestHostPath"]
	target["UITargetAppBundleIdentifier"] = target["TestHostBundleIdentifier"]
	for key in ("UITargetAppEnvironmentVariables", "UITargetAppCommandLineArguments"):
		target.pop(key, None)
	paths = target.get("DependentProductPaths", [])
	kept = [path for path in paths if not path.endswith("/Knit.app")]
	dropped += len(paths) - len(kept)
	target["DependentProductPaths"] = kept
if not dropped:
	sys.exit(f"{sys.argv[1]} names no Knit.app to leave out: has the xctestrun's format moved?")
plistlib.dump(run, open(sys.argv[2], "wb"))
print(f"{sys.argv[2]}: {len(targets)} test targets, Knit left out of the install")
PY
}

# Runs the device tests named after $1 (the -only-testing flags) from $keep_knit_xctestrun on the iPhone $1, leaving
# Knit as it is: neither installed nor opened after, so a step that sends it to the background leaves it there.
devicetest_keeping_knit() {
	local udid=$1 results=.build-xcode/devicetest.xcresult
	shift
	if [ ! -f "$keep_knit_xctestrun" ]; then
		echo "no $keep_knit_xctestrun: run KNIT_DEVICE_KEEP_KNIT=build scripts/check.sh devicetest first" >&2
		return 1
	fi
	rm -rf "$results"
	scripts/mac-desktop.sh xcodebuild test-without-building -xctestrun "$keep_knit_xctestrun" \
		-destination "platform=iOS,id=$udid" "$@" -resultBundlePath "$results" | "${xcode_pretty[@]}"
}

# The App Store build (ADR 2026-10.8cy5): the Knit scheme archived in Release in the desktop session, held to
# check_release_app, then signed for distribution and exported into .build-xcode/export as an .ipa. Nothing leaves
# the Mac. With the App Store Connect API key, -allowProvisioningUpdates gets the team's Apple Distribution signing and
# makes or renews the profiles for app.getknit.knit, as gate_device's builds do for the .dev id.
gate_archive() {
	step "xcodebuild archive and export (Release, signed for the App Store in the desktop session)"
	archive_and_export export
}

# The same build, uploaded to App Store Connect, where TestFlight picks it up once Apple has processed it. Raise
# CURRENT_PROJECT_VERSION in App/project.yml and App/Info.plist first: App Store Connect refuses a build number it
# already has.
gate_upload() {
	step "xcodebuild archive and upload to App Store Connect (in the desktop session)"
	archive_and_export upload
}

# Archives the app, checks it, then exports it to $1: `export` (an .ipa here) or `upload` (App Store Connect).
archive_and_export() {
	local destination=$1 team key
	xcode_project archive
	signing_team
	signing_key
	local team_id=${KNIT_DEVELOPMENT_TEAM:-$(local_setting DEVELOPMENT_TEAM)}
	rm -rf "$xcode_archive" "$xcode_export"
	mkdir -p "$xcode_export"
	scripts/mac-desktop.sh xcodebuild "${xcode_release[@]}" -scheme Knit -destination 'generic/platform=iOS' \
		-archivePath "$xcode_archive" -allowProvisioningUpdates "${team[@]}" "${key[@]}" archive | "${xcode_pretty[@]}"
	check_release_app "$xcode_archive/Products/Applications/Knit.app"
	keep_dsyms
	# Xcode leaves the build number alone: the one in App/Info.plist is the one App Store Connect sees.
	python3 - "$destination" "$team_id" >"$xcode_export/ExportOptions.plist" <<'PY'
import plistlib, sys
destination, team = sys.argv[1:]
sys.stdout.buffer.write(plistlib.dumps({
	"method": "app-store-connect",
	"destination": destination,
	"teamID": team,
	"signingStyle": "automatic",
	"manageAppVersionAndBuildNumber": False,
	"uploadSymbols": True,
}))
PY
	# Packaging runs /usr/bin/rsync, macOS's openrsync, which starts its other end as the first `rsync` on the PATH.
	# Homebrew's rsync 3 refuses openrsync's --extended-attributes, and the export failed with "Copy failed"
	# (2026-10-03), so the export runs with /usr/bin first.
	PATH="/usr/bin:$PATH" scripts/mac-desktop.sh xcodebuild -exportArchive -archivePath "$xcode_archive" -exportPath "$xcode_export" \
		-exportOptionsPlist "$xcode_export/ExportOptions.plist" -allowProvisioningUpdates "${key[@]}" | "${xcode_pretty[@]}"
	if [ "$destination" = export ]; then
		check_store_ipa "$xcode_export/Knit.ipa" "$team_id"
	fi
}

# Zips the archive's dSYMs into $xcode_dsyms as knit-ios-<version>-<build>-dSYMs.zip, which scripts/symbolicate.py
# reads as it is. A second archive of one build replaces its zip; any other build's stays.
keep_dsyms() {
	local plist=$xcode_archive/Info.plist version build zip
	version=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleShortVersionString' "$plist")
	build=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleVersion' "$plist")
	zip=$xcode_dsyms/knit-ios-$version-$build-dSYMs.zip
	mkdir -p "$xcode_dsyms"
	rm -f "$zip"
	ditto -c -k --norsrc --keepParent "$xcode_archive/dSYMs" "$zip"
	echo "kept the dSYMs of $version ($build) in $zip"
}

# The exported .ipa is $1: its app must carry a sound seal and an App Store profile for team $2, which names no devices,
# and must not be debuggable, which only a development build is.
check_store_ipa() {
	local unpacked=$xcode_export/unpacked status=0
	rm -rf "$unpacked"
	ditto -x -k "$1" "$unpacked"
	local app=$unpacked/Payload/Knit.app
	codesign --verify --strict --deep "$app"
	check_associated_domains "$app"
	codesign -d --entitlements - --xml "$app" 2>/dev/null >"$unpacked/entitlements.plist"
	security cms -D -i "$app/embedded.mobileprovision" >"$unpacked/profile.plist"
	python3 - "$unpacked/entitlements.plist" "$unpacked/profile.plist" "$2" <<'PY' || status=$?
import plistlib, sys
entitlements, profile = (plistlib.load(open(path, "rb")) for path in sys.argv[1:3])
if entitlements.get("get-task-allow"):
	sys.exit("the exported app is debuggable (get-task-allow): it was signed for development, not the App Store")
if profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices"):
	sys.exit(f"the exported app's profile {profile['Name']!r} is not an App Store profile: it names devices")
if profile["TeamIdentifier"] != [sys.argv[3]]:
	sys.exit(f"the exported app is signed for team {profile['TeamIdentifier']}, not {sys.argv[3]}")
print(f"Knit.ipa: signed for the App Store by team {sys.argv[3]}, profile {profile['Name']!r}")
PY
	rm -rf "$unpacked"
	return "$status"
}

# The UDID of the one physical iPhone the Mac sees connected; none, or more than one, fails and names what it saw.
connected_iphone() {
	local list status=0
	list=$(mktemp)
	xcrun devicectl list devices --json-output "$list" >/dev/null
	python3 - "$list" <<'PY' || status=$?
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [
	d for d in devices
	if d["hardwareProperties"].get("reality") == "physical"
	and d["hardwareProperties"].get("deviceType") == "iPhone"
	and d["connectionProperties"].get("tunnelState") == "connected"
]
if len(phones) != 1:
	names = [f"{d['deviceProperties'].get('name')} ({d['hardwareProperties'].get('udid')})" for d in phones]
	sys.exit(f"want one connected iPhone, the Mac sees {len(phones)}: {names}; set KNIT_DEVICE to its UDID")
print(phones[0]["hardwareProperties"]["udid"])
PY
	rm -f "$list"
	return "$status"
}

run() {
	for gate in "$@"; do
		"gate_$gate"
	done
}

case "${1:-fast}" in
fast) run format lint strings build test scripts ;;
all) run format lint strings adr build test scripts coverage tsan asan analyze lintorama ;;
format | lint | strings | build | test | scripts | coverage | tsan | asan | analyze | periphery | adr | lintorama | spool | xcode | uitest | \
	device | devicetest | release | archive | upload | shots | trailer | clips) run "$@" ;;
*)
	echo "usage: $0 [fast|all|format|lint|strings|build|test|scripts|coverage|tsan|asan|analyze|periphery|adr|lintorama|spool|xcode|uitest|device|devicetest|release|archive|upload|shots|trailer|clips]" >&2
	exit 2
	;;
esac
