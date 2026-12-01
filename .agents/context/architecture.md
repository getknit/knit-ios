# Architecture

One root SwiftPM package. The Xcode project XcodeGen generates on the Mac packs its `Knit` library product
as the iOS app (`App/project.yml`, ADR 2026-09.de8f); every other target is either platform-free protocol
code that builds and tests on Linux, or a thin radio adapter for one platform. The libFuzzer harnesses live in their own package under `Fuzz/`.

## Targets

| Target | Builds on | Role | Phase |
| --- | --- | --- | --- |
| `KnitSync` | all | `Lock`, the lock every target uses in place of `Synchronization.Mutex` (ADR 2026-09.ahrr) | P6 |
| `KnitWire` | all | CBOR (kotlinx profile), wire types, registries, link records, HELLO/DIGEST, advert, NodeId/FrameId/FrameKey, UTF-16 limits, FNV fold, the spool's record layer, relay URLs and relay invites (ADR 2026-11.adrq), and a shared location's `geo:` token (ADR 2026-11.6rgb) | P1 |
| `KnitCrypto` | all | identity and bundle, node id, sign/verify, v1 DM and group seal/open, a chat photo's seal/open (ADR 2026-10.6cas), group ids, safety number, the verify code, the signed contact card (ADR 2026-10.tpr5), alias words, identities minted inside a node id window, and the spool's DM scope keys, deterministic seal and proof of work (`Scope/`, ADR 2026-11.adrq) | P2 |
| `KnitStore` | all | repository protocols and in-memory stores (messages and their status lines and reactions, groups and their rosters among them, blobs, the people blocked, and the ids of deleted messages, ADR 2026-10.u7cq), the ratchet's store unit and its form in memory, the ratchet's session store in memory and the retention rules every ratchet store applies (ADR 2026-10.5sk9), and the custody rules every store applies | P3 |
| `KnitStoreSQL` | all | the `KnitStore` protocols on SQLite through GRDB: the frozen schema, its migrations and the SQL stores, the store unit on the database, and the blob store's files beside the database | P5 |
| `KnitMesh` | all | `MeshTransport`, `LinkManager` behind a `Radio` protocol and its FILE records both ways, router, SeenSet, custody, sync, receipts, reactions (ADR 2026-10.ehe6), typing cues (ADR 2026-10.29z9), mentions (ADR 2026-10.nbhj), key recovery, blob exchange, profiles and their photos, photos in chats, conversations, groups and their roster rules, the DM ratchet's session facade, `RatchetSessions` (ADR 2026-10.5sk9), the spool plane's core in `Spool/` (one connection's record layer, `SpoolSession`, and its redial curve, `SpoolBackoff`; the heal loop, `ScopeHeal`, and the scope table; `SpoolPlane`, which `Mesh` owns beside its links, and the engine's one spool door, `MeshEngine.receiveFromSpool`; ADR 2026-11.adrq), policies, the system clock | P3 |
| `KnitAppCore` | all | one `AppSession` over the mesh, the `@Observable` view models each screen reads, collision-aware labels, faces and the profile photo's crop (ADR 2026-10.sepc), what a message carries and the photo the composer holds (ADR 2026-10.6cas), the quote a reply carries and how a thread shows one (ADR 2026-10.mn29), who a thread shows typing and the cue a keystroke sends (ADR 2026-10.29z9), the composer's mentions, their chips and where a thread's names sit (ADR 2026-10.nbhj), unread counts on the chat list and Knit's icon (ADR 2026-10.frmj), the content filter's policy and verdicts, for photos (ADR 2026-10.rpmq) and words, with the tokenizer and the room's word list (ADR 2026-10.e4kz), the notification policy, the copy catalog (ADR 2026-09.ycza), voice notes' rules: the ADTS walk and header, the waveform, the recorder, the one player and the session's reading of each note (ADR 2026-10.ue3y), the swatches every color comes from, Knit's mark parsed from Android's path data and how a thread's messages cluster (ADR 2026-10.5waw), the saved crash and hang reports, read from MetricKit's call-stack JSON, redacted, kept and turned into the bug form's link (ADR 2026-10.qhsv), Internet relays' list, switch, consent and invites, and the one serial stream of the scene's phases into the mesh (`Relays/`, ADR 2026-11.adrq), and `-seedDemo`'s scenes, radio, shown links and typists | P6 |
| `KnitWebP` | all | libwebp behind a small Swift API: a lossy still and an animated WebP written a frame at a time, which ImageIO cannot write (ADR 2026-10.m4ah) | P6 |
| `KnitSpoolNet` | all (the socket on Apple platforms) | a relay's WebSocket behind the spool plane's `SpoolSocketFactory`: the dial's address check everywhere, and `URLSessionWebSocketTask` on Apple platforms; a debug build's alone, with no product: since P6 the `Knit` target links it, and its every file, the app's one import of it and the one composition line sit inside `#if DEBUG` (ADR 2026-11.adrq) | P5 of the spool |
| `KnitBLE` | Apple | the CoreBluetooth `Radio`: central and GATT reads, peripheral with the GATT payload, L2CAP streams on one thread, restoration | P6 |
| `Knit` | iOS | the SwiftUI screens, `@main` and the app delegate, the Keychain store, MetricKit's collector (ADR 2026-10.qhsv), notifications, the unified log, the verify code's QR image and scanner (ADR 2026-10.65xx), Add contact and the contact links that open it, by `knit://` or as getknit.app's universal links (ADR 2026-10.tpr5), faces and the photo picker, cropper and viewer (ADR 2026-10.sepc), photos in threads and the viewer's Save (ADR 2026-10.6cas), voice notes' microphone, player and decoder, in a debug build alone (ADR 2026-10.ue3y), Block and the people blocked (ADR 2026-10.5wgg), the content filter's Core ML photo and text models (ADR 2026-10.rpmq, ADR 2026-10.e4kz), the composition root, a debug build's Internet relays: their settings, consent sheet and Keychain items, and the spool's socket factory (ADR 2026-11.adrq), and a debug build's bridge, over USB and on a pinned Wi-Fi network (ADR 2026-09.kwa8, ADR 2026-10.dz8d) | P6 |
| `KnitBlueZ`, `CDBus`, `CBluetoothShim` | Linux | the BlueZ `Radio`: one `poll` thread over a libdbus connection and LE CoC sockets; advert, scan, and serving and reading the GATT payload | P4 |
| `KnitControl` | all | the JSON-lines control protocol: commands, replies and event lines over a `Mesh` (`MeshControl`), spoken by `knit-peer` and a debug build of the app (ADR 2026-09.kwa8); the bridge's Wi-Fi pins and commands (`RouterPin`, `WiFiCommand`, ADR 2026-10.dz8d) | P8 |
| `KnitPeer` | all | the peer's logic: options, its state directory, keygen and the scan report | P4 |
| `knit-peer` | Linux and macOS (a stub `main` elsewhere) | the headless peer: `KnitPeer` on the BlueZ radio, on the adapter with the ATS2851's address unless told otherwise, or on a Mac on KnitBLE's CoreBluetooth radio for checklist M (ADR 2026-09.vcdk) | P4, P7 |
| `KnitLabSupport` | all | LabTransport, LabRadio, LabClock, MeshLab: deferred (`.agents/memory/roadmap.md`) | later |

Platform-only code sits behind `#if canImport(CoreBluetooth)`, `#if canImport(SwiftUI)`, `#if os(iOS)` or
`#if os(Linux)`, so `swift build` works everywhere and an Apple-only target compiles to an empty module on
Linux. The Linux build is therefore the proof that the platform-free targets import no Apple framework.

## Seams

- **Everything above the radio talks only to `MeshTransport`.**
- **One `LinkManager` owns dialing and admission for every radio**: the HELLO exchange, the tie-break,
  duplicate and stale-link handling. KnitBLE and KnitBlueZ only move bytes. Links are keyed by link
  instance, never by node id: on Android, closing a replaced link removes its replacement
  (`BluetoothMeshTransport.kt:787` and `:806`).
- **One importing target per framework**, each enforced by a SwiftLint custom rule in `.swiftlint.yml`:

  | Framework | Only in |
  | --- | --- |
  | CoreBluetooth | `KnitBLE` |
  | SwiftUI and UIKit | `Knit` |
  | Security (the Keychain) | `Knit`'s `KeychainSecretStore`, and a debug build's `KeychainRelayStore` for relay addresses (ADR 2026-11.adrq) |
  | Network | `Knit`'s `LinkPreviews/` (`PathInternetGate`, ADR 2026-11.j45a), and `BridgeListener` and `WiFiGate` in a debug build |
  | `URLSession`, `URLRequest` and the WebSocket task | `Knit`'s `LinkPreviews/` (ADR 2026-11.hcvg), and `KnitSpoolNet` and its tests (ADR 2026-11.adrq) |
  | Vision, VisionKit and CoreImage | `Knit`'s `Codes/`, which draws and scans verify codes |
  | AVFoundation, AVFAudio, AudioToolbox and CoreAudio | `Knit`'s `Codes/`, for the camera's permission, and `Voice/`, which records, plays and decodes voice notes (ADR 2026-10.ue3y) |
  | PhotosUI, Photos, ImageIO, UniformTypeIdentifiers and CoreTransferable | `Knit`'s `Images/`, which picks, decodes, encodes and saves photos |
  | CoreML | `Knit`'s `Moderation/`, which runs the content filter's photo and text models (ADR 2026-10.rpmq, ADR 2026-10.e4kz) |
  | StoreKit | `Knit`'s `Platform/`, which reads the storefront for Support Knit (ADR 2026-10.zv5c) |
  | MapKit, CoreLocation and CoreLocationUI | `Knit`'s `Location/`, which opens a shared location in Maps and reads this phone's position for Send Your Location (ADR 2026-11.6rgb, ADR 2026-11.j45a) |
  | GRDB | `KnitStoreSQL` |
  | libwebp | `KnitWebP`, and `KnitWebPTests`, which reads back what it writes |
  | CDBus and the socket shim | `KnitBlueZ`, and `KnitBlueZTests`, which hosts a fake BlueZ |
  | CryptoKit | nowhere: import swift-crypto's `Crypto`, which is CryptoKit on Apple platforms |

## Time, randomness and logging

- **The mesh takes two clocks:** wall time for `sentAt`, monotonic time for timers and timeouts.
- **Randomness comes from an injected generator:** frame ids and relay jitter. With both injected, the lab
  can drive a scenario to a known outcome and chaos runs reproduce from a seed. SwiftLint bans `Date()`,
  `Task.sleep`, `UUID()` and `.random(` in the protocol targets.
- **`identifierForVendor`** reaches `KnitCrypto` as a value, not as a UIKit call.
- **Logging goes through a small `KnitLog` protocol.** `print` is banned in `Sources/`, and knit-peer writes
  its JSON lines to standard output directly. The app writes JSON lines to the unified log (`UnifiedLog`),
  every level in a debug build and warnings only in a release one.
- **The real clocks are `SystemClock`** in `KnitMesh`, the one file the clock ban exempts. The app and knit-peer
  inject it; tests inject their own.

## Concurrency

- **Language mode:** Swift 6, with complete concurrency checking.
- **One actor, synchronous state machines:** `MeshEngine` and `LinkManager` are synchronous classes that keep
  their timers as deadlines. The `Mesh` actor owns both, feeds them what the `Radio` reports through its
  AsyncStream, and runs one timer task aimed at the earliest deadline (ADR 2026-09.gq84).
- **Radio threading:** CoreBluetooth delegates run on one serial queue. L2CAP `Stream`s run on a dedicated
  run-loop thread inside one class.
- **Locks:** `KnitSync`'s `Lock`, `Mutex`'s API over a pthread mutex that TSan can see (ADR 2026-09.ahrr).
  `Atomic` is fine where one word is enough. A database transaction sits outside
  any crypto lock, the same ordering as knit-next's `rules/mesh.md`.

## Storage

- **Database:** GRDB over SQLite, one `knit.sqlite` in a directory of its own, with file protection
  `completeUntilFirstUserAuthentication` (the mesh runs while the phone is locked), excluded from backups
  (ADR 2026-09.nyya).
- **Schema:** an append-only list of literal SQL migrations; v1 to v17 are frozen, v3 adding groups and the
  status lines' `kind`, v4 the blob index and the photo hashes, v5 what a message carries, v6 the people
  blocked (ADR 2026-10.5wgg), v7 what the content filter made of a message (ADR 2026-10.e4kz), v8 the ids of
  deleted messages and the photos they carried (ADR 2026-10.u7cq), v9 reactions (ADR 2026-10.ehe6), v10 to v12 a
  photo's size, frames and names (ADR 2026-10.6cas, ADR 2026-10.f3mv), v13 the quote a reply carries (ADR
  2026-10.mn29), v14 the people a message mentions (ADR 2026-10.nbhj), v15 which messages nobody has read (ADR
  2026-10.frmj), v16 a peer's ratchet prekey and the one our profile names, v17 the DM ratchet's sessions, and v18 the
  group form's chains, keys and seed outbox (ADR 2026-10.5sk9). Every table is `STRICT` and every string is a UTF-8
  `BLOB`, because GRDB cuts a bound `String` at its first NUL, and reads back with every byte, a leading U+FEFF
  included (`Row.text`, ADR 2026-09.jc2x).
- **Blobs:** photos are files named by their hash in `Blobs/`, inside the database's directory, so they share its
  protection and backup exclusion. The `blobs` table indexes them, and the sweep when the store opens squares the
  two (ADR 2026-09.nyya, amended 2026-10-03). A removal deletes a file only once the row's removal commits (amended
  2026-10-15).
- **Errors:** a SQL store answers as if nothing were there and reports the error to the closure the app hands
  `KnitDatabase`, because the store protocols cannot throw. Inside the ratchet's store unit the error also fails the
  whole unit, except a blob's file error, which fails nothing (ADR 2026-10.5sk9). The closure can run on the writer's
  queue, so it never blocks on the main actor or touches the database.
- **Keys:** the Keychain, as `…AfterFirstUnlockThisDeviceOnly`. A reinstall finds them and keeps the identity,
  and onboarding republishes its profile (ADR 2026-09.tkww).
- **At rest:** every connection zeroes what it deletes (`secure_delete`), and the ratchet's sweep runs a truncating
  checkpoint as it commits, unless a reader holds the log then. So keys that must die leave the file and its log by
  the next such sweep, short of a rare older copy that a page's rebalance leaves behind (ADR 2026-09.nyya, amended
  2026-10-15).
  **SQLCipher** still waits: its key would sit under the same after-first-unlock class as the file.
- **The Linux peer** uses the in-memory stores. The store contract tests run against both.

## Dependencies

- **Shipped:** swift-crypto and GRDB.swift.
- **Pinned:** `Package.resolved` is committed, and CI builds with `--only-use-versions-from-resolved-file`.
- **Tracked:** `RepoConventionTests.NoticesSyncTests` fails until every resolved package has a row in
  `THIRD-PARTY-NOTICES.md`.
- **The permissive-license rule** covers what ships in the app. knit-peer links libdbus (AFL-2.1 or
  GPL-2.0-or-later), which is fine for a tool that is never distributed.
