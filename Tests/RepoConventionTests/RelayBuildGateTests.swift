import Foundation
import Testing

/// Internet relays reach only a build compiled with `KNIT_RELAYS` (ADR 2026-11.adrq, P5, P6 and G6b), which `Package.swift`
/// defines for `Knit` and `KnitSpoolNet` alone; on `feat/relay-beta` it is set in every configuration, so the TestFlight beta's
/// Release build carries relays. `KnitSpoolNet` is linked by the `Knit` target and its own tests alone and exported by no
/// product, every file of it opens with the gate, the app's one import of it and its one composition line sit inside it, and
/// so does every relay path in the app. What stays a debug build's alone stays inside `#if DEBUG`: the demo's relays, the
/// cleartext `ws://` dial, and Diagnostics' test identities, which overwrite the Keychain's identity. The release gate
/// requires each relay marker, and nothing under `Sources/` names the test socket or the stub server.
@Suite struct RelayBuildGateTests {
    /// The compile-time condition.
    private static let gate = "KNIT_RELAYS"
    /// What only tests may name: the daemon suite's socket and raw connection, and the adapter suite's stub.
    private static let testOnly = ["SpoolTestSocket", "SpoolTestTCP", "SpoolDaemonLine", "StubServer", "Loopback"]
    /// The strings only relay code holds, each with the one file that holds it, which `check_release_app` requires in a
    /// Release build: the factory's line, the relay settings' composition line, an opened invite's line, the relay list's
    /// defaults key, the relay addresses' Keychain service, and the background refresh's line and identifier.
    private static let markers = [
        ("spool sockets are on in this build", "Sources/KnitSpoolNet/URLSessionSpoolSocketFactory.swift"),
        ("internet relays are on in this build", "Sources/Knit/App/AppEnvironment+Relays.swift"),
        ("a relay invite opened in this build", "Sources/Knit/App/Launch.swift"),
        ("debug.spool.relays", "Sources/Knit/Platform/DefaultsPreferences.swift"),
        ("app.getknit.knit.spool-relay", "Sources/Knit/Platform/KeychainRelayStore.swift"),
        ("relay refresh is on in this build", "Sources/Knit/App/RelayBackgroundRefresh.swift"),
        ("app.getknit.knit.relays.refresh", "Sources/Knit/App/RelayBackgroundRefresh.swift"),
    ]
    /// What in the app reaches relays: each line naming one must sit inside `#if KNIT_RELAYS`.
    private static let relayNames = [
        "import KnitSpoolNet", "URLSessionSpoolSocketFactory", "InternetRelaySection(", ".relayPrompts(", "requestedRelayInvite = ",
        "startRelays(", "spoolSockets(log:", "KeychainRelayStore(", "RelayIntake.isInviteLink", "RelayBackgroundRefresh.",
        "liveWithRelays(", "refreshScheduler = ", "refreshRelays(", "PlatformRefreshScheduler(",
    ]
    /// What in the app must stay a debug build's even where relays compile: the demo's relays and the identity minter.
    private static let debugNames = ["demoWithRelays(", "keyStore.write("]

    @Test func onlyTheAppTargetAndItsOwnTestsLinkKnitSpoolNetAndNoProductExportsIt() throws {
        let targets = try PackageManifest.targets()
        #expect(targets["KnitSpoolNet"] != nil, "the manifest was read")
        let dependents = Set(targets.filter { $0.value.contains("KnitSpoolNet") }.keys)
        #expect(dependents == ["Knit", "KnitSpoolNetTests"])
        #expect(!PackageManifest.closure(of: "KnitAppCore", in: targets).contains("KnitSpoolNet"), "the platform-free app core never")
        let products = try RepoFiles.text("Package.swift").components(separatedBy: "\n").filter { line in
            line.contains(".library(") || line.contains(".executable(")
        }
        #expect(!products.isEmpty && products.allSatisfy { !$0.contains(#""KnitSpoolNet""#) }, "no product exports KnitSpoolNet")
    }

    /// `Package.swift` sets the gate for the app and the socket alone, and on this branch in every configuration: the
    /// TestFlight beta's Release build carries relays (ADR 2026-11.adrq, G6b).
    @Test func thePackageSetsTheGateForTheAppAndTheSocketAlone() throws {
        let lines = try RepoFiles.text("Package.swift").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.filter { $0.hasPrefix("let relays:") } == [#"let relays: [SwiftSetting] = [.define("KNIT_RELAYS")]"#])
        let calls = try PackageManifest.targetCalls()
        #expect(calls["Knit"] != nil && calls["KnitSpoolNet"] != nil, "the manifest was read")
        let gated = Set(calls.filter { $0.value.contains("+ relays") }.keys)
        #expect(gated == ["Knit", "KnitSpoolNet"])
        #expect(calls.values.allSatisfy { !$0.contains("KNIT_RELAYS") }, "no target defines the gate by hand")
    }

    @Test func everyFileOfKnitSpoolNetOpensWithTheGate() throws {
        let files = try PackageManifest.swiftFiles(under: RepoFiles.root.appendingPathComponent("Sources/KnitSpoolNet"))
        #expect(!files.isEmpty)
        for path in files {
            let code = try RepoFiles.text(path).components(separatedBy: "\n").first { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("//")
            }
            #expect(code?.hasPrefix("#if \(Self.gate)") == true, "\(path) opens with \(code ?? "nothing") rather than #if \(Self.gate)")
        }
    }

    /// Only a build that carries relays reaches the factory: the app imports `KnitSpoolNet` and makes its factory in one place
    /// each, inside the gate, the line with link previews' `seam_url_loading` disable before it, and every other relay path in
    /// the app sits inside the gate too. The demo's relays and the identity minter sit inside `#if DEBUG` as well.
    @Test func onlyABuildThatCarriesRelaysReachesTheFactoryOrTheRelaySettings() throws {
        let files = try PackageManifest.swiftFiles(under: RepoFiles.root.appendingPathComponent("Sources/Knit"))
        var imports = 0
        var factories = 0
        var debugSeen: Set<String> = []
        for path in files {
            let lines = try RepoFiles.text(path).components(separatedBy: "\n")
            let gated = Self.compiledOnly(under: Self.gate, lines)
            let debug = Self.debugOnly(lines)
            for (index, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for name in Self.relayNames where line.contains(name) {
                    #expect(gated[index], "\(path):\(index + 1) names \(name) outside #if \(Self.gate)")
                }
                for name in Self.debugNames where line.contains(name) {
                    #expect(debug[index], "\(path):\(index + 1) names \(name) outside #if DEBUG")
                    debugSeen.insert(name)
                }
                imports += line.contains("import KnitSpoolNet") ? 1 : 0
                if line.contains("URLSessionSpoolSocketFactory(") {
                    factories += 1
                    #expect(index > 0 && lines[index - 1].contains("swiftlint:disable:next seam_url_loading"), "\(path):\(index + 1)")
                }
            }
        }
        #expect(imports == 1 && factories == 1, "one import and one composition line: \(imports), \(factories)")
        #expect(debugSeen == Set(Self.debugNames), "the walk found each debug-only name")
    }

    /// A Release build offers no test identities: the live composition's one non-nil replacer is a debug build's, and its
    /// `#else` passes `nil`, which `DiagnosticsModel.mintsIdentities` reads as no minting.
    @Test func aReleaseBuildPassesNoIdentityReplacer() throws {
        let home = "Sources/Knit/App/AppEnvironment.swift"
        let lines = try RepoFiles.text(home).components(separatedBy: "\n")
        let debug = Self.debugOnly(lines)
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let replacers = trimmed.indices.filter { trimmed[$0].hasPrefix("let replace: IdentityReplacer? =") }
        try #require(replacers.count == 2, "one replacer per arm in \(home)")
        let nils = replacers.filter { trimmed[$0] == "let replace: IdentityReplacer? = nil" }
        #expect(nils.count == 1 && !debug[nils[0]], "the release arm's replacer is nil")
        #expect(replacers.filter { !nils.contains($0) }.allSatisfy { debug[$0] }, "the minting replacer is a debug build's")
        #expect(trimmed.contains { $0.contains("liveWithRelays(") && $0.contains("replace: replace)") }, "the arm's replacer reaches it")
    }

    /// The cleartext `ws://` dial stays a debug build's in both of its layers: the factory's flag and `AcceptedSpoolURL`'s.
    @Test func cleartextStaysADebugBuildsInBothLayers() throws {
        let layers = [
            ("Sources/KnitSpoolNet/URLSessionSpoolSocketFactory.swift", "true", "false"),
            (
                "Sources/KnitWire/Spool/AcceptedSpoolURL.swift", "self.init(raw, allowCleartext: allowCleartext, debugBuild: true)",
                "self.init(raw, allowCleartext: allowCleartext, debugBuild: false)"
            ),
        ]
        for (home, on, off) in layers {
            let lines = try RepoFiles.text(home).components(separatedBy: "\n")
            let debug = Self.debugOnly(lines)
            let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
            let onLines = trimmed.indices.filter { trimmed[$0] == on }
            let offLines = trimmed.indices.filter { trimmed[$0] == off }
            try #require(onLines.count == 1 && offLines.count == 1, "one arm of each in \(home)")
            #expect(debug[onLines[0]] && !debug[offLines[0]], "\(home): cleartext on under DEBUG alone")
        }
    }

    @Test func theReleaseGateRequiresEveryMarkerAndOnlyItsFileHoldsIt() throws {
        let script = try RepoFiles.text("scripts/check.sh")
        let release = try #require(script.range(of: "check_release_app() {"))
        let body = script[release.upperBound...]
        let required = try #require(body.range(of: #"for marker in "spool sockets are on in this build""#))
        let requiredLoop = body[required.lowerBound...].prefix { $0 != ";" }
        let forbidden = try #require(body.range(of: "for marker in app.getknit.knit.bridge"))
        let forbiddenLoop = body[forbidden.lowerBound...].prefix { $0 != ";" }
        #expect(body[required.upperBound...].contains(#"if ! grep -q -a -F "$marker""#), "the relay loop fails on a missing marker")
        let sources = try PackageManifest.swiftFiles(under: RepoFiles.root.appendingPathComponent("Sources"))
        for (marker, home) in Self.markers {
            #expect(requiredLoop.contains(marker), "check_release_app requires \(marker)")
            #expect(!forbiddenLoop.contains(marker), "check_release_app no longer forbids \(marker)")
            #expect(marker.utf8.count > 15, "stored whole, not inside the instructions: \(marker)")
            let lines = try RepoFiles.text(home).components(separatedBy: "\n")
            let gated = Self.compiledOnly(under: Self.gate, lines)
            let places = lines.indices.filter { lines[$0].contains("\"\(marker)\"") }
            #expect(!places.isEmpty && places.allSatisfy { gated[$0] }, "\(home) holds \(marker) inside #if \(Self.gate)")
            for path in sources where path != home {
                #expect(try !RepoFiles.text(path).contains("\"\(marker)\""), "\(path) holds \(marker)")
            }
        }
    }

    @Test func nothingUnderSourcesNamesTheTestSocketOrTheStub() throws {
        let sources = try PackageManifest.swiftFiles(under: RepoFiles.root.appendingPathComponent("Sources"))
        #expect(sources.contains("Sources/KnitSpoolNet/URLSessionSpoolSocketFactory.swift"), "the walk found the sources")
        for path in sources {
            let text = try RepoFiles.text(path)
            for name in Self.testOnly {
                #expect(!text.contains(name), "\(path) names \(name)")
            }
        }
    }

    /// The readers themselves: a line counts inside a condition's `#if` branch, at any depth, and not in its `#else`; the gate's
    /// reader also takes it as one term of an `&&`.
    @Test func theConditionReadersFollowNestingAndElse() {
        let lines = ["a", "#if os(iOS)", "b", "#if DEBUG", "c", "#if canImport(X)", "d", "#endif", "#else", "e", "#endif", "f", "#endif"]
        let debug = Self.debugOnly(lines)
        #expect(lines.indices.filter { debug[$0] }.map { lines[$0] } == ["c", "#if canImport(X)", "d", "#endif"])
        let gated = ["#if KNIT_RELAYS && canImport(Darwin)", "a", "#if DEBUG", "b", "#else", "c", "#endif", "#else", "d", "#endif", "e"]
        let relays = Self.compiledOnly(under: Self.gate, gated)
        #expect(gated.indices.filter { relays[$0] }.map { gated[$0] } == ["a", "#if DEBUG", "b", "#else", "c", "#endif"])
        #expect(Self.compiledOnly(under: Self.gate, ["#if KNIT_RELAYSX", "a", "#endif"]) == [false, false, false])
    }

    /// For each line, whether it compiles only under `DEBUG`: inside an `#if DEBUG` branch, however deep, short of its `#else`.
    static func debugOnly(_ lines: [String]) -> [Bool] {
        reader(lines) { $0 == "#if DEBUG" }
    }

    /// For each line, whether it compiles only where `condition` is set: inside an `#if` whose condition is `condition` or
    /// has it as one term of an `&&`, however deep, short of its `#else`.
    static func compiledOnly(under condition: String, _ lines: [String]) -> [Bool] {
        reader(lines) { line in
            line.dropFirst(4).components(separatedBy: "&&").contains { $0.trimmingCharacters(in: .whitespaces) == condition }
        }
    }

    private static func reader(_ lines: [String], opens: (String) -> Bool) -> [Bool] {
        var stack: [Bool] = []
        return lines.map { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#if ") {
                let inside = stack.contains(true)
                stack.append(opens(line))
                return inside
            }
            if line.hasPrefix("#else") || line.hasPrefix("#elseif") {
                if !stack.isEmpty {
                    stack[stack.count - 1] = false
                }
                return stack.contains(true)
            }
            if line.hasPrefix("#endif") {
                let inside = stack.contains(true)
                _ = stack.popLast()
                return inside
            }
            return stack.contains(true)
        }
    }
}
