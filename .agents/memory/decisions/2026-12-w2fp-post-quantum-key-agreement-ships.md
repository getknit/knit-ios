---
id: "2026-12.w2fp"
slug: post-quantum-key-agreement-ships
title: "post-quantum key agreement ships on iPhones running iOS 26 or later, through CryptoKit alone"
date: 2026-12-04
topics: [crypto, security, identity, interop, wire, platform]
---

# ADR 2026-12.w2fp — post-quantum key agreement ships on iPhones running iOS 26 or later, through CryptoKit alone

Status: Accepted (2026-12-04) by the maintainer, as the `pqxdh` contract amends it (amended 2026-12-05, below, flipped on at revision 35, and on in debug builds alone since revision 43). The iOS
half of knit-next ADR 2026-11.d97g ("post-quantum key agreement ships additively and the wire break makes it mandatory",
proposed 2026-11-30, amended 2026-12-04). It follows d97g phase by phase and stands or falls with it. It first recorded
research and a design; the code shipped with the `pqxdh` paired change (the amendment below). No dependency changed, and
ADR 2026-09.txqp's iOS 18 floor stays. Every wire change in it is a paired change (`.agents/rules/paired-change.md`), and the work is the crypto
plane's: `crypto-owner` writes it, `crypto-reviewer` and `security-reviewer` review it (`.agents/rules/owners.md`).

**Context:** d97g gives knit-next a post-quantum key agreement in three phases, each paired with this port.

- **Phase 1, additive.** 1a roots the DM ratchet in PQXDH as `EncEnvelope.v = 4`, with a signed ML-KEM-1024 prekey.
  1b gives the LoRa compact DM a post-quantum pair secret. 1c adds an X-Wing link key share. 1d covers hybrid TLS and a
  stronger backup recovery key. 1e endorses an ML-DSA-87 identity key on a new `pqkeys` frame, behind a downgrade lock.
- **Phase 2** makes it mandatory at the next wire break. **Phase 3** heals sessions with post-quantum generations.

Its adversary is the recorder: someone who keeps ciphertext now and reads it once a quantum computer exists. Custody and
the spool make that easy, since both hand DM ciphertext to strangers' phones and to servers for a day or two.

On iOS, where the primitives come from sets the design. Checked on 2026-12-04 against the pinned swift-crypto 5.0.0
(`Package.resolved`, `a9d1d5ab`):

- **On Linux,** `Crypto` implements `MLKEM768`, `MLKEM1024`, `MLDSA65`, `MLDSA87` and `XWingMLKEM768X25519` over its
  vendored BoringSSL. knit-peer and every Linux test have them unconditionally.
- **On Apple platforms** the same module re-exports CryptoKit (the `#if canImport(CryptoKit)` that opens
  `Sources/Crypto/KEM/MLKEM.swift` and `Sources/Crypto/Signatures/MLDSA.swift`), and CryptoKit's post-quantum types
  start at iOS 26 and macOS 26. swift-crypto builds BoringSSL only for other platforms (the `Crypto` target's
  `CCryptoBoringSSL` dependency is `.when(platforms: nonDarwinPlatforms)`, its `Package.swift:140`), and
  `CCryptoBoringSSL` is not a product. So nothing in the dependency tree reaches ML-KEM or ML-DSA on iOS 18 to 25.
- **The floor is iOS 18** (`Package.swift:49`, `App/project.yml:7-8`, ADR 2026-09.txqp). iOS 26 drops the iPhone XS,
  XS Max and XR, which stay on iOS 18 (txqp).

The maintainer chose on 2026-12-04 to start with what needs no vendored library, so post-quantum protection reaches
only iPhones on iOS 26 or later. LoRa is listed as never on iOS (`.agents/memory/roadmap.md`, ADR 2026-09.zwdp), and an
iPhone keeps no backup today (ADR 2026-09.tkww). The maintainer expects both to come, each through an ADR of its own
first, so this design leaves room for them.

**Decision:** iOS takes d97g's Phase 1 through swift-crypto alone, gated per device on iOS 26.

- **What ships, in d97g's order.**
  - **1a, PQXDH as v4.** The signed ML-KEM-1024 prekey on `pqkeys`, the v4 envelope with its `PqInit`, d97g's
    `sessionRoot`, and the re-root of existing sessions through the replacement path.
  - **1e, the post-quantum identity.** ML-DSA-87 on the same `pqkeys` frame, pinned once per node id and never changed,
    with the downgrade lock. It ships in the same release as 1a, for d97g's classical-forger reason.
  - **1c, the link key share.** X-Wing in `LinkSeal`'s handshake on the L2CAP link, after 1a and 1e, on the same gate.
  - **1d's TLS needs no code.** On iOS 26 `URLSession` offers X25519MLKEM768 by default, and the spool client is a
    `URLSessionWebSocketTask` (`Sources/KnitSpoolNet/URLSessionSpoolSocket.swift:73`). Whether a relay picks it is up
    to knit-spool.
  - **1b and the backup key** wait for LoRa and backups on iOS (Considerations, below). **Phase 3** follows d97g once 1a
    has run in the field, on the same gate. **Phase 2** is settled when d97g's break is scheduled (below).
- **The gate is the OS, read at launch.**
  - d97g's new capability bit joins `Capabilities.local`. Our profile drops it the way it drops `ratchetSuite` when the
    ratchet's switch is off (`Sources/KnitMesh/Engine/MeshStores.swift:206`): when `#available(iOS 26, macOS 26, *)`
    fails, when the post-quantum switch is off, or when no ML-KEM prekey is kept. d97g's sender rule does the rest:
    a peer seals v4 only to a pinned bit and a verified `pqkeys` prekey.
  - The switch works like the ratchet's: a Debug build's `-pq on|off` and knit-peer's `--pq` and `--no-pq` (working
    names). It is off by default until the paired change's interop run passes, then on wherever the OS allows, as the
    ratchet's flip went (ADR 2026-10.b4yk).
  - **An iPhone on iOS 18 to 25** sets no bit, mints and publishes no `pqkeys`, and seals v3. It relays and keeps v4
    envelopes and `pqkeys` frames in custody like any other frame. It pins nothing post-quantum, because it cannot
    verify ML-DSA, and it never seals on a peer's bit.
  - **The first launch on iOS 26** mints the ML-DSA-87 identity key and the first ML-KEM-1024 prekey, and publishes
    `pqkeys` and the bit. It verifies and pins the `pqkeys` frames it holds in custody and asks `KeyExchange` for the
    rest. Then d97g's re-root takes every session whose peer carries the bit, which means one OS update re-roots all of
    them at once, each frame ~1.6 kB larger until its session confirms. The paired change's trial measures that burst.
- **The keys live in the identity's Keychain item, never in the Secure Enclave.**
  - The ML-DSA-87 seed (32 B, `seedRepresentation`, FIPS 204's ξ) and each ML-KEM-1024 prekey's seed (64 B, `d‖z`)
    join the CBOR map already there as new entries (working names `pqSigningSeed` and `pqPrekeys`). That map holds
    `signingSeed`, `agreementScalar`, `prekeys` and `answered`, stored as `…AfterFirstUnlockThisDeviceOnly` (ADR
    2026-09.tkww).
  - `PrekeyRing.persist` keeps every other entry when it rewrites the map
    (`Sources/KnitCrypto/Ratchet/PrekeyRing.swift:190-204`), so a build from before v4 never drops them. A reinstall
    keeps them with the classical keys (tkww).
  - A prekey is an `MLKEM1024.PrivateKey`, never a `OneTimePrivateKey`. A prekey answers inits for five rotations, and
    the one-time type is non-copyable with no stored form.
  - The ML-DSA key is minted once per node id. A store that cannot answer throws rather than mints, as
    `IdentityKeys.load` does for the classical keys (`.agents/context/crypto.md`).
  - This port does not use CryptoKit's `SecureEnclave.MLDSA87`. Peers pin the post-quantum key permanently, so a path
    that brings back the classical keys without the same ML-DSA key would leave the phone refused by every peer for
    good. With one item, nothing restores one key without the other, and it is the form a backup will carry (below).
- **What iOS needs d97g to pin,** asked of the paired change. CryptoKit fixes each of these, and Android can match it:
  1. **The ML-DSA identity is a software key on Android too,** wrapped as the classical keys are and backed up with
     them, not a Keystore or TEE key. d97g's 1e counts both platforms' hardware support in ML-DSA's favour.
  2. **Pure ML-DSA, an empty context, and the label inside the signed bytes,** as the Ed25519 signatures already carry
     theirs. swift-crypto's ML-DSA has `signature(for:)` and `signature(for:context:)`, and no pre-hash form.
  3. **X-Wing is draft-06 here,** on both backends (`Sources/Crypto/KEM/XWing.swift:32-33`; CryptoKit, per d97g), and
     iOS cannot move off it without vendoring. Either Android matches draft-06 byte for byte, or 1c combines ML-KEM-768
     and X25519 under Knit's own HKDF label, which both sides can do identically.
  4. **Vectors are checked by decapsulating and verifying.** Neither backend offers a seeded encapsulation
     (swift-crypto's `encapsulateWithSeed` is internal, `MLKEM.swift:58`) or a deterministic signature. So a vector
     carries a seed, a ciphertext and the shared secret, or a public key, a message and a signature. A malformed
     encapsulation key that every side refuses joins them.
  5. **A `pqkeys` frame is admitted on its Ed25519 flood signature alone,** and its ML-DSA signature is checked only
     when it is pinned. An iPhone on iOS 18 to 25 can then relay it, and no relay spends ML-DSA verifies on frames it
     only carries.
  6. **`pqkeys` is ordered by a wall-clock version,** `max(now, last + 1)`, as the profile is (tkww), so a reinstalled
     iPhone's next frame outranks what peers hold.
  7. **1b's `pqPair` goes only to peers with LoRa direct (`0x10000`).** An unknown ctl is a silent no-op here
     (`Sources/KnitWire/Payload/MessageContent.swift:14`), so an iPhone never acks one, and an outbox that waits for its
     ack never drains.
- **The planes.**
  - There is no fast path to fit. Every frame to or from an iPhone crosses an L2CAP link (ADR 2026-09.zwdp), and a link
    record takes 512 KiB (`Sources/KnitWire/Link/LinkRecord.swift:43`). The ~1.6 kB frames before a session confirms
    and the ~9 kB `pqkeys` frame fit.
  - Custody keeps one `pqkeys` frame per sender, the newer replacing the older, under the rule Android writes. Its ~9 kB
    is well under the 61,440-B frame cap (`Sources/KnitStore/Custody/CustodyLimits.swift:48`), and the profile's
    8,192-B cap does not apply to it.
  - `KeyAnswerBudget` is this port's own bound (ADR 2026-10.f5zs). Its 256 KiB burst was sized for 2 KiB profiles
    (`Sources/KnitMesh/Recovery/KeyAnswerBudget.swift:16-19`) and covers about 30 `pqkeys` frames. `pqkeys` answers
    take a bucket of their own, so they never starve a profile answer. Its size is set once the frame's is final.
- **Phase 2 on iOS is settled when d97g's break is scheduled.** The choice is between raising the floor to iOS 26,
  which ends this ADR's gate and drops the XS, XS Max and XR, and vendoring an implementation for iOS 18 to 25. Until
  then the floor stays at iOS 18.

**Considerations, not decided here:**

- **The phones left out.** An iPhone on iOS 18 to 25 keeps classical sessions with everyone. That is every XS, XS Max
  and XR, and anyone who has not updated.
  - The recorder reads its DMs, and every group it belongs to: a member's group seed rides that member's pairwise
    session, so a group is only as strong as its weakest pairwise session (d97g).
  - It never claims its post-quantum identity. If Ed25519 turns out weaker than believed, d97g's classical forger can
    claim it first, and the downgrade lock then refuses the real one. Shipping 1e with 1a does not cover a phone that
    cannot run 1e.
  - App Store Connect's OS split decides whether vendoring is worth a new C dependency and a third implementation to
    pin by vectors. Read it before Phase 2, or sooner if a classical attack on Ed25519 or X25519 is confirmed (d97g's
    open question 9).
- **LoRa on iOS.** It needs its own ADR first, since it is listed as never on iOS (roadmap, ADR 2026-09.zwdp). When it
  comes:
  - The iPhone sets `0x10000`, reads and acks 1b's `pqPair`, and keeps both pair key sets in its index through the
    window d97g describes, as Android's `LoraDirectSeal` does.
  - `pqPair` is only worth something inside a v4 session, so an iPhone on iOS 18 to 25 would air classical compact
    DMs: message content, not metadata, readable by anyone with a receiver. Whether LoRa on iOS waits for iOS 26
    belongs in that ADR.
- **Backups on iOS.** Today nothing leaves the phone: the identity is `…ThisDeviceOnly` and the database is excluded
  from backups (tkww). The roadmap's restore item covers restoring the same phone from its own backup. When a Knit
  backup comes:
  - It carries the post-quantum seeds in the same record as the classical keys. That is why they share the Keychain
    item and stay out of the Secure Enclave.
  - Its recovery key starts at d97g 1d's bar (at least 128 bits, or Argon2id), not at Android's present 30 digits.
  - **A post-quantum identity cannot be restored onto a phone below iOS 26.** Peers hold its bit under the downgrade
    lock, so they seal v4 to it and refuse its classical inits, and that phone can do neither. On an OS without the
    primitives, the restore has to refuse, or leave the identity behind.
  - If iOS reads Android's backups (`docs/BACKUP_FORMAT.md` in knit-next), the seed encodings become a format both
    sides share. FIPS 203's `d‖z` and FIPS 204's ξ are the forms CryptoKit imports and exports, so Android stores
    those too.
  - The open restore problem, where a restored phone's prekey goes out at version 0 and peers ignore it, would hit
    `pqkeys` the same way unless ask 6 holds.

**Ruled out:**

- **A vendored ML-KEM and ML-DSA for iOS 18 to 25, now.** The maintainer's choice (2026-12-04). It costs a new C
  dependency, a third implementation to pin by vectors beside CryptoKit and BoringSSL, and its own security review, for
  a share of phones nobody has measured yet. Revisit it with the OS split (above).
- **Raising the floor to iOS 26 now.** It drops the XS, XS Max and XR for a phase that is additive by design. d97g's
  break is the natural point.
- **swift-crypto's BoringSSL on Apple platforms.** It is not built there and not a product, and forking the package to
  expose it amounts to vendoring.
- **A Secure Enclave identity key,** for the restore reason above.
- **A `OneTimePrivateKey` prekey,** which cannot be stored.

**Consequences / limits:**

- **Two kinds of iPhone until Phase 2,** with the protection decided by the OS, not the app version. Any claim about
  post-quantum protection in `SECURITY.md`, the README or the encryption sheets names iOS 26 and the phone on the other
  end (`.agents/rules/copy.md`'s rule on scoping security claims).
- **Linux tests BoringSSL, the phone runs CryptoKit.** `#available` is always true on Linux, so the two-engine tests
  take the post-quantum path unless the switch turns it off. The vectors therefore also run in the Mac's test pass on
  macOS 26, the only place CryptoKit's implementation runs before a device.
- **The riskiest code is d97g's too:** re-rooting existing sessions through the replacement path, where knit-next found
  pairs stranded before (knit-next's ADR 2026-09.pz9g, ADR 2026-11.sfms and #174). Here an OS update re-roots every
  eligible session at once.
- **Not covered:** a forger with a quantum computer before Phase 2, traffic recorded before a session re-roots, the
  spool pair scope (classical, d97g), and iPhones below iOS 26 (above).
- **Kept true by** nothing yet. These are the guards the implementation owes:
  - `KeyedVectorTests` entries for the v4 root and AAD, `pqkeys` and the refused encapsulation key, read from
    knit-next's `keyed-v1.json` and run on Linux and in the Mac pass.
  - A test that today's build drops a v4 envelope locally and still carries it (d97g's `InboundPipelineTest` case).
  - A two-engine test: a v4 pair, and a pair where one side's switch is off (an iPhone on iOS 18 to 25), which seals
    v3 both ways and carries v4 frames it cannot open.
  - A two-engine test: the switch turns on at a launch (the OS update), that side mints and publishes, and both sides
    re-root and converge.
  - A pin test: a newer profile or `pqkeys` frame that drops the key or the bit is refused (d97g's).
  - An identity test: the stored map keeps `pqSigningSeed` across a prekey rotation written by today's `PrekeyRing`,
    and a store that cannot answer mints no ML-DSA key.
  - `KeyAnswerBudget` tests for the `pqkeys` bucket.
  - The paired change's interop run against knit-next, and a device trial on an iPhone running iOS 26 or later.

**Amended 2026-12-05 (the `pqxdh` contract, revisions 1–18):** what shipped on `feat/pqxdh`, `171bfc76` to
`0983c1fa`, with post-quantum off by default until the interop run passes. Where the body above and the contract
disagree, the contract wins. The code cites the phases it was built in, 1, 2a (pins, lock, publish), 2b (wants, spool),
2c (keep-set lock, serve rule), 3a (v4) and 3b (refusal, re-root); their rules are filed below by topic.

- **Scope.** 1a and 1e only. 1b, 1c, 1d (TLS and the backup key), safety number v2 and the contact card's `pq` field are
  later orders, and so are Phase 2, Phase 3, a vendored implementation and the floor.
- **What the body got wrong.**
  - **`pqkeys` is not custodial** (contract §5): never in custody, a digest or a custody round, after the `commons`
    precedent, and `custody-v1.json` does not move. A build relays it and may keep it to serve (below). A v4 envelope
    is a `chat`, carried as any DM is.
  - **The ML-DSA-87 key is derived from the Ed25519 seed, never stored** (HKDF under `knit/pq/v1/mldsa87`, §3). There
    is no `pqSigningSeed`, and ask 1 is moot: every copy of the identity regenerates the same key, so the pin can't be
    lost on its own.
  - **The identity's Keychain map** also holds `presenceLast` (ADR 2026-11.prsp), and now `pqPrekeys` (each KEM
    prekey's 64-byte seed `d‖z` with its Ed25519 signature, newest first) and `pqPublished`. `PrekeyRing.persist` writes
    every other entry back as stored.
  - **`CAP_PQ` (`0x1000000`) never joins `Capabilities.local`.** It rides the signed profile alone, beside the ratchet
    bits, never a HELLO or an advert. `0x200000`, `0x400000` and `0x800000` are Android's.
  - **The Mac runs macOS 27** (27.2.1), not 26. Its CryptoKit accepted an out-of-range encapsulation key at import
    (revision 2), so each port runs FIPS 203's modulus check itself.
  - **The planes.** A sealed link's record (ADR 2026-11.6zhj) is at most 65,552 B, not 512 KiB, and the ~9 kB
    `pqkeys` frame and a first v4 frame (1,895 B signed, measured; a confirmed v3 frame is 238 to 255 B) fit. The spool
    is a second carrier of DMs in debug builds (ADR 2026-11.adrq), and its DM scopes admit v4 and `pqkeys` (below).
  - **A build that can't open v4,** a shipped iPhone or one whose post-quantum is off, drops it as `.cannotOpen` and
    still carries it.
  - **An OS update doesn't re-root every session at once** (the re-root, below).
- **The wire** (`KnitWire`; contract §1, §4 to §6), all additive.
  - `FrameType.pqkeys`: `relay = true`, a canonical 22-character id, and `PqKeysContent { version, kem: PqPrekey { id,
    pub, sig }, idk: PqIdentity { pub, sig } }`, every field required. A frame is about 9 kB signed, and the door drops
    one whose `signed` passes `MAX_PQKEYS_SIGNED_BYTES` (10,240) before decode. Admission needs only the Ed25519 frame
    signature (ask 5 holds).
  - Nullable fields, each declared last: `ProfileContent.pqv` (our newest `pqkeys` version, present exactly with
    `CAP_PQ`), `KeyRequestContent.pq` (`[PqWant { n, v }]`, at most 32) and `RatchetInit.pq` (`PqInit { kpkid, kct }`).
    Ctl 14 is `CTL_PQ_ROOT`; 12 and 13 are Android's.
  - **What v4 covers:** a DM frame that carries a post-quantum init, and no other frame. Everything an initiator seals
    from the init until the session confirms is v4, signed and in the named layout: messages, ticks, ctl DMs, seed DMs,
    resets and re-roots. After that, frames are v2 and v3 byte for byte under the post-quantum root. The group form
    stays v2 (its compact form takes the next free version), and a walkie chunk is never v4.
  - Asks 2, 4 and 6 hold. Asks 3 and 7 wait with 1c and 1b.
- **The mode and the switch** (contract §2). `PostQuantumMode` is decided once, in the engine's `init`: `off`, `on`,
  `kept` (switched off after this identity published or pinned) or `undecided` (the store couldn't say). Every mode but
  `off` runs the ratchet. The switch is a Debug build's `-pq on|off`, kept under `debug.launch.postQuantum`, and
  knit-peer's `--pq` and `--no-pq`; a release build has none. The OS gate is injectable, so Linux tests run the iOS 18
  to 25 path.
- **Our own keys and the publish** (contract §3 and §4).
  - The KEM prekey rotates with the X25519 one, every 7 days, and the newest five are kept. `kpkid` has its own space,
    from 1. A store that can't answer mints nothing, and the heal mints a KEM prekey that missed its rotation.
  - A publish reserves `max(now, published + 1, kept + 1)` in the identity's item (`reservePqVersion`), signs, keeps
    the frame in `own_pqkeys_frame` with a pending flag, and floods it at once if a neighbour is linked, or else at the
    first link-up, the same bytes under the same id (revision 9). A failure airs nothing, and the next heal signs the
    next version under a new id, so no id is signed twice. There is no 12 h republish.
  - One profile edit carries `prekeyId` and `pqv`. `CAP_PQ` rides exactly while the profile carries `pqv`, so an
    undecided mode drops the bit from our next profile, and peers keep it, sticky.
- **Receiving, pinning and the lock** (contract §4 and §8).
  - The nine steps run the cheap checks first. A version more than 5 minutes ahead, or older than 28 days, is refused
    in every mode (`pqKeysVersionRefused`, revision 8), so a peer whose clock runs a month slow stays classical, never
    locked and never ready. A frame at the watermark is taken when no KEM prekey is held for its sender (revision 10).
  - **The churn limit,** this port's own: outside the keep set, one version per sender per 10 minutes, from a shared
    bucket of 32 refilled one per 10 s, so a swarm buys at most 360 ML-DSA verifies an hour.
  - **The keep set** is `isAccepted(peer, Acquaintances, blocked:)`: a DM the user accepted or started, or a co-member
    of a group they accepted, and never a blocked peer (revision 4). A session alone doesn't count.
  - **The lock binds the keep set alone** (revision 10, the maintainer's decision). A peer is locked once its ML-DSA
    key is pinned and it is in the keep set. A locked row keeps its ratchet bits and prekey against any profile.
    A pinned stranger's profile clears them as today, through `PeerStore.upsertUnlocked`, which reads the pin and the
    keep set again in its own unit; the store's guard fails closed on every other writer. `CAP_PQ` is sticky for every
    pin.
  - **Storage.** Schema `v33-post-quantum` adds the peers' post-quantum columns, `pqkeys_frames`, `own_pqkeys_frame`
    (with the spool wrapper), `own_profile.pqv` and five session columns, and fills `lastUnreadableResetAt` from
    `lastResetSentAt`, as Android's v42 does; it is tested from v21, v28 and v32. Frames kept to serve are the keep
    set's newest and a 256 KiB pool for the rest, flood-only strangers evicted first; revisions 37 and 39 made it three
    tiers (below). Off and
    undecided builds keep frames that pass the cheap checks, and never pin, count or ask.
  - **The doorbell:** `pqkeys` is upkeep and never rings (ADR 2026-09.khjj, amended).
- **Fetching `pqkeys`** (contract §5).
  - `PqKeyWants`, apart from the profile wants, holds 64, 16 of them for peers outside the keep set (revision 8's one
    want after a refused classical init). A full table refuses. A want ends at a pin, at its 30-minute life, which
    only a raise renews, or once none of its reasons holds (a block, an un-accept, a group left).
  - The first ask waits 30 s for the flood, then a cooldown doubles from 30 s to 15 minutes. The author is asked while
    linked. After two asks, or at once when the author is unlinked, each ask adds one more `CAP_PQ` neighbour, keep set
    first and never a blocked one.
  - A holder answers a `keyreq`'s first 32 `pq` wants at the version asked or above, byte for byte and `relay = false`,
    and never forwards or remembers one. **An asker outside its keep set gets our own frame alone** (revision 10, the
    maintainer's decision), and an asker on an unproven link counts as outside it (revision 12, knit-ios #25). Each
    keep-set asker has a 40 KiB bucket refilling 1 KiB/s, and everyone else shares one such bucket. The profiles' budget
    keeps its numbers.
  - Not taken: `Router.reopen` on a transient drop, since its guard would drop a `pqkeys` copy as unverified.
- **The spool** (contract §5, revisions 3, 5 and 10). One persisted wrapper of our frame (the same content under a new
  id, `sentAt` and frame signature) serves every scope. A round re-wraps it once it is 24 h old or dated more than 5
  minutes ahead, stores it before any push, and sends it only to a live scope whose peer carries `CAP_PQ`. It counts in
  the scope's digest, and its push is accounted as it lands. A pulled `pqkeys` goes to `handlePqKeys` alone, never
  carried, marked seen or bridged. iOS has no pair scope.
- **Sealing and the lock's refusal** (contract §7 and §8).
  - The seal picks the form from the row inside its unit (`DmScheme`): v4 while our own post-quantum init is
    unconfirmed, then v3 or v2. It reads a `PostQuantumTarget` there too: `ready` (a KEM prekey pinned from a frame no
    older than 28 days), `waiting` (a locked peer we aren't ready toward, or a read that failed) or `classical`. While
    waiting, no session starts and no v1 goes; the DM waits for the pin, which flushes it. A receipt or reaction keeps
    its existing fallback (revision 14). Ticks and key requests start a session as any seal does, v4 toward a ready
    peer.
  - **The kind rule.** A post-quantum init beats a classical one whatever the ids, a race lost by kind never reclaims,
    and a classical init never replaces a post-quantum root (`downgradeRefused`). The remnant guard goes by kind first,
    then by ids (revision 13). The header is checked before any key work, and the `pe = 0` base is the X25519 prekey
    alone only for the anchored init.
  - **A locked peer's classical init, or its v1 DM to us, is refused.** Every signed refusal counts as
    `pqDowngradeRefused`, re-serves and spool copies included (revision 16). A pinned stranger's classical init opens as today; one
    the kind rule refuses is dropped uncounted, and a lock that can't be read leaves the frame for the replay. Only a first verdict that may be evidence goes on,
    past the era gate, our own pending v4 init, the v1 pin rule (`sentAt ≥ pinnedAt − skew`) and the 6 h floor on
    `lastUnreadableResetAt`, to a v4 reset at once, a threshold of one. When we aren't ready, it raises one want
    instead.
  - **Contacts uncapped, rosters capped** (revision 16, the maintainer's decision). A direct contact is reset at once.
    Peers in the keep set only through a group roster share 4 resets an hour, past which the 3-frame heuristic decides
    (`pqRosterResetsDeclined`).
- **The re-root** (contract §9) fires on a classical session toward a ready peer.
  - It goes at once only from the smaller id, toward the keep set, on a session with a DM in the last 7 days (revision
    10), paced by `PqRootPacer` (4 in flight, 30 an hour, a slot freed after 15 minutes at most). A responder first
    waits until its own clock passes `establishedAt` plus the skew (revision 11). Otherwise the re-root goes at the
    next DM the user sends, in that DM's own unit.
  - The frame is a v4 init with `FLAG_RESET` and ctl 14. The receiver replaces the session and does nothing else: no
    re-seal, no seed flush, no row and no echo, since the init's existing answer confirms it.
  - **It keeps the old root readable** (revisions 15 and 18). New send epochs number past every local epoch still held,
    `max(sendEpoch, highest stored local epoch)`, and our receive state stays, where a reset restarts at 1 and purges.
    The `dmV4` transcript pins the numbering. Over our own pending classical reset it carries `CTL_SESSION_RESET`
    instead of ctl 14, and over our own pending classical init it re-seals the whole unacked day. A reset doesn't wait
    for a pin, except the reinstalled node's (ADR 2026-10.wcex).
  - It stamps `lastResetSentAt` alone, so it never starts our own 6 h floor.
- **The re-seals** (ADR 2026-09.2ved, amended). A kind loss, a crossing over our own pending re-root or reset (won or
  lost), and a re-root over our own pending classical init each re-seal the whole unacked 24 h, with no time filter
  (revision 17).
- **Counters**, in `status`: the contract's `pqRoots`, `pqKeysPinned`, `pqPinRefused` and `pqDowngradeRefused`, and this
  port's `pqKeysVersionRefused`, `pqKeysDoorRefused`, `pqKeysChurnRefused`, `pqKeysChecked`, `pqKeysAsked`,
  `pqKeysServed`, `pqKeysAnswersSkipped`, `pqKeysWantsRefused` and `pqRosterResetsDeclined`. None logs a key, a seed, a
  secret or plaintext.
- **knit-peer's T6 forges** (`PqForge`, behind `--lying`): `classical-init` (a v1 DM with `form: "v1"`),
  `drop-pq-bit` and `forge-pqkeys`, each built apart from the engine, so nothing we hold moves.
- **Accepted consequences and disclosures** (contract §11 and its Disclosure, all public:
  getknit/knit #68, knit-ios #70).
  - Two kinds of iPhone until Phase 2. An iPhone on iOS 18 to 25 keeps classical sessions, never claims its
    post-quantum identity, and weakens every group it is in. Copy names iOS 26 and the phone on the other end.
  - Until a peer's `pqkeys` arrives, DMs to it are classical, and someone who blocks the frame keeps them so. A
    stranger's session stays classical until the user accepts or messages them, and a dormant one until either side
    next sends a DM there.
  - A locked peer that loses the ability is unreachable from the phones that locked it. Only a debug downgrade does it.
  - A session's first frames grow by about 1.6 kB and leave the fast paths until it confirms.
  - A `keyreq` names the contacts we want frames of to the phones asked, keep-set neighbours first.
  - Holders outside our keep set rarely answer, and each fruitless ask doubles the cooldown, so a contact whose prekey
    aged out may wait up to 15 minutes more, until the author, a shared contact or a co-member links.
  - Each cold launch costs every spool scope a LIST and a 9 kB pull of our previous wrapper.
  - **The first-meeting delay** (the supervisor ruled it acceptable). When a peer's `pqkeys` flood arrives before its
    profile pins, three things hold the answer for the same 10-minute seen window: the holder's `crossed` check in
    `onPqRequest` skips it, `LinkManager.send`'s crossing memo drops it, and the asker's own seen set, marked when it
    dropped the flood unpinned, discards it. The asker pins at the first ask after the window, about 17 minutes in. That
    is bounded and inside the want's 30-minute life, never a strand. Android's fix of its own crossing memo is
    Android-local, not law.
  - Not covered: a forger with a quantum computer before Phase 2, since frames stay Ed25519-signed; traffic recorded
    before a session re-roots; group seeds until their next mint; groups pinned to v1; and the link seal (1c). iOS has
    no compact LoRa DM, backup recovery key, calls or spool pair scope, so those limits of Android's don't arise here.
- **Open, with `bluetooth-reviewer`:** a narrow fix for the first-meeting delay. The asker forgets the seen mark of a
  `pqkeys` frame it dropped because its sender was unpinned, and the holder answers an explicit `pq` ask past `crossed`.
- **Kept true by** the `PostQuantum*`, `Pq*`, `MeshEnginePq*` and `SpoolPqKeys*` suites, `RatchetEngineTests+V4`,
  `+V4Eras` and `+Lock`, `RatchetSessionsPqTests` and the v33 schema tests and pins, on Linux and in the Mac pass.
  Still owed: the vectors from Android's handoff and Carol's `ios-emitted-v1.json` entries, the interop run, and trials
  T4 to T7. **On a first meeting, a trial allows about 20 minutes for a pin** before counting it as failed.

**Amended 2026-12-05 (the `pqxdh` contract, revisions 22–34):** Android's session lab found four defects of this change,
and its answers settled the questions iOS's design pass raised. `680f493c` holds F1 and F2, and the rest follows on
`feat/pqxdh`.

- **F1, a reset toward a post-quantum peer keeps the re-root's bookkeeping.** A reset of any cause toward a peer whose
  profile has carried `CAP_PQ`, or whose ML-DSA key is pinned (`RatchetSessions.pqPeer`; an unreadable row counts),
  numbers its send epochs past every local epoch held and keeps our receive state. A peer that has locked us refuses
  the classical reset and keeps sealing on the old root against our old epochs. Toward a classical peer a reset still
  restarts at 1 and purges (knit-next ADR 027). Every shipped build opens an init with `se > 1` (revision 24), and
  `dmV4/reRootOverOwnReset` doesn't move. Android's additive `resetTowardPqPeerKeepsEras` vector pins F1 once it lands.
- **F2, ticks that rode an abandoned classical init are re-sent.** `OpenDelta.abandonedOwnRootTag` (a kind loss, a race
  over our own pending classical reset) and the re-root over our own pending classical init name the init's root. The
  ✓✓ the re-ack ledger filed under it within 24 h (`DmReAckLedger.sealedUnder`, chosen by root, never by time) are held
  again and flushed under the root held now. Toward a quiet responder row of a peer the user hasn't accepted (#377),
  they wait apart in memory (`QuietReAcks`), released by the accept or by a session held that is no longer quiet, never
  by the peer's next DM. Android drops them instead; the case is unreachable today, since `sendEpoch` only rises.
- **F3, no local epoch retires as acked past while a previous root drains** (revision 25). Local epochs carry no root
  tag, so every older era pauses, under the 16-epoch cap and the 30-day lifetime. No column is added.
- **F4, a locked peer's unflagged classical follow-up is read read-only** (revisions 25 and 26), at the race branch,
  the start replay and the replacement, before the staleness check: never adopted, anchored, confirmed or counted, its
  chain kept under its own tag, so a re-serve reads `DUPLICATE`. The gate is the lock alone; revision 13's race remnant
  stays its own, ungated rule. A first verdict read so, or read as a race remnant, while our session is post-quantum and
  confirmed, makes our own v4 `UNREADABLE` reset owed (revision 28, replacing revision 22's `CTL_SESSION_RESET` ask,
  which a wiped peer can't open and a live one answers classically): uncounted, through the refusal's own path past its
  evidence gate (readiness, our 6 h floor, the roster's budget, qerd), once per init ephemeral and once per peer per 6 h,
  in memory, and retried at the pin and the heal when it declines (`RemnantResets`). "Newer" compares the peer's stamps
  as they are when we are the post-quantum root's responder, and with the skew bound when we are its initiator. The peer
  adopts the reset by the kind rule and re-seals its day under the post-quantum root.
  The remnant's stamp is compared raw (as responder, both stamps are the peer's) and stored clamped to
  `max(now, establishedAt) + skew` (revisions 30 and 31). The owed entry keeps its id, signed time and that stamp, never
  the frame; only a signed remnant raises it. Each retry re-runs the gate against the session then held, an entry settles
  24 h after its newest remnant (revision 29), and otherwise by the clock rule alone: revision 32's root tag is withdrawn
  (revision 33), since it settled the debt when the root moved to the peer's own older v4 reset, delivered late, at a
  cost of at most one redundant v4 reset. A re-raise keeps its declines (revision 31), but its first run goes at once
  and the back-off resumes after it (revision 32). Past the roster's budget a remnant's reset is declined and
  backs off from 60 s, doubling to the 6 h floor, never handed to the heuristic.
- **Revision 11's own-init gate holds only while our v4 init is unconfirmed** (revision 30). Once confirmed, a refusal
  falls to the live-evidence check, so a peer that lost its state and its pin of us and sent a lone classical reset
  draws our v4 reset.
- **The restore rule** (revisions 23 and 25). The reinstalled node's reset (ADR 2026-10.wcex) toward a peer carrying
  `CAP_PQ` is held in memory until we are ready toward it, whoever the peer is. The keep set is read when it fires: at
  the pin, an accept or an unblock, toward a kept peer or a co-member of a group we hold, blocked co-members included
  (ADR 010, qerd). Otherwise it stays held, never dropped (a block included) and never sent at once. On each trigger, the
  pin, an accept or verify, and an unblock, the owed v4 reset of a remnant is retried first and the held restore reset
  second, or the restore marker would floor the owed reset for 6 h (revision 34). A reinstall loses
  the keep set with the database, so in practice the hold waits for the user's accept.
- **Kept true by** `RatchetSessionsPqTests+Resets` and `+Lock`, `RatchetEngineTests+Resets` and `+FollowUps`,
  `PostQuantumEraLabTests+FollowUps`, `PostQuantumAbandonedTicksLabTests`, `MeshEngineQuietReAckTests`,
  `RemnantResetGateTests`, `DmReAckLedgerTests+SealedUnder`, `RatchetRetentionTests`, `RatchetStoreTests` and the restore
  cases in `PostQuantumDowngradeEdgeTests`.

**Amended 2026-12-05 (the `pqxdh` contract, revision 35): the flip.** The interop run passed, and post-quantum is on by
default.

- **The run** passed on the phone-dials direction, the maintainer's choice. Post-quantum never rides a HELLO, so which
  side dials doesn't reach it. knit-peer's own dial to the Pixel 3 failed three times in the radio, below Knit: the
  connects never reached the Pixel's stack. That is a lab finding, not a fault of this change.
- **What turned on.** A release build, and a Debug build with no `-pq` given or kept (`LaunchOptions.postQuantumDefault`).
  knit-peer runs with post-quantum on beside the ratchet: `--pq` is still taken, `--no-pq` still plays an iPhone on iOS 18
  to 25, and `--no-ratchet` alone now turns post-quantum off with it. `interop.py`'s `Peer(pq=None)` passes neither, so
  every run's peer has it on.
- **What didn't.** `MeshConfiguration.postQuantum` and `PeerNode`'s argument stay off where a test starts, as the ratchet's,
  the blob query's and link previews' do. The app and knit-peer pass it on.
- **Below iOS 26** `PostQuantumGate` stays shut with the switch on, so `PostQuantumMode` is `off`: no KEM prekey minted,
  no `CAP_PQ` or `pqv`, no `pqkeys` frame, and DMs stay v3. §2's rule holds: once on and published or pinned, a switch
  turned off keeps it on.
- **T5 gains a check:** knit-peer with `--pq` dialing a new Pixel, `pqkeys` crossing both ways and a DM crossing on the
  link knit-peer dialed. If that link again never forms below Knit, T5 reports it with a `btmon` capture on dongle A where
  the lease allows, and its other checks go on.
- **Kept true by** `PeerPostQuantumTests` (a node built from the default options publishes only with the gate open),
  `LaunchPostQuantumTests` and `PostQuantumSessionLabTests` (a side with the switch on and the gate shut keeps v3 both
  ways).

**Amended 2026-12-06 (the `pqxdh` contract, revisions 37 to 42): parity review rounds 1 and 2.** Every item both sides agreed,
and the restore hold's retry. Still uncommitted on `feat/pqxdh` at `eb176ba6`.

- **§3, the KEM prekey rotates on its own 7-day age.** A due rotation (`PrekeyRing.rotateIfDue`) mints a KEM prekey in
  the same write only when the newest is a rotation old or none is kept, never a younger one, so a catch-up can't cut the
  five-key window. A reinstall's forced rotation still mints both, as Android's `rotatePrekey` does.
- **§5.** A one-off refused-init want is held but asked only while its peer is in the keep set (`PqKeyWants.plan`'s
  `keepSet`). A stranger asking for `pqkeys` is charged a bucket of its own (10 KiB burst, 256 B/s) and the strangers'
  shared one (`PqKeyAnswerBudget`). The pool keeps three tiers since revision 39 (below): a direct contact's frame is never
  evicted, a roster-only frame sits in a 2 MiB tier, and the 256 KiB pool evicts strangers, then linked peers, oldest
  first (`PqKeysPool.evictions`); the old 2 MiB backstop over everything is gone. iOS already pushes its `pqkeys`
  to the spool at once, within "by the next heal round".
- **§7, our pending init in order** (`RatchetResetPolicy.plan`'s `readyKpkid`): a superseded prekey re-roots, either half
  (the `pkid`, or the `kpkid` of a v4 init while ready); inside our own pending classical reset's floor, a reset of any
  cause toward a ready peer is declined; then a classical init toward a ready peer is re-rooted. All before after-wipe.
- **§8.** The pin-time rule is a v1 DM's alone: `downgradeEvidence`'s `beforePin` is gone. A counted refusal whose reset
  doesn't go stays owed per sender in `RemnantResets`, beside the remnants' entries (`OwedRemnantReset.remnant`): retried
  uncounted at the pin, at each heal and before a held restore reset, its lock and era gates run again, its id reopened;
  declines back off from 60 s to 6 h, and the entry expires 24 h after its newest refusal. A newer refusal takes the entry
  over, keeping its declines. The race re-seals: a win only while no peer init is anchored, a loss whenever the abandoned
  init was our own re-root or reset. The re-ask after adopting over our own classical reset goes to a kept peer alone.
  The owed refresh already raised the stored stamp to the larger, each clamped at its own read.
- **§9.** A re-root carries `CTL_SESSION_RESET` over any pending classical reset of ours
  (`RatchetResetPolicy.isPendingClassicalReset`: `lastResetSentAt > 0 && >= establishedAt`), whatever the previous-root
  slot holds, so a restore's after-wipe mark on a first contact asks the locked peer's re-seal.
- **§10.** `pqDowngradeRefused` counts each signed refused frame once per sender and id (`PqCountedRefusals`, 64 senders,
  32 ids each, in memory).
- **Revision 38, the restore hold's retry.** A held reinstalled-node reset whose release is declined for a reason that
  will clear keeps the hold (`releaseOwedReset`, `heldResetClears`: our own reset inside its floor, no usable prekey, a
  failed send), retried at the next trigger and at each heal past a back-off from 60 s to 6 h (`retryHeldResets`); the
  heal retries no fresh hold. A decline once a v4 reset of ours went since the restore (`restoreDone`) ends the hold, the
  usual outcome after revision 34. iOS's restore reset keeps its `UNREADABLE` cause, where Android's is `AFTER_WIPE`, so
  "already went" is read off the session, not the reason. Any other decline ends the hold, as before; the contract names
  no others.
- **Revision 39, the security review's tiers.** The keep set's "never evicted" covers direct contacts alone
  (`Acquaintances.knows`: accepted, verified or written to); a frame kept only through an accepted group's roster has its
  own 2 MiB tier, oldest first (`PqKeysPool.Rank.roster`: kept and not direct, a group the user accepted alone; the pool's
  second tier is linked peers alone), and such a sender stays under the churn limit, since one
  hostile contact can roster any number of identities it minted. A full owed table gives the roster-only debt owed
  longest up to a direct contact's (`RemnantResets.owe`).
- **Revision 40.** A race lost over our own re-root or a pending classical reset as §9 defines it
  (`RatchetEngine.isPendingClassicalReset`, which `RatchetResetPolicy` now reads too) re-seals the day, so an after-wipe
  mark on a first contact counts. §7's new rule for Android's dgj2 re-mark and resend has nothing to apply here: iOS has
  no such path. Its only reinstall reset (ADR 2026-10.wcex) goes through `sendSessionReset(cause: .unreadable)` and
  `RatchetResetPolicy.plan` like any reset, and `Cause` has no re-mark or resend case.
- **Parity round 2 and crypto's follow-ups** (uncommitted on `e3b158f6`). A held restore reset ends before anything is
  sealed once a reset of ours went since the restore (`restoreDone`), unless our pending init names a prekey the peer no
  longer pins: §7's first rule comes first, and the release re-roots it. A kept hold that finds its peer not ready or not
  kept is no decline: its retry goes, so the hold waits for a trigger again. `heldResetClears` holds the law's three
  declines (our reset in its floor, no usable prekey, a failed send or store) and qerd's minute after the peer adopted an
  init or a reset of ours. A remnant's re-raise keeps the larger stored stamp, and its signed time is stored clamped to
  our clock plus the skew bound (the larger stamp kept only over a remnant's entry). The roster tier is exactly the
  keep set beyond the direct contacts, an accepted group's members; a member of a group never accepted stays in the pool,
  linked or a stranger, so minted identities in groups we never accepted can't evict an accepted co-member's frame. A
  debt a full table evicts ends its one-off want, and the heal's sweep spares only debts still inside their day.
- **Revision 42.** A full owed table evicts the oldest debt of the lowest tier present, the new one included (roster-only
  below direct; a new roster-only debt over a table of direct debts is dropped). A one-off refused-init want lives while
  its peer is owed a downgrade reset, past the 30 min expiry (`PqKeyWants.sweep(now:owed:)`), and ends when the debt
  settles or expires (`settleOwedReset`), at the pin or at readiness. Already true here: the verify's per-sender limit
  and the strangers' bucket (32, one per 10 s) skipped by direct contacts alone (`PqKeysChurn`), the re-root's floor
  before the superseded-prekey rule (`RatchetSessions.resetPlan`), the locked bits (`ratchetSuite`, with `inlineAck`),
  the group-only budget's fallback to the heuristic, the forced owed retry at an accept, verify or unblock, qerd's minute
  keeping a hold, and a sealed re-ask ending it.
- **Kept true by** `RatchetResetPolicyPqTests`, `RatchetSessionsPqTests`, `RatchetEngineTests+Lock`, `PrekeyRingPostQuantumTests`,
  `PqRevision37Tests`, `PqKeyAnswerTests`, `PeerPostQuantumStoreTests`, `MeshEnginePqKeyRecoveryTests`,
  `PostQuantumDowngradeEdgeTests` (`+OwedRefusal`, `+HeldRetry`), `PostQuantumEraLabTests+ReAsk` and `+OwedReset`, and
  `PostQuantumBatchLabTests+RosterTier`.

**Amended 2026-12-06 (the `pqxdh` contract, revision 43, the maintainer's choice): debug builds first.** 1a and 1e ship
in Debug builds first, and a later order turns Release builds on. Revision 35's flip is narrowed, so `feat/pqxdh` can
merge before releases turn post-quantum on.

- **The default is set when the app is built.** `LaunchOptions.postQuantumDefault` is on under `DEBUG` and off otherwise,
  so a Release build (TestFlight and the App Store) has post-quantum off by default. The code ships in it, and nothing is
  stripped. A Release build has no run-time switch: `-pq` and `debug.launch.postQuantum` stay compiled out.
- **knit-peer stays on by default:** it is a lab tool, not a release. `MeshConfiguration.postQuantum` stays off where a
  test starts.
- **A Release build whose identity already published or pinned stays on**, by §2's rule. On iOS a Debug install and a
  TestFlight install share the Keychain identity, so a phone that ran a Debug build keeps post-quantum in TestFlight.
- **The release gate pins it.** `check_release_app` reads the compiled default by the line logged beside it
  (`LaunchOptions.postQuantumDefaultLine`), set in each arm of the same `#if DEBUG`: a Release binary must hold the
  release arm's line and not the debug arm's. A `-c release` test run would need the whole package built for release
  with testing enabled, too heavy for a shared machine on every pipeline, where the Mac's Release build already runs.
- **The trials ran on debug builds, so they stand.** The copy calls post-quantum built and coming in a future release
  until the order that turns releases on rewrites it as current.
- **Kept true by** `LaunchPostQuantumTests` (each build's default), `PostQuantumDefaultGateTests` (the arms, the logged
  line and the gate's greps), `PostQuantumModeTests.aBuildDefaultingOffKeepsPostQuantumOverAnIdentityADebugBuildPublished`
  and `MeshEnginePqKeysTests.thePinsComeFromTheStoreAndAFailedReadKeepsTheRatchetOn`.

**Sources:**

- knit-next ADR 2026-11.d97g,
  `~/source/knit-next/.agents/memory/decisions/2026-11-d97g-post-quantum-key-agreement-ships-additively-and-the-wire-break-makes-it-mandator.md`
- swift-crypto 5.0.0 (`a9d1d5ab`): `Sources/Crypto/KEM/MLKEM.swift`, `Sources/Crypto/KEM/XWing.swift`,
  `Sources/Crypto/Signatures/MLDSA.swift` and `Package.swift`, in `.build/checkouts/swift-crypto`
- Apple Platform Security, CryptoKit's post-quantum support from iOS 26:
  <https://support.apple.com/en-sg/guide/security/secc7c82e533/web>
- Apple, quantum-secure workflows in CryptoKit (ML-KEM-1024 and ML-DSA-87 in memory and in the Secure Enclave; one-time
  keys cannot be stored):
  <https://developer.apple.com/documentation/cryptokit/enhancing-your-app-s-privacy-and-security-with-quantum-secure-workflows>
- Apple, "Prepare your network for quantum-secure encryption in TLS" (X25519MLKEM768 on by default for `URLSession`
  from iOS 26): <https://support.apple.com/en-gb/122756>
