# Roadmap

What is in flight, what is next, and what is deferred on purpose. **Don't start a deferred item without
explicit direction.** Update this file in the change that ships an item.

## In flight

- **The MVP** (`.agents/specs/mvp.md`). P0 is done: the repo, the gates and CI are in place, spikes (a),
  (b), (c), (d) and (f) passed, and `main` is pushed to the GitLab project `knit/knit-ios`, whose
  `knit-local` runner is registered and online. Spike (e) passed against the Pixel 3: Android finds the BlueZ
  advert, dials the LE CoC listener and completes the two-way HELLO, and the advert comes back after each
  link (`.agents/context/linux-peer.md`).
- **P1, the wire (`KnitWire`):** the CBOR codec, every MVP wire type, link records, HELLO, DIGEST, the advert
  and the id and text rules are in. All 57 knit-next golden vectors round-trip, and 33 typed fixtures
  encode to Kotlin's exact bytes. Line coverage is 98 %, and each of the three libFuzzer harnesses ran ten
  minutes clean on 2026-09-25. Done.
- **P2, crypto and identity (`KnitCrypto`):** bundles, node ids, identity keys and their store, signing,
  v1 DM seal and open, the safety number, aliases and the device tag are in, with the RFC vectors and every
  knit-next golden. Line coverage is 97 %. A2's keyed vectors pass, the safety number among them, and
  knit-next verifies and opens the frames this port emits. Done: A2 merged, and the vectors are pinned to
  knit-next `a87d2255` (2026-09-30; nothing they hold moved since `1f3befcd`).
- **P3, the mesh engine (`KnitMesh`, `KnitStore`):** done on 2026-09-25, pending the maintainer's review.
  - **Link layer:** the `LinkManager` behind a `Radio` protocol, with A1's admission rules (ADR 2026-09.6es2).
  - **Router and custody:** flooding and custody under Android's quotas, with the rules in one `CustodyRules`
    the SQL store will share (ADR 2026-09.p6nb).
  - **The rest of the engine:** profiles, room ticks and DM receipts, key recovery with parking, message
    requests, and the pending-key outbox.
  - **Engine and driver:** the engine is synchronous behind one `Mesh` actor (ADR 2026-09.gq84), and wire ids
    key every map by their bytes (ADR 2026-09.jc2x).
  - **Tests:** the MVP cases of knit-next's `MeshRouterTest`, `ForwardSyncTest`, `ForwardRepositoryTest`,
    `ForwardDaoTest`, `AckSyncTest`, `KeyExchangeTest` and `PendingInboundTest` are ported. Line coverage is
    100 % in both targets, and the suite is clean under TSan and ASan.
  - **Still owed:** the mesh lab, deferred below; P3's exit is these gates instead.
- **P4, the Linux peer (`KnitBlueZ`, `KnitPeer`, `knit-peer`):** built on 2026-09-25 (ADR 2026-09.5ftc).
  - **The radio:** BlueZ over libdbus on one `poll` thread, with the advert, the scan and LE CoC sockets on
    `hci1` only. The `ios` profile serves the GATT payload (ADR 2026-09.xzpt).
  - **The peer:** JSON-lines control, `deny-link`, `keygen` windows and `scan`. `scripts/interop.py` drives
    checklist L through knit-next's debug bridge.
  - **Tests:** a fake BlueZ on a peer-to-peer bus and Unix sockets run the whole radio in CI. Coverage is 90 %
    in `KnitBlueZ` and 99 % in `KnitPeer`, and both suites are clean under TSan and ASan.
  - **Checklist L so far** (the Pixel 3, `.agents/context/linux-peer.md` has the runs):
    - **`android` profile against Android 2.7:** 12 of 12 in both dial orders, and 14 of 14 with a blank peer
      name and a photo on the Pixel. That covers alias parity both ways and FILE records tolerated (the avatar's
      3 records discarded, the link kept).
    - **`ios` profile against Android 2.7:** the refusal reproduces (`interop.py refusal`).
    - **`ios` profile against A1:** on the reviewed branch, 14 of 14 below the Pixel's id and 13 of 13 above it,
      and the stale-link replacement held (`interop.py replace`, 9 of 9). On merged `main`, 13 of 13 in each
      order, and the 30 s hold refused early second dials and then let one replace the link; the two-process
      rig's shared ACL still drops some runs afterwards (`.agents/context/linux-peer.md`).
  - **Found on the way:** bluetoothd holds every LE link after its channels close, which blocked the advert; the
    radio now releases links itself. The `ios` profile no longer re-registers its advert when only the digest
    cue moves (`.agents/context/linux-peer.md`, "What P4 found").
    - **The Moto G on merged A1:** admitted in both orders, but it lost everything the peer sent after the profile
      in 3 of 3 checks with 8192-byte SDUs, and passed with `--send-mtu 247`, so the radio now writes 247-byte
      SDUs by default (the maintainer, 2026-09-26). The iPhone reads those, and writes 2,570-byte SDUs.
  - **Custody convergence:** a newcomer took ten minutes to converge on a stranger's backlog, on both platforms.
    knit-next's fix (ADR 2026-09.9xuu) serves profiles first and parks a whole custody quota per sender;
    `CustodySync` and `PendingInbound` mirror it. It merged unchanged as `aeba5382` on 2026-09-26, and the pin
    moved there. Done.
  - **A backlog whose key the carrier lost (2026-09-27):** in `android-rings` the Pixel 3 served 81 frames a fresh
    peer could not read, because it no longer held a signed copy of their senders' profiles. knit-next's fix (ADR
    2026-09.g64k) keeps the signed frame each pin came from and sends a sender's key ahead of their backlog. This
    port mirrors it in schema v2, `KeyExchange` and `CustodySync`. Against the Pixel 3 on that build,
    `android-rings` now converges custody first, and it passed 10 of 10 with all 796 live ids held in 501 s
    (`.agents/context/linux-peer.md`, "What the carrier's kept keys showed"). The fix merged as knit-next
    `06f2040e` (2026-09-27), matching the mirror. It is on knit-next's `origin/main`, and the pin moved past it on
    2026-09-28.
  - **Digests queue behind a back-fill (2026-09-27):** a post the Pixel 3 sent once custody matched took 6.5
    minutes to reach the peer on `hci1`. It was not lost. It waited behind about ten 20 KB digests the Pixel
    had queued during the 9-minute back-fill, since both platforms then queued a digest every 60 s whatever
    was already queued (`.agents/context/linux-peer.md`, "Why the frames were late"). Both now keep at most
    one digest waiting per link (knit-next's ADR 2026-09.tjfb, this port's ADR 2026-09.3ch7), which took the
    Pixel's post from 393 s to 133 s. knit-next's side merged as `11b91371` (2026-09-27), is on its
    `origin/main`, and the pin moved past it on 2026-09-28. Open: what the socket already holds, which the slot
    cannot reach; shallow paced writes or a smaller digest record would close it.
  - **The relay line (2026-09-26):** rehearsed with a second peer on `hci0`, shared (`--shared-adapter`), on the
    maintainer's go-ahead. `interop.py relay` passed 16 of 16: posts and DMs crossed peer A both ways, and the three
    custody sets converged (`.agents/context/linux-peer.md`, "What the relay line showed").
  - **The soak (2026-09-26):** `scripts/soak.py` ran 8.1 hours against the four lab phones in range, driving
    none of them. The peer's `status` now reports the size of each in-memory table, so the run could show them
    level off.
    - **Passed:** no crash, memory flat after the first hour, custody and the SeenSet bounded, and every post
      ticked and every DM delivered.
    - **Found:** bluetoothd cut 127 of 213 links, 30 s after a phone rotated its address
      (`.agents/context/linux-peer.md`, "What the soak found"). Ticks were slower than the MVP's 5 s.
    - **Room traffic both ways (2026-09-26):** `interop.py soak --extras` ran MVP item 11's hour against the Pixel
      3 and passed 11 of 12. There was no drop, crash or growth on our side, and reactions, typing cues, photos
      and DMs were handled. The miss was 21 room ticks lost when the Pixel's controller ended two links
      (`.agents/context/linux-peer.md`, "What the both-ways soak showed").
    - **`TemporaryTimeout = 0`:** set on 2026-09-26. The radio now forgets quiet devices itself, since bluetoothd
      no longer does and the pile power-cycled both adapters through the desktop's Bluetooth applet. A night
      rerun started that evening, `.build/soak/current`.
  - **The GATT read (2026-09-26):** in the `ios` profile the peer reads the payload of a UUID-only advert and sets
    `FLAG_DIALS_GATT_PEERS`, so it can dial an iPhone. It reads on rules in `KnitMesh`'s `GattPayloads`, which
    KnitBLE will share (ADR 2026-09.xzpt, amended). Only the fake BlueZ has served it a payload so far; the first
    real one will be the Mac's or the iPhone's.
- **P5, the store (`KnitStoreSQL`):** built on 2026-09-26 (ADR 2026-09.nyya).
  - **The stores:** every `KnitStore` protocol on GRDB 7.11.1: custody, peers, messages, accepted
    conversations and our own profile, in one `knit.sqlite` under Data Protection and out of backups.
  - **Schema v1 is frozen:** literal SQL, `STRICT` tables, and every string a UTF-8 `BLOB`, because GRDB cuts
    a bound `String` at its first NUL. `SchemaTests` pins the migrations and the schema each leaves.
  - **Found on the way:** `CustodyRules` removed evicted ids through a `Set<String>` and matched groups with
    `==`, so ids Swift calls equal could change what the overall trim kept. Both now compare by bytes.
  - **Tests:** the custody and repository contract suites run against the memory and SQL stores alike. Line
    coverage is 99 %. The SQL stores are not wired into anything yet: the app composes them in P6.
  - **The backup flag holds on the Mac:** `theDirectoryIsExcludedFromBackups` checks it on Darwin, and passed
    in `test:macos` (2026-09-28).
  - **The protection class holds on the iPhone:** the database's directory and files are all
    `completeUntilFirstUserAuthentication` (`interop.py iphone-reboot`, 2026-09-28).
- **P6, the app (`KnitAppCore`, `Knit`, `KnitBLE`):** begun on 2026-09-26.
  - **`KnitAppCore`:** one `AppSession` over the mesh, and a view model for every MVP screen: onboarding, the
    chat list and its status line, a thread with its composer, message requests, both profiles, Settings,
    About and Diagnostics. Diagnostics shows per-peer clock skew, and in a debug build mints an identity inside
    a node id window. The notification policy lives here too, with Android's collision-aware labels
    (`PeerLabelIndex`) and `-seedDemo`'s seed and radio. Line coverage is 99 %.
  - **The copy catalog:** every string in `Copy`, through `product-language-editor` and `humanizer` (ADR
    2026-09.ycza).
  - **`Knit`:** the SwiftUI screens, the Keychain key store (a reinstall keeps its identity, ADR 2026-09.tkww),
    local notifications, the unified log and the composition root, with `-seedDemo`.
  - **`KnitBLE`:** the CoreBluetooth radio, with GATT reads on `GattPayloads`' rules.
  - **The mesh for the app:** it reports the radio's state, stops and starts again on the same radio, marks a
    peer verified, and stores list each thread's newest message.
  - **Block (2026-10-03):** presentation only, as on Android: a blocked person's messages stop at delivery and are
    still carried, relayed and ticked (ADR 2026-10.5wgg). Since 2026-11-01 their name, status and photo stay as they
    were at the block, their face is their initial, and their photo is not fetched; an unblock brings their newest
    profile back (ADR 2026-11.y793, knit-ios #37).
  - **Delete (2026-10-04):** a message from its bubble's menu, a chat or request from its swipe, and Nearby cleared,
    all local as on Android. Unlike Android, a deleted message is remembered until no carrier can re-serve it, and a
    delete never turns an accepted thread into a request (ADR 2026-10.u7cq).
  - **Reactions (2026-10-04):** six to pick from a bubble's menu, any one emoji shown, in every thread, sent and taken
    in the clear as Android floods them toward a peer without the ratchet (ADR 2026-10.ehe6). Android's full picker
    and its recents row are not ported.
  - **Unread counts (2026-10-14):** a count on each chat-list row, Nearby included, read when the thread is on screen
    with Knit in front, as on Android, and the DMs' and groups' total on Knit's icon, which Android lacks. A flag the
    store sets as a message arrives stands in for Android's watermark of the sender's clock, so a late message still
    counts (ADR 2026-10.frmj).
  - **Still owed:** no Sign out.
- **P7, the Mac:** begun on 2026-09-27. The Mac Mini has Xcode 27.0 and the tools, `check.sh fast` passes
  there, and the `macos` runner is online (`.agents/context/toolchain.md`, "The Mac"). XcodeGen
  generates the app project (ADR 2026-09.de8f), which builds for the iPhone and the Simulator in
  `build:ios:xcode` and runs in the Simulator. The Mac signs in its desktop session through a launchd job, so
  ssh and CI can sign and renew the profile (ADR 2026-09.zawh): `check.sh device` and the
  `build:ios:signed` job build a signed iPhone app. A Docker runner on the Mac takes untagged Linux jobs on arm64
  beside the amd64 ones (2026-09-28, `toolchain.md`).
  - **Tests (2026-09-28):** `test:macos` runs the whole suite on the Mac, where `KnitBLETests` runs `L2CAPLink`
    over bound stream pairs. `test:ios:simulator` walks every MVP screen through the accessibility audit, at the
    default and the largest text size, and all 7 walks pass (ADR 2026-09.jcdx). The audit's first run found over a
    hundred issues. Fixing them gave the app a WCAG AA palette, opaque bars under text, and rows and onboarding that
    rearrange at the accessibility sizes. MVP item 12's audit half is met.
  - **Installing from the Mac (2026-09-28):** `check.sh device`, then `devicectl` installs and launches the signed
    `.dev` build on the iPhone 12, and its debug bridge answers `interop.py` as the xtool build's did.
  - **Checklist M (2026-09-28):** `knit-peer` runs on the Mac on KnitBLE's CoreBluetooth radio, in the desktop
    session (ADR 2026-09.vcdk). Against the Pixel 3, `check --mac` passed 13 of 13 below its id and 14 of 14 above
    it, with alias parity and FILE records, and the hour's `soak --mac --extras` passed 11 of 12. The miss was
    custody at the end, the Pixel's quota case that takes up to 11 minutes (`.agents/context/linux-peer.md`,
    "What the Mac showed"). Checklist M's `android` group cannot run as written: a Mac, like an iPhone, has no
    service-data advert, so every run is the `ios` profile against A1.
  - **xtool retired (2026-09-28):** every iPhone build now comes from the Mac, and `verify:periphery` moved
    to the `macos` runner, still advisory (ADR 2026-09.fkqb).
  - **Periphery blocks (2026-09-28):** on the Mac, over the iPhone build's index too, and on Linux for
    `KnitBlueZ` (ADR 2026-09.xgtz).
  - **CI's first run of `test:macos` and `test:ios:simulator`** passed on the push of `0b44c9f`
    (2026-09-28).
- **P8, the iPhone:** begun early on 2026-09-26, without the Mac: an iPhone 12 on iOS 27.0, installed over USB
  by xtool on free provisioning. The app runs and links the Linux peer and the lab's Android phones. Against
  the peer, items 3 to 5 pass: safety numbers match, the room works both ways with ticks, and DMs go request,
  accept, reply, delivered. Items 3 to 5 pass against the Pixel 3 too, with Android sending the first DM and the
  iPhone accepting it. Item 8 passes in both orders (`.agents/context/linux-peer.md`, "What the iPhone
  showed").
  - **Fixed on the way:** the linker dropped KnitBLE's delegates (`-ObjC`); a relaunch to restore Bluetooth never
    scanned; the debug log went unrelayed; a back-fill posted a notification per message; a GATT payload was
    read again every few seconds; a relaunch's restored connections were cancelled before the central was
    powered on, which CoreBluetooth refused, and a dial to a phone they held hung until Stop and Start.
  - **The debug bridge (ADR 2026-09.kwa8):** a debug build answers `knit-peer`'s control protocol over USB, and
    over Wi-Fi on a pinned network (ADR 2026-10.dz8d), so `scripts/interop.py iphone` runs items 2 to 6 against
    an Android phone with no one at the iPhone, once Knit is open on it.
  - **The rig for iPhone runs:** the Linux peer on a shared `hci0`, since `hci1`'s 23-byte fragments stall the
    iPhone, and bluetoothd without its battery plugin, which asked the iPhone to pair.
  - **Relay (item 7):** passes through the iPhone. `scripts/interop.py iphone-relay` ran the line twice, with
    the Pixel 3, then the iPhone, then a peer on `hci0` that refused the Pixel 3. It passed 17 of 17 both times:
    posts and DMs crossed the iPhone both ways, and the three custody sets converged.
  - **Background (item 9):** L2CAP data does not wake a suspended Knit. With the iPhone locked, the link to the
    Pixel 3 held for 14 minutes and none of ten DMs arrived. All ten arrived within a second of Knit opening,
    which is the item's fallback. A write to a GATT doorbell does wake it (ADR 2026-09.khjj): tried by hand, a
    locked iPhone took the peer's DM 4.8 s after a ring. `LinkManager` now rings after frames, and the Linux peer
    rings. Item 9 passes against it: `iphone-wake --sender peer` passed 9 of 9, with every DM of ten minutes
    locked read within 0.5 s and notified. Against Android it passes with A4: `iphone-wake --sender phone
    --expect-wakes` passed 10 of 10 against the Pixel 3, and a phone without A4 falls back.
  - **Scan filter:** a scan filtered on `0xFE30` matches Android's advert, which has no UUID list, with Knit open
    and with the iPhone locked (`scripts/interop.py iphone-scan`). Locked, it found new peers in 30 to 120 s, but
    each match woke Knit, which then ran three quarters of the time among five Android phones, so Knit keeps its
    scan unfiltered. Android needs no UUID list for A3.
  - **The background copy (2026-09-28):** onboarding, the chat list and Settings now say that Knit stays linked in
    the background and that messages from some phones wait until it is next open. They used to say open links keep
    working there, which holds only for a phone that rings.
  - **The soak (item 11, 2026-09-28):** `scripts/interop.py iphone-soak --peer --extras` ran the hour on the iPhone,
    in `iphone-relay`'s line with the Pixel 3 and a peer on a shared `hci0`, so every post crossed both of the
    iPhone's links. It reads the iPhone's log through `idevicesyslog` for why each link ended, and its crash and
    jetsam reports, and the bridge's `status` now reports Knit's memory headroom. It passed 21 of 27: no crash, no
    link ended by the iPhone or the peer, every post delivered and ticked, and the tables and memory level. None
    of the misses was the iPhone's. Custody never matched because of a receipt that arrives before its DM, which
    both platforms leave (below, "A receipt ahead of its DM"). The Pixel's own room retention trimmed the peer's
    posts, which the run now avoids, and a check asked for FILE records the phone did not send
    (`.agents/context/linux-peer.md`, "What the iPhone's soak showed").
  - **Identity (item 1, 2026-09-28):** the identity survives a relaunch and a reboot. `scripts/interop.py
    iphone-reboot` reads a new bridge reply, `storage`, for the node id, the Keychain item's class, the database's
    protection class, and how the launch went. Knit now also starts when it comes to the front while it still waits
    for the first unlock, in case iOS suspended a launch from before the unlock by the time protected data arrived.
    With a passcode set, the reboot passed 12 of 12. iOS did not launch Knit before the first unlock, though without a
    passcode it had, 20.5 s after the boot. It launched Knit in the background 8.4 s after the unlock, and that launch
    read its keys at once. The launch that waits for the first unlock has still not run on a phone, and its stages
    have no test (`.agents/context/linux-peer.md`, "What the iPhone's reboot showed"). Item 1 passes.
  - **Status (item 10, 2026-09-28):** passes on the iPhone 12, checked by hand against the bridge's `status` and the
    radio states in the iPhone's log. The line counted the links the bridge reported, and Stop mesh and Start mesh in
    Settings stopped the mesh and brought all three links back in 16 s. Bluetooth off and Bluetooth refused each
    showed its own line, and the refusal's Settings button opened Knit's page. iOS ends Knit's process when the
    permission is taken away and again when it is given back. The unsupported device's line is checked in
    `test:ios:simulator` (`.agents/context/linux-peer.md`, "What the iPhone's status line showed").
  - **Device UI tests (2026-09-29):** `KnitDeviceTests` runs XCUITest on the iPhone from the Mac (`scripts/check.sh
    devicetest`, ADR 2026-09.63em), with Knit launched live and the Settings app and SpringBoard driven beside it. It
    checks item 10 without anyone at the phone: Stop and Start, Bluetooth off and on, and the permission refused and
    given back. It also covers onboarding's prompt and a relaunch for item 1. It passed 5 of 5 twice in a row, about
    3.5 minutes of tests in a 6-minute run. The Mac's command line could not make the runner's profile, since it
    finds no account, so Xcode's window made it (ADR 2026-09.zawh, amended).
  - **Both id orders and the peer (items 2 to 6, 2026-09-29):** `interop.py iphone` passed 20 of 20 against the
    Pixel 7, whose id sorts below the iPhone's, and 17 of 17 against the Pixel 3, above it. The Pixel 7 had never
    talked to the iPhone, so the run read the iPhone's first DM off its Requests screen and tapped Accept there.
    `interop.py iphone-peer` ran the same items against a fresh peer on a shared `hci0`, and passed 18 of 20 in each
    order. Both misses were custody, on one DM the iPhone took before the early-receipt fix (below). Item 6 now runs
    both ways. The phones linked again in 13.8 and 16.7 s, but against the peer three of ten first links and one of
    three relinks took 30.5 to 54.7 s: the iPhone hears the peer's BlueZ advert late and seldom, and dials at the
    first sighting after the 12 s dwell (`.agents/context/linux-peer.md`, "What both id orders showed").
  - **Still owed:** the soak's rerun (item 11), on the fixed harness with the Pixels on knit-next's early-receipt fix,
    and not before 12:17 on 2026-09-29, when that DM expires. Item 2's first link can run past 30 s, against a phone
    too: three of five to the Pixel 7 did, from gaps between sightings that restart the dwell, and from backoff built by
    dialing a phone that has left (`.agents/context/linux-peer.md`). `LinkManager` now dials when a dwell ends and never
    dials a peer quiet for more than 8 s (ADR 2026-09.6es2, amended 2026-09-29). Both held on 2026-10-01, but the Pixel
    7 probe still passed only four of eight: every slow link came from gaps over 8 s in hearing the phone, which restart
    the dwell, and one dial probably went to a late wake (`.agents/context/linux-peer.md`, "What the dwell fixes
    showed"). A raw scan on the ATS2851 split those gaps between the phones. Most were the Pixel's: its stack drops the
    presence advert when a 15 ms link opens just as the advert comes up (knit-next #112). The rest were the iPhone
    missing adverts the ATS2851 heard. With the Pixel's Meshtastic radio off, 5 of 8 came within 30 s
    (`.agents/context/linux-peer.md`, "What the raw scan showed"). On 2026-10-02, with knit-next's fix for #112 on the
    Pixel and the silence limit raised to 12 s (ADR 2026-09.6es2, amended 2026-10-02), 7 of 8 came within 30 s, still
    with the Meshtastic radio off ("What the 12 s limit showed"). With it on, and knit-next's receiver fix, 6 of 8 came
    within 30 s, and with the Pixel's Coded mode off, as a shipped build has it, both misses were the iPhone's 8 s gap
    reset ("What the Meshtastic radio showed"). Raising that reset to 12 s is the next step for item 2; replayed, it
    gives 7 or 8 of 8. knit-next could take the rules later as a paired change. Items 2 to 8 run unattended through
    the bridge; item 9's test needs someone to lock and unlock the iPhone.
- **Groups (v1), begun 2026-09-30** on `feat/groups`, at the maintainer's direction (ADR 2026-09.n393). This is
  core parity with Android, sealed with v1 and so without forward secrecy:
  - create a group of 2 to 7 contacts;
  - group threads, with Android's status lines;
  - group info, with members, rename and leave;
  - group requests and notifications.

  Out of scope: photos, per-member delivery counts, and Delete chat (which came later, ADR 2026-10.u7cq).
  Capabilities become `0xB` once the screens ship. Two companion changes in knit-next go with it:
  - **A5 (keyed group vectors):** a paired change that iOS leads. knit-next's `keyed-v1.json` gains:
    - a third identity, `dave`, from seeds 7 and 8;
    - `groupIds` known answers;
    - Alice's v1 group chat to Bob and Dave (frame id seed 23);
    - her `groupupdate` (seed 24) and her `groupleave` (seed 25).

    Its `IosEmittedVectorTest` opens Carol's iOS group chat as Alice and Bob, and verifies Carol's `groupupdate` and
    `groupleave`. It also expects `0xB` in Carol's profile. The change must be additive: `digestIds` keeps its three
    ids, and Alice's profile, HELLO and advert keep `0x9`. This side exports `ios-emitted-v1.json` into the
    Android worktree before the merge, and the Android worker commits it.
  - **A6 (two Android group fixes, knit-next #107 and #108):**
    - A stranger who set `createdBy` to our node id made the `created` row count as ours (`MessageDao.kt:294`),
      so their group skipped the request inbox (#107).
    - Android kept a group's old photo hash at the new clock until the bytes landed (`InboundPipeline.kt:2334`),
      so its own frames could switch members who showed a newer photo back (#108).

    This port already avoided both. Android fixed both on its `main` without a paired change: `cb8bc4b5`, and
    `f46770a9` with its ADR 2026-09.nxcq. Both are in the pin since 2026-10-03. The one difference left, a tie that
    went to the incoming photo, now follows Android's `photoWins` (knit-ios#1, ADR 2026-09.n393, amended). Done.
- **Profile photos and photos in chats, begun 2026-10-03** on `feat/blobs`, at the maintainer's direction (ADR
  2026-10.nh55). This is parity with Android's photos and its blob exchange:
  - **Step 0:** the pin moved to `00357abd`, and the group photo's tie follows `photoWins`. Done.
  - **Phase 1:** FILE records both ways, `blobreq` asked and answered, and our own photo published and pushed, with
    no UI yet. Code done on 2026-10-03: every Linux gate passes, sanitizers and ten minutes of fuzzing included, and
    so do the Mac build and tests. Checked the same day between the iPhone 12 and the Pixel 3 on Android 2.8.0, with
    the lab's other phones in range:
    - `interop.py iphone` passes all 22 steps on the new build.
    - The iPhone's photo, set over its bridge, reaches the Pixel 3 whole (13,109 B in 1.2 s) and shows there, and
      clearing it clears it there.
    - The iPhone shows the photo of every peer that advertises one, and every blob on its disk hashes to its name.
    - With the Pixel 3's link refused, the iPhone pulls the Pixel 3's new photo with `blobreq` through another
      phone, 37 s after the change.
    - On `interop.py iphone-relay`'s line, with the peer on hci0, the iPhone is the one node between the two ends,
      and serves each the other's photo: all 21 steps pass with `--expect-avatar --peer-avatar`.
  - **Phase 2:** profile photos in the app (ADR 2026-10.sepc). Code done on 2026-10-03: a face for every person at
    Android's sizes, the photo picker, the cropper and the viewer. Every Linux gate passes, sanitizers included, and
    so do the Mac build and all 13 Simulator walks, the new photo walk at both text sizes among them. Checked the same
    day on the iPhone 12 against the Pixel 3:
    - The iPhone draws the photos of the Pixel 3 and two other people, and their group as both photos side by
      side.
    - The profile codec, run on the Mac over a GPS-tagged picture, makes a 256-pixel JPEG that keeps only its color
      space and pixel size. Published from the iPhone, it reached the Pixel 3 in 210 ms and shows there.
    - Still owed: `KnitDeviceTests`' `PhotoTests`, which chooses, crops and saves a photo on the iPhone itself. Its run
      timed out enabling automation mode, as a first run does until someone enters the passcode on the phone (ADR
      2026-09.63em).
    - Not ported: Android's "changed their photo" line in a DM thread, and its rename line. A later change ports both.
  - **Phase 3:** photos in chats both ways, in Nearby, DMs and groups (ADR 2026-10.6cas). Code done on 2026-10-03: DMs
    and groups seal them with `AttachmentCrypto`, schema v5 keeps what each message carries, and the app picks,
    holds, sends, shows and saves them. Every Linux gate passes, sanitizers, analyze and Periphery included, and so
    do the Mac build and all 14 Simulator walks, the new chat-photo walk at both text sizes among them. Checked the
    same day on the iPhone 12 against the Pixel 3 (`.agents/context/linux-peer.md`, "What the photo runs showed"):
    - `interop.py iphone-photos` passes all 17 steps: photos cross both ways in all three threads, the iPhone
      decodes the phone's sealed ones with their keys, and the phone's screen shows the iPhone's.
    - A 480 KB photo crossed a DM in 45.6 s, the link's own rate of about 10.5 KB/s.
    - Still owed: `iphone-wake` while a photo streams to the locked iPhone, and `iphone-soak --extras` with the iPhone
      now keeping the phone's photos.
    - Out of reach here: the bubbles on the iPhone's own screen, which only a device UI test can open. The Simulator
      walks draw them, and the bridge's `photos` decodes them on the phone.
  - **Phase 4:** group photos shown but never set (since 2026-11-23 shown and set, on `feat/group-photos`, ADR
    2026-11.ra3t), and carried frames' photos pulled within Android's 128 MiB. A carrier's
    pull follows knit-next ADR 2026-10.g24x's `CarrierPullPolicy`: a DM's picture waits up to 10 min while its recipient
    is linked, and, since its 2026-10-07 amendment, a group's picture waits while the group's author is linked unless the
    carrier is a member (`GroupInfo.members`). Before that pull, a carried frame's key-less picture is copied from our own
    sealed copy under the same author test as `deliverChat`'s (`copyFromOwnStore`, ADR 2026-10.f3mv), as Android's
    `onCarriedFrame` does.
  - **Android's progress ring** (knit-next ADR 2026-10.y9qh): every header this port writes declares its size since
    2026-10-04, so an Android phone fills a ring as our photo arrives. The iPhone's own ring for a photo arriving landed
    on 2026-10-24 (ADR 2026-10.eyad); its device check is owed. Still owed:
    - resuming a cut transfer from the bytes kept (knit-next ADR 2026-10.wtyc, knit-ios #2): both halves on `main`
      since 2026-10-25 (ADR 2026-10.w6rn). `interop.py iphone-resume` passed both ways that day, against the Pixel 9,
      and Bluetooth off and on mid-photo kept the prefix and resumed it from a second holder (`linux-peer.md`, "What
      the resume trial showed"). Still owed, by hand: a Settings Stop mid-photo, which keeps nothing.
  - **The blob holder query, begun 2026-10-05** on `feat/blob-query` (ADR 2026-10.m9uq), with the pin moved to
    `5f521cb9`. The iPhone answers `blobhave` in every build and claims `CAP_BLOB_HAVE` in its HELLO. Since 2026-10-09
    it queries before it asks in every build, as Android's release does since knit-next `713b29d6`, and asks the author
    on its HAVE without waiting for the other answers (knit-next ADR 2026-10.g24x's item 2; ADR 2026-10.m9uq's
    amendment). The device trial passed on 2026-10-06, with `8994da0` on the iPhone 12 and four Pixels on knit-next
    debug builds. Every Pixel queried the iPhone and fetched one copy of its photo, the iPhone took one copy of each
    Pixel's from the holder its `blob fetch` named, and a `knit-peer` from `main`, which cannot answer, was asked blind
    as the author. Every Linux gate passes. Still owed:
    - a device run of a release build's first photo fetch, querying, and of the author's HAVE deciding with a carrier
      linked that holds the photo too;
    - knit-next's second confirm, whose answer `fetchWait` never reads: once `confirms` reaches `MAX_CONFIRMS`,
      `graceUp` holds without reading the answer's state (`BlobExchange.kt:765` at `e63f15f4`, still open there). This
      port mirrors the Kotlin, so the fix lands in knit-next first and comes here with a later pin;
    - Closed on 2026-10-25: #140 (`fix/blob-ask-race`) merged as `a294fe30`, the pin moved past it, and the merged
      Kotlin matches `BlobAskStandsTests`' Swift (`.agents/context/knit-next.md`);
    - knit-next ADR 2026-10.nxfb's holder half, a fed file kept in flight while its link feeds that peer more;
    - Closed on 2026-10-10 by ADR 2026-10.ds45's amendment (`fix/ios-blob-parity`): nsr7's holder half, a meter on
      our own feeds for an `eta` and a second ask parked behind a live feed, members served before carriers; nsr7's
      two asker changes of 2026-10-07, leaving a long stream for an idle holder and dropping an ask that found its
      neighbour lacking the blob; and a skipped file reported to its sender.
    - ADR 2026-10.xwjc's device check: knit-peer on dongle A with `--radio-profile android` against a Pixel, a photo
      near 1 MiB each way, `--feed window` against `--feed pace`.

  Out of scope: files, voice notes, link previews, direct transfer, and screening. (Setting a group photo came into
  scope on 2026-11-23, ADR 2026-11.ra3t.)
  Capabilities stay `0xB`. One companion change goes with it:
  - **A7 (shared blob vectors):** a paired change that iOS leads. knit-next's `keyed-v1.json` gains:
    - the FILE_HEADER bytes for an AVATAR, and a whole FILE trio (an ATTACHMENT's header, with its size, came with
      knit-next ADR 2026-10.y9qh);
    - a `blobreq` frame;
    - a known answer for a sealed photo.

    Its `IosEmittedVectorTest` decodes an iOS header and opens an iOS-sealed photo. The change is additive, and
    `0xB` stays. The same change could give the debug bridge's `state` each reachable peer's `avatarHash`: until it
    does, `interop.py check --peer-avatar` sees our photo leave whole, and the phone's screen shows whether it landed.
- **Mentions, begun 2026-10-14** at the maintainer's direction. This is parity with Android's "@" mentions in every
  thread: the picker, names that backspace deletes whole, the names highlighted in a bubble, and an alert of its own
  for a message that mentions us. Nothing on the wire changes, and capabilities stay `0xF`. One companion change goes
  with it:
  - **A8 (mentions on the debug bridge):** a paired change that iOS leads, in knit-next's debug code only.
    `DebugBridgeReceiver`'s `SEND` takes `--es mentions` with node ids separated by commas, each named by its label as
    the composer names it, and `STATE` reports each message's stored `mentions`. No vector moves, and the pin stays.
    `interop.py iphone-mention` waits on it.
- **Forward secrecy, begun 2026-10-15** at the maintainer's direction (ADR 2026-10.5sk9). This ports knit-next's whole
  ratchet: v2 and v3 DMs, the group form both ways, the sealed control plane and inline acks. It ported dark, behind
  `MeshConfiguration.ratchet`, one phase per change, and P8 turned `CAP_RATCHET`, `CAP_INLINE_ACK` and `CAP_CRYPTO_V3`
  on together on 2026-10-19, with the switch on by default in every build and the claims rewritten. It comes before any
  public build.
  - **P0, decisions and tooling:** written on 2026-10-15 on `feat/ratchet-p0`. That covers the scope ADR, amendments to
    ADR 2026-09.2ved and ADR 2026-09.p6nb, the ratchet's shapes in the crypto reviewer, and the ratchet reference in
    `.agents/context/crypto.md`. The held `ios-pin-move` order runs from knit-pair before A9.
  - **P1, companion change A9:** keyed ratchet vectors in knit-next (below). Done: the pin moved past its merge, to
    `e63f15f4`, on 2026-10-25.
  - **P2:** the v3 plaintext codec and the ratchet's primitives, alongside P1.
  - **P3:** prekeys, ours in the Keychain beside the identity and our peers' pinned from their profiles.
  - **P4:** a store unit that fails closed, then the DM engine and its store. Written on 2026-10-15 on
    `feat/ratchet-p4a`, `-p4b` and `-p4c`. The database now zeroes what it deletes and truncates its log after the
    ratchet's sweep (ADR 2026-09.nyya, amended 2026-10-15).
  - **P5:** DMs in the mesh, in five parts: P5a receives and recovers, P5b sends chats, and the sealed control plane
    takes three. P5c ports the tick ledger's sealed form behind seams that cannot seal yet; P5d seals the seams, the DM
    receipt and inline acks (written on 2026-10-16 on `feat/ratchet-p5d`); P5e seals our DM reactions, fans our sealed
    profile to our confirmed sessions and answers an init (written on 2026-10-16 on `feat/ratchet-p5e`). knit-peer checks it
    with the switch on against an Android emulator, then the Pixels.
  - **Closed in P7h (2026-10-18): a reinstalled responder's opener,** which blocked the flip. ADR 2026-10.5sk9's P5d
    and P5e limits describe the orderings. The maintainer chose both halves of the P5d reviews' fix, with option (i)
    for the guard (ADR 2026-10.wcex):
    - **Kept ephemerals.** The identity's Keychain item keeps the inits our sessions anchored, for 48 h. After a
      reinstall, the opener they name establishes, races and replaces nothing, and is never answered.
    - **A flagged reset at once.** It goes while no session is held, or while the one held is our own unanswered init
      with no reset since it.

    `RatchetRestoreLabTests` now asserts every ordering plainly, in both node-id orders: exactly one flagged reset, and
    every receipt for the node's DMs read at the node. The "after the reset" ordering passed live in both node-id
    orders on 2026-10-18, two knit-peers through the Pixel 8 (ADR 2026-10.wcex, seen live). What remains:
    - **An answer that never left.** The node answered the opener and reinstalled before its answer reached the peer,
      and the peer's id is the smaller. The peer, still that root's unconfirmed initiator, wins the race against the
      node's reset and keeps the old root, which the node no longer races into. Its frames fail uncounted at the node
      until its read-only candidate drains after 48 h and its heuristic resets. Telling that peer state apart needs a
      stamp or a paired change (ADR 2026-10.wcex's limits).
    - **Live runs: done.** Two knit-peers through the Pixel 8 on 2026-10-18, in both id orders. Then on 2026-10-19 the
      iPhone itself: `iphone-ratchet` passed, and so did a reinstall with its database removed and the Keychain kept
      (ADR 2026-10.wcex, seen on the iPhone).
    - **Knit-next.** The rules are shared, and its restore should be checked against the same ordering.
  - **Open before the flip, from P5e, and not blocking it on its own: two resets apart, in knit-next #89's two orders**
    (ADR 2026-10.5sk9's P5e limits). Both sides reset while apart:
    - the larger id's reset dated first and reaching the smaller id last (the order the maintainer's note_766 posts on
      #89): the smaller id's DMs sealed before the resets are lost for their day;
    - the smaller id's reset dated first, the larger id answering it before its own reset lands (#89's own order, the
      defection): the smaller id adopts that reset onto the root the larger id has left, and the pair splits onto two
      roots, readable only through the roots they drain, for 48 h, then dark until a heuristic reset.

    `RatchetSessionLabTests.bothResetWithinASecondAndEachAnswersTheOthersFlaggedInit` pins both as known issues, and each
    pin fails once the fix lands; the second is the lab repro #89 asks for. The rules are Kotlin's, so the fix is
    knit-next's to choose; port it when it lands. P5e's answers widen both orders, as Kotlin's IntroSync does. It does not
    block the flip on its own, since Kotlin behaves the same, but it stays with the flip's open items.
  - **Closed on 2026-10-29: knit-next #176, the iOS half, from P5d.** A delivered DM earned one more sealed receipt in
    each router window in which a copy reached its recipient, up to about 144 in a DM's day. knit-next bounded it (ADR
    2026-10.8hn6, `afdd37204`), and this port took the same rule (ADR 2026-10.2ehy): a re-delivered DM draws a new
    sealed receipt only under a new session root, once our last one has left our custody, or past its re-arm floor
    (15 min, doubling to 4 h), so at most 10 a day. Its main feed, a non-member's smaller buckets, closed beside it (ADR
    2026-10.metv). `SealedReceiptLabTests`' re-ack pins moved to the new counts.
  - **P6:** the group form received, which the flip waits on, then the group form sent.
  - **P7:** companion change A10, interop runs against knit-next `main` and the release APKs, a Debug iPhone trial, the
    flip to `0x15F`, and the security claims. P7a, done on 2026-10-16, replays a lost departure: the start's replay,
    and with the switch on the hourly one, take our custodied `groupleave` and `groupupdate` frames from others, so a
    roster unit that fails no longer loses the frame for good (ADR 2026-10.5sk9's P7a amendment). Kotlin still has the
    hole; worth a knit-next issue. P7b, done on 2026-10-16, is A10's iOS half (below). P7c, done on 2026-10-16, serves the
    photo our sealed profiles still name: a blob stays while any live frame our custody carries names it, as Kotlin's
    `forward.countByAttachmentHash` keeps it (ADR 2026-10.5sk9's P7c amendment). Group photos join that count when the
    blob phase that fetches them lands. P7f, done on 2026-10-18, follows knit-next `main` at `4f3cd995`: #174 (an
    initiator's base is the prekey its init names), #172 (a key X25519 refuses is "cannot seal", and such a prekey is
    never pinned), #171 (a reset's re-seal goes out once more past the dedup window), 9wvr (an `EPOCH_GONE` on a retired
    epoch is no reset evidence) and A9's re-synced file (ADR 2026-10.5sk9's P7f amendment). P7g, done on 2026-10-18,
    follows #173: a hold that goes over a link is cut into ticks of at most 64 ids (ADR 2026-10.5sk9's P7g amendment).
    Owed: `6d9627b7`'s race rule for a frame that predates our session.
  - **P8, the flip:** written on 2026-10-19 on `feat/ratchet-p8`. `Capabilities.local` is `0x15F`, the switch is on by
    default in the app (Debug and Release) and in knit-peer, and `SECURITY.md`, the README, the encryption sheets and
    the CHANGELOG claim forward secrecy between phones that run the ratchet (ADR 2026-10.b4yk; ADR 2026-10.5sk9's P8
    amendment). Still owed after it: the restore from the phone's own backup (below, open and the maintainer's call),
    `6d9627b7` (above), an interop run against knit-next `main` past 2.9.0 and against
    2.8.0, a device trial of an iPhone build that names no `-ratchet`, and the reading of `PRAGMA secure_delete` on the
    iPhone (below).

  Before the flip, besides the phases:
  - **Read `PRAGMA secure_delete` once on the lab iPhone's Debug build.** Pass is 1. Only the Mac's run reads Apple's
    SQLite today, and nothing reads the iPhone's (ADR 2026-09.nyya, amended 2026-10-15).
  - **Restoring the same phone from its own backup** (ADR 2026-10.5sk9's P3 amendment). It brings back the identity
    and the onboarded flag without the database, so our fresh prekey goes out only at version 0, which peers ignore.
    Onboarding must follow every database that has never published. That is a product change, the maintainer's call.
  - **Found on the way, not the ratchet's (already on `main`):** a failed read of our own profile is taken for a fresh
    one. `updateProfile` and the photo edit then publish a blank name at a version every peer takes, and the next
    start's sweep can delete our own photo (P3's blobs review). The fix reads with `loadIfReadable()` and does nothing
    on a failure. P3 applied it to `republishIfStale` and the prekey's sync, and `publishEdit` and `setAvatar` have it
    since 2026-11-18. The blob sweep, which P7c's blobs review found would remove every photo after a failed message
    read, now reads every row it names inside one store unit, where a failed read fails the unit and removes nothing
    (`sweepUnnamedBlobs`). Still owed: the profile screen and onboarding open from `load()`, and the screen records a
    save the engine refused as made (`OwnProfileModel`, `OnboardingModel`).

  Two companion changes go with it:
  - **A9 (ratchet vectors):** a paired change that iOS leads. knit-next gains `vectors/ratchet-v1.json`, written by a
    new `RatchetVectorTest`. It holds:
    - known answers for every derivation;
    - ratchet profiles for Alice, Bob and Carol;
    - a scripted DM conversation with a state digest after each step: races, resets, eras and the re-seal;
    - group seeds and frames;
    - the negative cases.

    Key draws come from fixed seeds through the engines' injected sources (`RatchetEngine(newKeyPair)`,
    `GroupRatchetEngine(newSeed)`). It is additive: `keyed-v1.json` and every vector in it stay as they are.
  - **A10 (the iPhone's ratchet frames):** `ios-emitted-v1.json` gains Carol's ratchet profile and frames, which
    knit-next's `IosEmittedVectorTest` opens as Bob. First, Carol's existing profile takes a literal `0xF` in place of
    `Capabilities.local`, so the flip needs no Android change. The iOS half is done (phase P7b, 2026-10-16). The file holds
    eleven new entries: her hand-built ratchet profile, and ten frames her engine makes from fixed draws, which are her
    v3 DMs to Bob (the opener, inline acks, a sealed receipt, profile, reaction and retraction), seed DMs to Alice and
    Bob, and a group-form message and reaction. A `ratchet` section says how Bob and Alice open them (ADR 2026-10.5sk9's
    P7b amendment). Android's half is written too: knit-next `10c12b8b` on `feat/ratchet-vectors-a10`, which opens all
    ten frames and pins the profile (2026-10-18). It merged after A9, as `4f3cd995`, and both are in the pin since
    2026-10-25. Done.
- **Companion change A1 in knit-next:** the responder accepts a dialer it never sighted (knit-next ADR
  2026-09.shzv). Merged on 2026-09-25 as `05dc2be1`, with a 30 s floor before a held link is replaced and the
  −90 dBm score kept for peers never sighted during the link; `LinkManager` follows both (ADR 2026-09.6es2).
  Done.
- **Companion change A2 in knit-next:** merged on 2026-09-25 as `0c0756f6` and `1f3befcd`. Done.
- **The Pixel's presence advert drops out** (knit-next #112, filed 2026-10-01): when a link at a 15 ms interval opens
  just as Android's presence set comes up, its stack refuses to enable the set
  (`CONNECTION_REJECTED_LIMITED_RESOURCES`). `BleAdvertiser` does not override `onAdvertisingEnabled`, so it never
  brings the set back, and the advert stays off for 10 to 60 s while an iPhone can neither find nor dial the phone. A
  bonded Meshtastic radio set it off at every resume on the Pixel 7, and Android's own A3 read of the iPhone set it off
  once. MVP item 2 waits on it in part; nothing in this port changes for it. knit-next's fix (`c6218c68`, on
  `fix/presence-advert-reassert`, its ADR 2026-10.9utz) enables the set again after every connection. On the Pixel 7
  on 2026-10-02 the longest silence a passive scan heard fell from 43.5 s to 19.6 s, then 11.1 s. With the Meshtastic
  radio on, the fix never re-enabled the set, because its connection receiver was not exported. `288fc0ea` fixed
  that, and with the Coded mode off the Pixel's stack then refused no enable at all. Both commits are on knit-next's
  `main`, and knit-next recorded the runs in its ADR 2026-10.9utz (`.agents/context/linux-peer.md`, "What the
  Meshtastic radio showed"). Done on Android's side.
- **A link seals everything after an ephemeral key exchange** (paired change `link-seal`, knit-ios #51 and #39,
  knit-next #286 and #274; ADR 2026-11.6zhj, mirroring knit-next ADR 2026-11.8mhs). Two sealing builds run an X25519
  exchange, then every record rides AES-256-GCM, and the PROOF signs both ephemeral keys, so a relay can't sit in the
  middle of a sealed link. That closes #39 for every sealed link. At a first meeting a relay can still pose as an old
  build to both phones (hpmt's profile-less claim). On `feat/link-seal`, 2026-11-09. The contract's device trials
  T4-T6 passed the same day (`.agents/context/linux-peer.md`, "What the link-seal trial showed").
- **What the pin move to `cad69c77b` found owed** (2026-11-07; `.agents/context/knit-next.md`, "Since then", "Owed
  here"), filed as knit-ios #42 to #50; the floored reset was already #38. Today's iPhone handles everything Android
  airs at it, so none of this is urgent. Each goes to its plane's owner and reviewer:
  - **Bluetooth and crypto, together** (`bluetooth-owner`, `crypto-owner`; knit-ios #42): knit-next ADR 2026-11.xp6d, the blinded
    advert. The reader and the receive half of the presence keys, which Android's release N+1 waits on, are done on
    `feat/blind-reader` (ADR 2026-11.sv5t, 2026-11-07), and their device trials are owed: the ADR lists them, and
    `interop.py --keep-blind iphone` and `iphone-seek` judge them. Who an iPhone's direct contacts are is settled there
    (`Acquaintances` less blocks; only a block shrinks the set). The writer needed an iOS ADR of its own, ADR
    2026-11.prsp: CoreBluetooth gives no advertising sets and no say in the address's rotation, and an iPhone's id rides
    its GATT payload. It took our own presence keys with it, and the generation number's backup rule while `knit.sqlite`
    stays out of backups.
    One cost the reader's review left: a suspended iPhone keeps only the newest `TAG_NEXT` of a read, which can swap a
    stranger's link once (ADR 2026-11.sv5t, "A locked hour's announcements").
    - **The writer** (ADR 2026-11.prsp, proposed on `feat/blind-writer` on 2026-11-11 and accepted on 2026-11-12). Our
      own keys are sent in every build. The writer is debug-only behind a runtime switch, which defaults to on since A11
      landed and its trial passed, and to off before. The phases are:
      - 0: the ADR, A11's spec and the design pass;
      - 1: our own keys (crypto plane);
      - 2: the link-layer writer (Bluetooth plane);
      - 3: KnitBLE, KnitBlueZ and the device probe of the address and PSM;
      - 4: the debug gate, the bridge and `interop.py`;
      - 5: A11, merged to knit-next's `main` as `f018bc8ce` on 2026-11-12, the pin since;
      - 6: device trials, A11's among them, which passed in run `70c5df` (`.agents/context/linux-peer.md`);
      - 7: the debug default flips to on, done the same day (`LaunchOptions.blindDefault`);
      - 8: the store build, held by the maintainer on 2026-11-30 (ADR 2026-11.j45a) until a trial with two iPhones. A
        blinding iPhone has met only Androids and knit-peer on hardware. The trial: a blinding iPhone with another iPhone,
        on 1.1.0 and then on a blinding build, links in both orders and across a slot edge, and rings wake whichever is
        backgrounded. What the release needs, found 2026-11-30:
        - The change is the `#else` of `AppEnvironment.blindAdvert` passing `BlindAdvert(gate: true, switchOn: true)`,
          with the switch, its defaults key and the bridge kept debug-only. The mark store, durable marks, restoration
          and the #53 recycle already run in release, and nothing there flips: only the bridge and knit-peer call
          `setBlinding`.
        - Store iPhones on 1.0.1 and 1.1.0 read a blinding iPhone's payload (`032e57e` and `fc56ab2` are in both tags);
          1.0.0 files it as a stranger. A store Android before 2.12.0 never dials it.
        - No pair test has a blinding iPhone beside a clear one in 1.1.0's configuration (`LinkRig.iPhone()`); add one
          first. Done: `BlindClearPairTests` (2026-12-02).
        - No harness drives a Release build: `interop.py` needs the bridge. Stale text to fix then: ADR 2026-09.xzpt's
          2026-11-07 amendment ("is a stranger") and `ble-transport.md`'s release line. Both fixed on 2026-12-02.
        - **TestFlight first** (2026-12-02): the maintainer asked for 1.2.1 build 10, build 9 with the flip, in the open
          beta (ADR 2026-11.prsp's Phase 8). The App Store build still waits for the trial above, which build 10 lets
          any two iPhones run.

      Phases 0 to 4 are committed (`edf12b8`, `1a2d9ff`, `032e57e`, `fc56ab2`, `6795964`). The phone-only trials passed on
      2026-11-11 (`.agents/context/linux-peer.md`, "What the blinded-advert writer showed"), and the dongle runs and
      btmon's handle check passed the same afternoon ("What the writer's dongle runs showed"). On 2026-11-12
      `iphone-wake`, a cold launch and a restoration relaunch passed with the switch on ("What the writer's relaunches
      and the locked wake showed"), so A11 came next. The iPhone's link to a KnitBlueZ reader drops at
      each of the iPhone's address changes, with the switch off too: the reader makes a second connection to the new
      address to read its payload, and iOS ends the older connection from the same address. An Android link meets the
      same while the phone's private address is the one its link was made from. That is not the writer's. This port
      now relinks fast instead of preventing it (`bf25916`, `57b05f0`; ADR 2026-09.6es2 amended 2026-11-11): it
      admits a relinking dialer out of order, dials a node it just lost without the dwell, and KnitBlueZ gives a read
      20 s. A KnitBlueZ reader relinks 12 to 35 s after the drop (`linux-peer.md`, "Round 2"). Android's half is A12.
      The maintainer stopped there on 2026-11-12. Holding a read's link until the dial is the next lever if it is
      ever needed. After each such drop the reader redialed the iPhone's tag while linked again, until the old link's claim
      lapsed. ADR 2026-11.sv5t's 2026-11-11 amendment fixes that (`2e82f18`), and a 45-minute hold across four
      address changes showed no redial while linked.
    - **A11 (Android reads a blinded GATT payload):** a paired change that iOS leads, knit-next's half of ADR
      2026-11.prsp, merged to knit-next's `main` as `f018bc8ce` on 2026-11-12 (knit-next ADR 2026-11.89gg) after run
      `70c5df` passed. Before it, at `cad69c77b`, `BleGattPayloadReader.kt:86-88` read a payload carrying `FLAG_BLINDED`
      as `stranger(PHASE_BLINDED)`. So a blinding iPhone was never sighted, never resolved by a contact's key, and never
      dialed, and every 10 minutes it cost a read that was never refunded. The contract:
      - **The read.** A payload that carries `FLAG_BLINDED` and a valid `zzzz` prefix is a blinded sighting at the GATT
        address, with its PSM and flags. It goes through the path a blinded advert takes (`offerBlind`, `readBlind`,
        `AdvertAliases`): resolved by a contact's key, then a claim, then a hint, and otherwise held under a handle. A
        flagged payload without the prefix stays a stranger, as now.
      - **The payload's lifetime.** `GattPayloads.confirmed` refunds the read once a link to that address proves itself.
        A tag dial takes the proven id. `forgetGattPayloadIfOther` (ADR 2026-09.kwq2's rule 2) compares the payload's
        tag with a HELLO's `t` and with the tag that node announced, never with the id.
      - **Who dials.** `AdvertOrder.iDial` on forms, as for any blinded advert, with no rule of its own for a GATT
        source. So a clear Android leaves every dial to the blinding iPhone, but for the lonely dial that already
        exists: after 180 s with no Bluetooth link it may dial a form the order leaves to the other side. Until then a
        suspended blinding iPhone waits for its own dial, a residual both sides record (knit/knit-next#317).
      - **The payload's slot.** A blinded payload is forgotten after the first slot edge since it was read, 35 to 65 s
        past it: the 30 s minimum lead of an announced rotation plus 5 s, then 0 to 30 s of jitter. A reader never keeps
        a rotated tag past the edge, never re-reads the old tag in the 30 s a writer may still air it, and each address
        costs at most one read per slot. The address a link holds is spared, and a clock set back below the read
        forgets it (`GattPayloads.forgetPastEdge`).
      - **Rule 2 on a blinded payload.** A HELLO heard at that address, on a dial or an accept, forgets a blinded
        payload unless the payload's tag equals the HELLO's `t` or the tag that node has announced (its pending
        `TAG_NEXT`, found by node id over any link). A HELLO with no `t` forgets it.
      - **The doorbell.**
        - `doorbellTrusted`'s `sightedViaGatt` holds for a sighting held under a handle or resolved from a GATT tag.
        - **The layout while blinding.** A blinding iPhone serves two `0xFE30` services: one holding the doorbell alone,
          added first and never rotated, and one holding the payload alone, which each rotation replaces (the new one
          added before the old one is removed). A clear iPhone keeps one combined service. So `BleGattPayloadReader` and
          `BleDoorbell` search every `0xFE30` service (`gatt.services.filter { it.uuid == FE30 }`), never only
          `getService(UUID)`'s first.
        - `BleDoorbell.lookUp` treats a lookup that finds no doorbell within `doorbellSettleMilliseconds` (10 s) of the
          link's open as a failure the next ring retries, never `absent`; past it `absent` stands.
        - **No Service Changed reaches a Pixel.** A Pixel never subscribes to an iPhone's Service Changed, so
          `onServiceChanged` never fires toward one (`linux-peer.md`, "What the writer's relaunches and the locked wake
          showed"). The settle bound counts from the link's open alone. A payload read never uses a handle found before
          a rotation: it reads on a fresh connection, or reads the Database Hash first.
        - Android's held-link row and `LinkSilence`'s probe stay inert toward a link whose HELLO carries
          `CAP_DOORBELL`.
        - `dialHeld` keeps working toward such a link. Without it, a stranger iPhone in the foreground could draw the
          2026-11-06 claim burst again.
      - **The seal flag.** The flags byte carries `FLAG_LINK_SEAL` as before, so knit-next ADR 2026-11.8mhs's worry
        (`:122-123`) is met once the payload is read.
      - **Vectors.** A blinded GATT value is the blinded advert's 24 bytes with the cue zeroed, and no shared vector moves
        for it unless the Android worker adds one, which Android then leads. iOS leads one addition:
        `ios-emitted-v1.json` gains the iPhone's ctl 11, padded to 128 bytes, for `IosEmittedVectorTest` to open.
        That proves the padding matches `PresenceKeyFrame`'s. Phase 1 adds Carol's `carolPresenceKeysToBob`, its
        `presenceKey` draws (195 and 196, with `iv` 197) and a step in Bob's replay that opens it. Its content carries
        a `pk` object: `generation`, `key`, `nextGeneration`, `nextKey` and `padBytes`. `IosEmittedVectorTest.contentJson`
        has to render `pk` (it fails today on a field the vector does not describe) before `sync-vectors.py --export`
        hands it the file. The `presenceKey` draws are in `carolDraws`, which `drawOf` never reads.
      - **Trial.** A debug iPhone with the switch on, beside a blinding Pixel that is its contact and one that is not:
        the contact resolves the iPhone by key over GATT, both link in both orders across slot edges, and the read
        budget stays refunded.
    - **A12 (Android admits a relinking iPhone out of order):** not filed yet. iOS ends a link when the same device
      connects to it again, so an Android whose private address has not rotated since its link formed ends its own link
      to an iPhone by reading the iPhone's new address (`.agents/context/linux-peer.md`, "The iPhone ends a link when the
      same device connects to it again"). The iPhone redials after its 10 s backoff, and an Android above it refuses a
      sighted dialer below it (`BleAdmissionPolicy.decide`'s `seen && outOfOrder`), so the pair waits for Android's own
      dial. The ask mirrors this port's window (ADR 2026-09.6es2, amended 2026-11-11): a `relinking` input to `decide`
      that skips that row when the HELLO offers a proof, this phone's proven link to that id ended by the transport
      within 30 s (never its own eviction or replace), and it has no dial open to that id, consumed at a proven
      registration. iOS does not wait for it.
  - **Wire and crypto** (`crypto-owner`): type `lang`, `reads`, `md` and `pk` as kotlinx does (#43, done with the
    reader), and add the `link` frame type, never flooded and spending no key request (#44); the once-per-era receipt
    re-seal (knit-next #176, the item below; #48), the race loser's reclaim (4mjm, #49; done 2026-11-22, phase P9a of
    ADR 2026-10.5sk9, schema `v26-prev-root-own-init`) and the floored reset (sfms, #38; done 2026-11-22, phase P9b of
    ADR 2026-10.5sk9, with qerd's 2026-11-01 sender decline). Their device trials passed on 2026-11-22
    (`interop.py iphone-ratchet-floor`); a follow-up served ahead of its floored reset still counts toward our reset
    (#59, knit-next #357), and a reset held at start but adopted live skips the backlog (#60).
  - **Blobs** (`blobs-owner`): the file feed's report clamp (`85f80c22a`, #45), group frames served to any peer (hr9f,
    #46, which should close #35), the member-first serve across every conversation (`c39177b66`) and qu98's echo door;
    and a judgment on 4ckq's face re-want (#47).
  - **Mesh:** a typing cue dropped in a request thread (`ba26a7904`, #50).
  - **The lab harness** (done here, 2026-11-07): `interop.py` turns each driven Pixel's `ADVERT` switch off for its
    runs and restores it, drops tags from its scans, and with `--keep-blind` judges `iphone`'s dialer by the Pixel's
    `iDial`, counting the ` blind=legacy` refusals of a pre-reader iPhone's dials. Against a reader (`CAP_BLIND_ADVERT`
    in its `status.capabilities`, ADR 2026-11.sv5t) one such refusal fails, so does a link whose HELLO lacked the bit,
    and the iPhone's own tag dials are judged as head starts.
- **What the pin move to `e63f15f4` found owed** (2026-10-25; `.agents/context/knit-next.md`, "Up to `e63f15f4`", "Owed
  here"), filed as knit-ios #13 to #17. The decoder and typed-field ones show only with a sender's buggy or hostile
  bytes; j67x's rule can bite between honest phones. Each goes to its plane's owner and reviewer:
  - **Wire and crypto** (`crypto-owner`; knit-ios #15 for j67x):
    - j67x, all three rules: the race rule and the drained root kept over our own reset, done 2026-11-22 (phase P9a of
      ADR 2026-10.5sk9), and the spool's scopes, rule 1: its export done 2026-11-28 (spool phase P9a of ADR 2026-11.adrq,
      5sk9 amended), and its plane half, with a relay's ✓✓ for a proven re-seal, done the same day (P9b).

    knit-ios #13's decoder items are done: the negative `ttl`/`hops` refusal and the typed fields shipped with
    knit-ios #14, which also brought KnitWire's decoding in line with kotlinx 1.12.0's, and on 2026-10-28 a code point
    split across indefinite-length text chunks passes (`a0a29148`, knit-next ADR 2026-10.qjap) and a v3 plaintext's
    negative integer key reads as kotlinx's wrapped label (`97e1747f`) (`.agents/context/wire-format.md`, "The CBOR
    profile").
  - **Bluetooth** (`bluetooth-owner`, knit-ios #16): advert bit 2 is reserved as Android's `FLAG_AWARE` and never
    set here (2026-10-28). knit-next `808472a3` turned `FLAG_NO_AWARE` around, so the to-do that said to set the bit
    was dropped. The trial is still owed: `knit-peer` beside a dormant Pixel on `808472a3` or later. The Pixel's
    `bt state` should leave it out of `awareNear=` and `awareHeard=`, and it should log no `aware awake: SIGHTING`
    for it.
  - **Blobs** (`blobs-owner`, knit-ios #17, with three benign differences): keep a want and its asks when a received
    blob fails to store, as `BlobExchange.onReceived` does.
  - **Track A, on Android** (knit/knit-next#217, found with knit-ios #14): `CborText` passes a two-byte simple value
    below 32 and an odd-length indefinite map, which `CBOR.decode` refuses as malformed. Android carries a hostile frame
    holding one and back-fills it to us until it expires. The fix belongs in the walk, and nothing changes here.
  - **Swift comments that name Android's old behaviour:** `InteropAuditWireTests.swift:28-31` and
    `TextLimits.swift:54-55`. Fix each with the change above that touches its file.
- **A neighbour's digests and asks, bounded** (knit-ios #19, ADR 2026-10.f5zs, 2026-10-26), from knit-next's
  malicious-fork review H1 (`eccabcd72`). The iPhone meters digests, caps a reply round, keeps its crossing memos
  apart, bounds a link's queue and its inbound bytes, closes a stalled write, and budgets keyreq answers. Android has
  none of it but the write stall yet. When knit-next fixes H1 on its side, read its numbers against this port's and
  re-align any that differ for a reason Android found. Left for later:
  - a cap on what all links together hold queued: six links at 4 MiB each is 24 MiB in a backgrounded Knit;
  - an additive "via GATT" bit on `RadioSighting`, so the write-stall exemption reads how a sighting arrived instead
    of inferring it from the digest cue;
  - counting late write checks in the footprint, so a soak can see a link whose judgment keeps being put off;
  - keeping only a peer's newest digest when a waking iPhone reads several at once (the meter keeps the oldest two);
  - skipping the pin store's read for a keyreq id once its asker's answer budget is overdrawn: today each refused id
    still costs one read;
- **Custody's cap evicts from the largest sender** (knit-ios #18, ADR 2026-10.9e7g, 2026-10-27), from knit-next's
  malicious-fork review C2, ported from knit-next `e0cbb842a` (its ADR 2026-10.7mqm) ahead of the pin. Past the
  1,000-frame cap, the sender holding the most loses its oldest frame. A group frame is carried only under a roster
  that derives to its id and names its sender. `store` answers whether it holds the frame. Both stores replay
  `custody-v1.json`. Android shipped it first. Left for later:
  - a per-frame byte cap on custody, a paired change (filed separately);
  - a trial that binds the 1,000-frame cap across an iPhone and a Pixel on `e0cbb842a` or later, which needs a Sybil
    injector neither harness has. Until one exists, the vector replay is the cross-platform check.
- **An asker's echoes, budgeted** (knit-ios #20, ADR 2026-10.7kxj, 2026-10-27), from knit-next's malicious-fork review
  H3 and H2's prefix item (`eccabcd72`). An echo is told apart from a want of ours and never costs one. A full set
  evicts from the asker holding the most echoes. What we hold for others stays within 128 MiB, unnamed blobs go
  on the 600 s sweep, only our own wants keep a cut prefix, and a link queues at most 8 waiting serves. Android has none
  of it yet. When knit-next fixes H3, read its numbers against this port's. Left for later:
  - a small allowance of cut prefixes for echoes of their own, so a pull-through on an edge link resumes on the hop
    from its holder;
  - own wants minted by strangers' advertised photos: knit-ios #22.
- **A request's photos wait for accept** (knit-ios #21, ADR 2026-10.vzem, 2026-10-27), from knit-next's malicious-fork
  review H7 (`eccabcd72`). A photo is fetched only for a thread we may fetch for, the room's attachment types follow
  Android's `RoomAttachments` (ported ahead of the pin), and strangers' room photos are bounded at 8 per sender and 32
  in all. Android fetches every room photo and every request's. Left for later:
  - want tiers, ranking strangers' photos below accepted threads in a full want set;
  - honouring a photo's declared size when it lands (knit-ios #8).
- **Requests and the room are trimmed** (knit-ios #21, ADR 2026-10.s64c, 2026-10-27), as Android's `sweepRetention`
  trims them, with id-only tombstones so a trim never comes back and a group's anchor rows kept. Left for later:
  - a `blobcancel` when a trim drops a room photo's standing want;
  - Kotlin's 2,000-peer cap (`peers.sweepCap`), with knit-ios #22.

## Next, after the MVP

- **Internet relays for text DMs, begun 2026-11-16** at the maintainer's direction (ADR 2026-11.adrq). The iPhone joins
  Android's spool relays for DMs, text only, in debug builds until the maintainer approves it for the store. It needs no
  Android change. The phases and their state live in `.agents/context/spool.md`:
  - P0, the decision, the references and `spool-v1.json`: done 2026-11-16;
  - P1, the wire (`KnitWire/Spool`), then P2, the scope crypto and `RatchetSessions+Scopes`;
  - P3, the pure plane (`KnitMesh/Spool`) and a fake spool, then P4, the engine's wiring and the bridge;
  - P5, `KnitSpoolNet` and `check.sh spool` against the reference daemon, then P6, the app: done 2026-11-17, the debug
    build's relay settings, consent, invites and Keychain-held addresses;
  - P7, the device trials: an iPhone and a Pixel with Bluetooth apart, over `public-1`.

  Deferred, each with an amendment of its own:
  - our own unanswered reset's scopes (knit-next ADR 2026-10.j67x's rule 1). The two ratchet rules they need, the slot a
    second re-root keeps and the race an old era's own init must not start, are done (rules 2 and 3, phase P9a of ADR
    2026-10.5sk9, 2026-11-22). The export, with the answer-only re-ack and the held ✓✓ (knit-next `927eeba98`), is done
    2026-11-28 (the spool's P9a), and so is the plane's half, the reset pushed into both scopes with the relay's ✓✓ for a
    proven re-seal (P9b);
  - the reclaim of an abandoned init after a race (knit-next ADR 2026-10.4mjm): done 2026-11-22 (phase P9a), so a pair
    split by a race and a restore meets on one root over the relay too;
  - group scopes (ADR 2026-11.73y4): the root on the wire, the scope's crypto and the root's store and policy are in,
    unwired (G1.1 and G1.2, 2026-11-28); the root's adoption and gossip, the mint and re-mint record, the group frame-set
    rule and the plane's half follow (G1.3 to G1.5), after the maintainer's decisions on who mints, which groups earn a
    scope and whether store builds send `gr`;
  - applying a received ctl 7, which matters once knit-next turns its `SPOOL_DIRECTORY` on and homes move off
    `public-1`;
  - background refresh, without which a relay DM waits until Knit is next open: G3a (2026-12-05, adrq amended) drains the
    plane for up to 20 s as Knit leaves the front and opens a window of up to 25 s when iOS grants a background refresh, in
    debug builds; iOS decides when. Push wakes through APNs, the only way to near real time, are left out: they need a push
    service the Knit project runs and would tie a device token to a phone's conversations;
  - the "via Internet" mark on a delivered message (knit-next ADR 2026-10.e42d);
  - pair scopes, for a contact known only from a card;
  - a TestFlight beta with relays: 1.2.1 build 11 (G6b, 2026-12-07); **done 2026-12-09**: the maintainer approved relays
    for the store, submitted build 11 to App Review and brought the flip onto `main`;
  - the release flip: the privacy manifest, the store's answers and the changelog, and before it the miner's window
    buckets and found stamps kept in the database (P4b2's owed line, which P6 moved here). **Done 2026-12-09**: the miner
    persisted in G6a, and the manifest and label stay "no data collected" (ADR 2026-11.adrq's store amendment). Still
    owed: the thread header's wording, the consent sheet's shared conversation id, `/r` in the association file;
  - the two re-seal limits (the spool door's first-sight mark and the radio's own reopen): **closed 2026-11-28** by the
    reopen guard, P8a (ADR 2026-11.em74), mirroring knit-next `bfdbad276`, which Android had shipped on its own. The
    bytes memo once sketched here was the alternative knit-next turned down; no pairing was needed;
  - `/r` in getknit.app's association file. On 2026-11-17 the file, from the site and from Apple's CDN, listed `/c`
    alone, so a tapped `https://getknit.app/r#…` opens the website, whose scripts can read the fragment and whose history
    keeps it. `knit://r/…` opens Knit in a debug build. The site's file claiming `/r` for both bundle ids, and the app's
    `applinks:getknit.app`, which it already carries, would let the https form open Knit too.

- **Post-quantum key agreement, begun 2026-12-04** in the paired change `pqxdh` (ADR 2026-12.w2fp, knit-next ADR
  2026-11.d97g; getknit/knit #68, knit-ios #70). Its 1a and 1e: a DM session's root takes ML-KEM-1024 beside X25519
  (v4), existing sessions re-root on their own, and each identity publishes an ML-DSA-87 key on a `pqkeys` frame that
  peers pin, behind a downgrade lock. It needs iOS 26 or later.
  - Done on `feat/pqxdh`, 2026-12-05: the primitives, the wire, our keys and the switch (`171bfc76`), the publish, the
    pin and the lock (`d04d1d52`), fetching and the spool (`6516139c`, `33b9a83c`), and v4 with the lock's refusal, the
    re-root and the re-seals (`4b875d1d`, `0983c1fa`). The interop run passed on phone-dials (revision 35), and
    post-quantum is on by default since, in Debug builds alone from revision 43 (2026-12-06): 1a and 1e ship in debug
    builds first, a Release build (TestFlight and the App Store) defaults off unless its identity already published or
    pinned, and knit-peer stays on.
  - Next, a later order: turn post-quantum on in Release builds, and rewrite the copy from upcoming to current.
  - Owed: trials T4 to T7, T5 with knit-peer's own dial to a new Pixel. Also a narrow fix for a first meeting's
    ~17-minute wait for a pin, under Bluetooth review (the ADR's open item).
  - Deferred, each a later order: 1b, the LoRa compact DM's pair secret (LoRa is never on iOS, below); 1c, the link's
    X-Wing key share; 1d, which needs no code for TLS on iOS 26, and a backup recovery key once iOS has backups; safety
    number v2 and the contact card's `pq` field; Phase 2, post-quantum made mandatory at the next wire break; and Phase
    3, sessions that heal with post-quantum generations.
  - iPhones on iOS 18 to 25 stay classical. Phase 2 decides between raising the floor to iOS 26 and vendoring an
    implementation, with App Store Connect's OS split read first (ADR 2026-12.w2fp).
- **DM and group forward secrecy:** on since P8, 2026-10-19 ("Forward secrecy", above).
- **Contacts:** contact links at a distance (`docs/CONTACT_CARD.md` in knit-next), and Android's Add contact,
  which pins a key from a scanned code. QR verification in person is in on a peer's profile (ADR 2026-10.65xx):
  the profile shows our code and scans theirs, and compares only, as Android's profile does. It passes in the
  Simulator. On the iPhone 12 on 2026-10-02, with Bluetooth off for an Android trial, `CameraTests` passed: the camera
  is asked for only at Scan their code, a refusal shows its own state, and an allow starts the scanner. The code the
  iPhone drew decoded to its 150-byte `knit-id`, and its id derives from its bundle, Android's `parseLegacy` check.
  The same day, by hand, the iPhone scanned the Pixel's code and the Pixel scanned the iPhone's, and both scans
  worked. Done; Add contact and contact links remain.
- **Add contact and contact links** (ADR 2026-10.tpr5): New message opens Add contact, which shows our code, scans
  theirs and pins their key verified, and shares, copies and reads signed contact links (`docs/CONTACT_CARD.md` in
  knit-next). A link previews the person and their safety number, then pins, accepts and asks for their key. Links open
  the app through `knit://`, and since 2026-10-20 as universal links: getknit.app's apple-app-site-association file
  claims `/c` for both bundle ids, and `App/Knit.entitlements` carries `applinks:getknit.app`. That day the Simulator,
  handed `https://getknit.app/c#<card>` by `simctl openurl`, opened Add contact's preview, its `swcd` having fetched the
  file from Apple's CDN at the install. On the lab iPhone the same day, `KnitDeviceTests`' `LinkTests` had iOS open such
  a link with Knit in the background, and Knit, not Safari, came up on the preview at the first try after the install.
  Built and tested on Linux and in the Simulator. On 2026-10-20 `interop.py iphone-contact` passed 7 of 7 against the
  Pixel 8 (2.10.0-alpha.1, debug), with the lab iPhone on `722dd4a`. Each phone took the other's link, Android read the
  iPhone's CryptoKit-signed card as `Ready`, and both showed one safety number. A DM went each way, and no intro was
  left pending. The pair already held each other's keys, and the re-import changed nothing: both kept the confirmed
  session at root `054c9626`, and the iPhone dropped nothing as `pinChangeRefused` or `keyMismatch`. The Pixel's
  `knit://c/…` link, opened on the iPhone through `devicectl --payload-url`, showed Add contact's preview with the same
  safety number. What remains:
  - **The intro** (`IntroSync`'s send half), deferred on 2026-10-19, is ported in the paired change `one-sided-adds`
    (ADR 2026-11.a25p): Add contact and a profile scan send a request to add us back, and the answer waits until the
    user adds the sender. Done. Adds at a distance (the token invite) are phase 2, a later order.
    - **Seals that answered early** (knit-ios #66, knit/knit-next#377, both confidential; shipped in 1.2.0 by the
      maintainer's choice), fixed in the paired change `quiet-ticks` (ADR 2026-12.a4f2). Done: the emulator trial passed
      on 2026-12-04. Three older residuals stay open (knit-ios #67, #68 and #69; the ADR's limits).
  - **Remove contact** (knit-next ADR 2026-09.adgd), and a contacts list beyond New message.
  - **A share extension,** so a link shared to Knit from another app lands in Add contact.
  - **The device trial's other half:** a scan with the camera in Add contact, which needs someone at the phones, and a
    first contact between two phones that have never met. Every lab phone already holds the others' keys, and no Pixel's
    data may be wiped.
- **Companion change A3** (knit-next #101): Android finds and dials iPhones. It is the paired change `gatt-peers`, on
  `feat/gatt-peers` in both repos (knit-next ADR 2026-09.kwq2). Android reads the GATT payload of a node that
  advertises only the `0xFE30` UUID, on `GattPayloads`' rules, dials it when its own id sorts higher, and takes a
  dialed link's capabilities from the HELLO reply, so A4 rings it. Then it sets `FLAG_DIALS_GATT_PEERS`, and an
  iPhone below it waits to be dialed. Nothing in `KnitWire`, `KnitMesh` or `KnitBLE` moves: the payload, the flag and
  `weDial` were already law here. This side owns the device checks: `interop.py android-reads` is the gate, against
  the Pixel 7 (API 37) and the Pixel 3 (API 31, the pre-33 read callback) with the flag clear and again with it set,
  and then `iphone` in both orders and `iphone-wake` with the Pixel 3. knit-peer gained two test switches for them, `--never-sight` and
  `--no-gatt-payload`. The gate passed on 2026-09-29, after the payload lifetime's two new forget rules became
  shared law (ADR 2026-09.xzpt, amended), and the flag build (`8a6d1a58`) passed `android-reads`, `iphone` in both
  orders and `iphone-wake` (`.agents/context/linux-peer.md`, "What A3's flag showed"). knit-next merged it as
  `f3f9cb9d`, which is the pin. Done.
- **Companion change A4:** Android rings an iPhone's doorbell (ADR 2026-09.khjj) after the frames it writes on the
  iPhone's link, on `LinkManager`'s schedule: a GATT write without response over the link's own connection, once
  service discovery finds the doorbell. Built as knit-next `c3191717` (its ADR 2026-09.dqvb), for a peer whose
  HELLO carries `CAP_DOORBELL` (`0x1000`); it is pushed to knit-next's `main`, and in the pin. This port sends
  the bit whenever its radio serves the doorbell, and rings nothing for `typing`, `blobreq` and `keyreq`, as
  Android does. On 2026-09-27 `scripts/interop.py android-rings` passed against the Pixel 3, and so did
  `iphone-wake --sender phone --expect-wakes`, with every DM of ten locked minutes waking Knit. Still owed: the
  link-up drops that run found. Twice in three links the iPhone read a record tag outside 1..7 while the Pixel was
  still looking up its doorbell, and dropped the link. A snoop log on the Pixel did not catch one in 19 more
  relinks, and showed the Pixel keeping every L2CAP frame whole (`.agents/context/linux-peer.md`, "What A4
  showed"). A bad record's warning now carries what the link read around it, so the next one can be read from the
  iPhone's log. Android rings only links the iPhone dialed until A3, which must then take a dialed iPhone's
  capabilities from its HELLO reply rather than its advert.
- **Android windows its feed to an iPhone, and reports to one** (knit-next ADR 2026-10.5buf; ADR 2026-10.xwjc):
  knit-next `e658eb6f` (2026-10-09) lifted both of Android's iPhone gates, `BleFeedPolicy.windowed` and
  `BlobExchange.onFileProgress`, and this port windowed and reported already. Still owed: `interop.py iphone-photos`
  both ways against a Pixel at or past `e658eb6f`, to show that each side windows its feed rather than falling back
  to the pace (knit-ios #6).
- **An iPhone's links run on a 720 ms supervision timeout** (knit-next #102): iOS sets it as the central, and Android's
  stack puts it back after the doorbell lookup briefly raises it to 5 s. One dropped at about 10 m in the walk test
  (`.agents/context/linux-peer.md`, "What the walk test showed"). The fix is on Android's side: knit-next `82898694`
  (2026-09-29, in the pin) looks the doorbell up at link-up and asks for `CONNECTION_PRIORITY_BALANCED`, whose timeout
  is 5 s. The stack's put-back could land after that ask and win, 720 ms from an iPhone and 420 ms from BlueZ, so
  `3e566b1f` and `fe2eeed6` (2026-09-30, in the pin) ask again, and every link in forty ended at 5 s
  (`.agents/context/linux-peer.md`, "What the put-back race showed"). Still owed: knit-next's push, and the walk
  again with Wi-Fi Aware off on the Pixels, checking that the snoop shows the 5 s update after `bt doorbell found`
  and none back to 720 ms, and comparing the ranges.
- **What Android's more aggressive Coded PHY costs an iPhone** (knit-next `752922da`, its ADR 2026-10.yvn6 amended
  2026-10-20; read 2026-10-23, `.agents/context/knit-next.md`). An iPhone is never heard on Coded, so the change never
  acts on an iPhone's link directly, but three costs reach one, all unmeasured (`.agents/context/ble-transport.md`, "Connect"):
  - Coded-only scan windows deaf to the iPhone's advert, even while Android holds its link.
  - A peer ripened by a cold hunt can shed an out-of-presence iPhone link at the budget, now with the screen off too.
  - A failed Coded dial holds the scan for 25 s.

  Owed before any Track A ask: a trial with two Coded-capable Pixels and the iPhone, at the 6-link budget or with
  the bridge's `BLECAP` lowered. The trial reads `interop.py android-keeps-iphone`'s `bt evicting … doorbell=true` lines
  and the iPhone's sighting gaps. Raise a Track A item only if the iPhone loses its link or its sighting. The candidate
  asks: a doorbell link is never the weakest for a cold hunt's promotion, and a phone that holds one keeps its 1M
  windows. The Linux peer cannot stand in for the Coded peer, since it airs nothing on Coded.
- **Two iPhones both ways:** an iPhone rings only the peers it dialed, so of two iPhones the one with the smaller id
  cannot wake the other. A second GATT connection toward its dialer would let it; nothing needs it before two
  iPhones are on hand.
- **A receipt ahead of its DM** (knit-next #100): a receipt that arrived before the DM it acknowledges purged
  nothing, on both platforms, so the DM was carried to its expiry and offered at every exchange to neighbours that
  refused it. Back-fill's newest-first order makes it common, and so does the recipient, which sends its receipt at
  once and relays the DM after the jitter. It kept custody from matching in `iphone-soak` on 2026-09-28. knit-next
  now remembers each receipt with its sender for the tombstone's 24 h and refuses the DM on arrival when it is
  addressed to that sender (its ADR 2026-09.adpz). `CustodySync` mirrors it (2026-09-28,
  `.agents/context/custody.md`). It merged unchanged as `2efea24a`, now on knit-next's `origin/main`, and the pin
  moved past it. Still owed: an `iphone-soak` rerun with a Pixel build that holds it, whose custody
  checks should then pass. The fix refuses such a DM on arrival and purges no copy already held, and the iPhone
  holds one from 12:17 on 2026-09-28, with its receipt, which every fresh node refuses. Custody checks against the
  iPhone miss it until it expires, at 12:17 on 2026-09-29 (`.agents/context/linux-peer.md`, "What both id orders
  showed").

## Deferred by design

- **Erasing what a page's rebalance leaves behind** (ADR 2026-09.nyya, amended 2026-10-15). `secure_delete` misses an
  older copy of a row that a rebalance leaves in a page's unused space, so rarely a ratchet key outlives the sweep
  that should have taken it. Android's SQLCipher has the same leftover. On 2026-10-15 the maintainer held it for a
  paired change with knit-next, so both platforms close it the same way; it becomes a Track A item when that is
  planned. The options so far: a low-cadence `VACUUM`, which rewrites the whole file through the log and runs only
  outside a transaction, or rewriting the four ratchet tables inside the sweep's unit, which frees and zeroes every
  page they used (a probe wrote 24 pages of log for it against `VACUUM`'s 122).
- **The mesh lab:** multi-node scenarios over a lab transport and radio, `assertConverged`, seeded chaos runs
  and the mesh-lab-reviewer persona. The maintainer asked on 2026-09-25 to skip it for now, so P3 closed on
  unit tests, coverage and both sanitizers. Because the engine is synchronous, a later lab could run
  deterministically from a seed (ADR 2026-09.gq84).
- **The rest of the owner and reviewer model** (ADR 2026-10.zjmx). Three planes have a pair: Bluetooth, blobs and
  custody, and crypto. Each piece below waits on what it would review:
  - the mesh-lab reviewer, with the lab above;
  - a Wi-Fi Aware pair, if ADR 2026-10.2c6c's spike lands;
  - a Swift doc-lint like knit-next's, which flags a symbol a persona or a doc names after the code has dropped it.
    `PersonaTests` checks only the paths and ADR ids the personas cite.

- **Message features:** files, and Android's full emoji picker for reactions. Voice notes ship in every build since
  2026-11-25, on par with Android's, and the sample chats carry two (ADR 2026-11.9847); `interop.py iphone-voice`,
  Android's tap-to-transcribe (knit-next ADR 2026-10.am8d) and a voice note in the store's screenshots are still to come. Link previews ship in every build since
  2026-11-30 (ADR 2026-11.hcvg, ADR 2026-11.j45a): Android's cards drawn, `0x400` signed, and the iPhone's own fetched
  by its sender with the setting on, off by default; the sample chats have none. Their device trials passed on
  2026-12-01 (j45a), and found every redirect refused until unread bodies were drained.
  Profile photos and photos
  in chats are in flight (ADR 2026-10.nh55), reactions are in with a fixed six (ADR 2026-10.ehe6), quoted replies are
  in, in every thread (ADR 2026-10.mn29), and so are typing indicators, Android's row at a thread's foot (ADR
  2026-10.29z9), and mentions, with Android's chips and an alert of their own (ADR 2026-10.nbhj). `interop.py
  iphone-reply` and `iphone-typing` ran against a phone on 2026-11-05. `iphone-mention` still waits on A8.
- **Shared locations** (ADR 2026-11.6rgb). The receive half is in every build since 2026-11-29: a location from
  Android draws as a card that opens in Maps, and every line that names the message says "📍 Location". Sending one,
  from the thread's ⋯ menu, ships in every build since 2026-11-30, the sample chats included, from the phone's real
  position (ADR 2026-11.j45a). `DeviceLocation` passed its device trial at a simulated point on 2026-12-01. Left out, as on
  Android: live location, a place picker, and a "guide me" readout that points the way to a shared pin.
- **Search, drafts and backups.** Search has its place already: a `.searchable` on the chat list's stack, which iOS 26
  puts at the bottom on the iPhone, with Android's sections for results (Chats, People, Messages; ADR 2026-10.5waw).
- **Moderation and report.** App Store rule 1.2 requires them before a store build. Block is in (ADR 2026-10.5wgg),
  and so is screening photos from others, with Android's model in Core ML (ADR 2026-10.rpmq), and screening messages
  with Android's Detoxify model and word list (ADR 2026-10.e4kz). Report is in too (ADR 2026-10.f6kf): it deletes the
  message and blocks the person on this phone, and can email `iosreports@getknit.app`; About has the address. Terms
  of use with zero tolerance are agreed to in onboarding, and again when they change (ADR 2026-10.cgm3). Android
  has no report yet. knit-next ADR 2026-10.d62w's slur list now runs in every conversation here too (ADR 2026-10.8e2u);
  its ADR 2026-10.9rh6 is mirrored too (ADR 2026-10.spcy): the iPhone screens on sending only in Nearby, and screens
  its profile photo when it is set. App Review rejected 1.0.0 under 1.2 on 2026-10-21 for an 18+ rating and reports
  acted on within 24 hours: Knit is now rated 18+ and its terms say so, the Knit team reads emailed reports within 24
  hours, and Settings has Report a problem at the top level (ADR 2026-10.tydq). If App Review insists on ejecting
  people, a ban list fetched when a phone is online is the next step. Names are screened too (ADR 2026-11.gjtd,
  knit-next ADR 2026-11.y4pc). Our own name and status are refused when set if they hold a slur or profanity. With
  Content filtering on, someone else's flagged name shows as their alias, a flagged status shows nothing, and a group
  name with a slur shows its members' title. Deferred, as on Android: retitling notifications already posted when the
  filter turns on, names typed into a message's words, and run-together handles built on a term a real word holds
  (`bigshit`).
- **App Store readiness:** started on 2026-10-03 at the maintainer's direction. The privacy manifest and the export
  answer are in, Knit ships for iPhone only (ADR 2026-10.kedu), and `check.sh release`, `archive` and `upload` build,
  check, sign and upload the store build (ADR 2026-10.8cy5). The review notes, the listing and the export filing
  remain. The GPL exception is already in place.
- **Background discovery, the rest of it:** a locked iPhone with no link now seeks peers, scanning for `0xFE30`
  alone and dialing what it finds, whatever the order, within eight wakes a spell (ADR 2026-10.mueg). Three things
  stay open. Discovery while it holds links: near five phones the filtered scan kept Knit running three quarters of
  the time (P8's scan-filter check, `.agents/context/linux-peer.md`). Seeking again once the budget is spent,
  perhaps from `BGAppRefreshTask`. And a far side that keeps its connection after its app dies: the iPhone then never
  hears the link end while suspended (Android drops it; BlueZ with a GATT client of its own is untried), and a fix
  that needs the far side's help becomes a Track A item.
- **Done 2026-10-10: an iPhone below a flagged Android phone no longer waits for its dial.** This was the iPhone's
  twin of knit-next #103, and interop-audit finding AND-2. At the front the iPhone gives the phone a 12 s head start
  past the dwell, then dials it itself (ADR 2026-10.6eyf). Android admits a dialer it has not sighted, so no Android
  change was needed, and the Track A item is closed. In the background a lonely iPhone dials it anyway (ADR 2026-10.mueg).
- **Never on iOS:** Wi-Fi Aware as a mesh plane, the BLE side channel, LoRa, and Wi-Fi Direct. A Wi-Fi Aware lane
  for files between paired phones is the one shape left open, and a spike comes first (ADR 2026-10.2c6c). These are
  ADR-recorded scope decisions, not a backlog. Spool relays left this list on 2026-11-16 for text DMs (ADR
  2026-11.adrq, "Internet relays", above); the commons and Knit Anywhere are not in that decision.
