---
id: "2026-12.w2fp"
slug: post-quantum-key-agreement-ships
title: "post-quantum key agreement ships on iPhones running iOS 26 or later, through CryptoKit alone"
date: 2026-12-04
topics: [crypto, security, identity, interop, wire, platform]
---

# ADR 2026-12.w2fp — post-quantum key agreement ships on iPhones running iOS 26 or later, through CryptoKit alone

Status: Proposed (2026-12-04). The iOS half of knit-next ADR 2026-11.d97g ("post-quantum key agreement ships
additively and the wire break makes it mandatory", proposed 2026-11-30, amended 2026-12-04). It follows d97g phase by
phase and stands or falls with it. It records research and a design only: no code, wire byte, vector or dependency
changed with it, and ADR 2026-09.txqp's iOS 18 floor stays. Every wire change in it is a paired change
(`.agents/rules/paired-change.md`), and the work is the crypto plane's: `crypto-owner` writes it, `crypto-reviewer` and
`security-reviewer` review it (`.agents/rules/owners.md`).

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

**Amended 2026-12-04, phase 2a (draft, the `pqxdh` contract at revision 5):** what the publish, the receive, the pins
and the lock settled on this port.

- **Schema `v33-post-quantum`** adds the peers' post-quantum columns, `pqkeys_frames`, `own_pqkeys_frame` (with three
  nullable columns for the spool's one persisted wrapper, revision 5, so 2b needs no v34), `own_profile.pqv` and the
  sessions' five columns, and fills `lastUnreadableResetAt` from `lastResetSentAt` on every row. Android's v42 matches
  the backfill (contract §9, revision 3). No upsert names a post-quantum column, and the peers' upsert keeps a pinned
  row's ratchet bits, its prekey when the row written has none, and that prekey's watermark at the larger, `NULL`-safe.
- **The lock binds the keep set alone** (revision 10, the maintainer's decision): a peer is locked once its ML-DSA key is
  pinned and it is accepted, never blocked. The profile path reads both in one unit (`readProfileRow`): a locked row
  keeps its bits and prekey; a pinned stranger's profile clears them as any unlocked peer's does, written through
  `PeerStore.upsertUnlocked`, the one writer past the store's guard. The write reads the pin and the keep set again in
  its own unit, so an acceptance landing between the read and the write can never let a contact's bits be cleared. The guard stays on every pinned row, since the store
  cannot read the keep set, so a fresh-row writer that read nothing, a contact card's, still fails closed. `CAP_PQ`
  stays sticky for every pin, and the switch stays kept on once any key is pinned.
- **The mode is decided in the engine's `init`,** the pins read from the store in a unit, before the configuration is
  kept. Every mode but off runs the ratchet whatever its switch says: on, kept, and undecided, since a phone whose
  store cannot say may be one peers locked. What was published or pinned is read before the ratchet's switch. knit-peer
  refuses `--pq --no-ratchet`, and `--no-ratchet` once its identity has published; it pins nothing past a run.
- **The publish** reserves `max(now, published + 1, kept + 1)` in the identity's item (`PrekeyRing.reservePqVersion`),
  then signs, keeps the frame in the database with a pending flag (`own_pqkeys_frame.floodPending`), and floods it at
  once if a neighbour is linked, else once at the first link-up, the stored bytes under the same id; the flag clears as
  it goes out, so a restart in between floods at the next session's first link-up (revision 9). A failure airs nothing,
  and the next heal signs the next version under a new id, so no id is signed twice. There is no 12 h republish. One profile edit carries `prekeyId` and `pqv`; a publish that could
  not settle leaves `pqv` as it was. `CAP_PQ` rides exactly while the profile carries `pqv` beside the ratchet's bits,
  so an undecided mode drops it from our next profile, and peers keep it, sticky. The heal mints a KEM prekey that
  missed its rotation (`mintKemPrekeyIfDue`), and a ring opened by `gated(by:)` reads the store, so no mint is needless.
- **Step 4's re-pin** (revision 10): a frame at the watermark is taken when no KEM prekey is held for the sender, in the
  engine's read and in both stores' pin guards; with one held it is still ignored. Dormant on iOS: nothing here leaves a
  pinned row with no KEM prekey. It serves a row Android's state or a later change leaves so.
- **Step 4's age bound** (revision 8): a `version` older than `PQ_PREKEY_MAX_AGE`, 28 days, before now is refused in
  every mode, beside the 5-minute skew, counted as `pqKeysVersionRefused`: never pinned or kept, so a peer whose clock
  runs that slow stays classical rather than locked and never ready, and no want for its next version loops.
- **The keep set** is `isAccepted(peer, Acquaintances, blocked:)` and never blocked (revision 4). The pool outside it
  holds 256 KiB, flood-only strangers evicted first, then peers linked now or on a roster we hold, oldest first; all
  kept frames together hold 2 MiB, and the keep set's go only once no other frame is left. Nothing is ranked until the
  frames outgrow the pool's cap.
- **The churn limit:** one version per sender per 10 minutes passes the cheap checks unless the sender is in the keep
  set, read only when the limit would refuse; and a bucket all such senders share, 32 admissions refilled one per 10 s,
  so a swarm buys at most 360 ML-DSA verifies an hour. A store unit that fails hands the admission back. Counted as
  `pqKeysChurnRefused` and `pqKeysChecked`, beside `pqKeysDoorRefused`, in `status`. An off build keeps, in memory, the
  highest version it kept of each sender, so a replay after the pool's eviction is neither kept nor checked.
- **Off and undecided builds** keep a `pqkeys` frame to serve after the lengths, the version, `kem.sig` and the
  modulus check, and never pin, count or ask.
- **The doorbell:** `pqkeys` joins the upkeep that never rings (ADR 2026-09.khjj, amended).
- **Not taken:** `Router.reopen` on a transient drop. It arms a guard whose copies go to the chat door alone
  (`MeshEngine+ReopenGuard.swift`), so a `pqkeys` copy under it would be dropped as unverified and never relayed until
  the guard lapsed. A want's answer swallowed by the seen set is asked for again once the 10-minute window passes,
  inside the want's 30-minute life.

**Amended 2026-12-04, phase 2b (draft, the `pqxdh` contract at revision 9):** fetching `pqkeys` on demand and keeping
ours live on the spool, this port's numbers where the contract leaves them to each port.

- **The wants** (`PqKeyWants`, held in `KeyExchange` apart from the profile wants): raised from the pin columns alone
  after a profile or a `pqkeys` frame pins, at heal over the keep set's candidates, and at link-up. 64 wants, 16 of them
  for peers outside the keep set (revision 8's refused classical init, `wantPqKeys(of:reason: .refusedClassicalInit)`,
  which phase 3 calls, never for a blocked peer). A full table refuses and evicts nothing; the heal raises a refused want
  again. A want holds its reasons as a set and goes when none still holds: every ask's pass, a block and a group left
  prune it, so a block drops it and an un-accept drops only the keep set's reason. Otherwise it ends at a pin or at its
  30-minute life, which only a raise renews, never at an ask or an answer.
- **The asks:** the first 30 s after the want was raised, so the flood beside the `pqv` has its time, then after a
  cooldown doubling from 30 s to 15 minutes at each ask, as Android's `PqAskPlanner` does, reset only by a raise naming a
  higher version; driven by link-up, the 60 s re-offer and the heal. An unanswerable want costs one `keyreq` per 15
  minutes, and an answer the seen set swallowed is asked again 10 to 30 minutes later (17 in the lab, not 11). The author
  while linked; after two asks, or at once when the author is unlinked, one `CAP_PQ` neighbour more per ask
  (`pqCapable`), never a blocked one, those in our keep set first and a stranger only once they are used up, each in an
  order spread by FNV-1a over (us, the author, the neighbour). Android widens two at a time with a 60 s grace.
- **The answers:** any build answers a `keyreq`'s first 32 `pq` wants from what it holds, the author for its own id, at
  the version asked or above, byte for byte and `relay = false`, within `MAX_PQKEYS_SIGNED_BYTES`, never over a link the
  frame already crossed, and never forwarded or remembered. Each keep-set asker has a 40 KiB bucket refilling 1 KiB/s,
  on debt as the profiles' (about five frames a burst, then one every 9 s), and every other asker draws on one such
  bucket they share. The profiles' budget keeps its numbers. Counted in `status` as `pqKeysAsked`, `pqKeysServed`,
  `pqKeysAnswersSkipped` and `pqKeysWantsRefused`.
- **The spool:** one wrapper of our frame, in `own_pqkeys_frame`'s three columns, shared by every scope and relay, chosen
  in the round's custody unit and re-wrapped there once its `sentAt` is 24 h old (half the DM scope's 48 h), stored
  before any push. It rides only a live scope whose peer carries `CAP_PQ`, and is pushed again whenever the listing lacks
  it, at most once an hour as any frame is (9 kB a scope an hour). A pulled `pqkeys` frame goes to `handlePqKeys` alone,
  never carried, marked seen or bridged, and is left `.notTaken` only when a store unit failed under it. Accepted cost:
  each cold launch, every scope pays a LIST and a 9 kB pull of our previous wrapper.
- **What stays disclosed** (accepted consequences, for `SECURITY.md` in phase 4): a `keyreq` names the contacts we want
  frames of to the holders asked, keep-set neighbours first, within the backoff; and a holder's answers to a stranger's
  probe hint at which ids it holds. Answering strangers for our own id alone would change contract §5's serving rule and
  needs a paired decision.
- **Kept true by** `PqKeyWantsTests`, `PqKeyAnswerTests`, `MeshEnginePqKeyRecoveryTests` (a missed rotation answered by
  the author, an absent author's clique, a flood relayed before the pin fetched once the seen window lapses),
  `MeshEnginePqWantWithdrawalTests`, `SpoolPqKeysTests`
  and `SpoolPqKeysLabTests`.

**Amended 2026-12-04, phase 2c (draft, the `pqxdh` contract at revision 10):**

- **Strangers are answered for our own id alone.** A holder serves an asker outside its keep set its own `pqkeys` frame
  and nothing else (the maintainer's decision), which closes the probe that hinted at whose frames it keeps. The phase
  2b note that answering strangers so would need a paired decision is settled by this revision.
- **An asker on an unproven link is a stranger** (revision 12, knit-ios #25): with no PROOF its HELLO id is a claim, so
  the keep set is judged only for a link `hasProvenLink` reports proven.
- **Accepted trade-off** (the blobs review): under revisions 10 and 12 the holders outside our keep set rarely answer,
  since we are usually strangers to them too, and each fruitless ask still doubles the want's cooldown. A contact whose
  prekey aged out may therefore wait up to the 15-minute ceiling longer when only strangers are linked, until the author,
  a shared contact or a co-member links.
- **A wrapper dated more than 5 minutes ahead is wrapped again,** as after the clock stepped back.
- **The wrapper counts in each eligible scope's digest** as a frame held there, which it already did here, and its push is
  now accounted as it lands (SPOOL_PROTOCOL §9.6), which it was not: before, a re-wrap left the old wrapper listed and
  unaccounted, so it was pulled back once. The accounted set lives in memory, so a cold launch still pulls it once.

**Amended 2026-12-05, phase 3a (draft, the `pqxdh` contract at revision 12):**

- **The seal picks the form from the row.** `RatchetEngine.seal` takes the plaintext in every layout offered and picks
  `DmScheme` inside the seal's unit: v4 while our own post-quantum init is unconfirmed, then v3 or v2 as before. Marks and
  resets follow the row, and `FLAG_RESET` is set before the AEAD, which v3 and v4 bind.
- **Ready is read inside the seal's unit,** through a reader the session layer is built with: post-quantum on (an
  undecided mode is not), the peer's KEM prekey pinned from a `pqkeys` frame no older than 28 days. A plain pending
  classical init toward a ready peer is re-rooted, never marked.
- **The refusal's rank** (contract revision 13). A classical init that would replace a post-quantum root is refused as
  `downgradeRefused`, uncounted in this phase: above `DUPLICATE` when flagged `FLAG_RESET`, as `RESET_FLOORED` is, since a
  reset is never read; below it otherwise.
- **A race lost by kind never reclaims,** since the winner never adopts our classical init and moving back would be a
  downgrade. The remnant guard goes by kind first, then by ids (revision 13).
- **The `pe = 0` base is the X25519 prekey alone only for the anchored init** (revision 13), so its frames still open
  after its KEM prekey rotates out; any other v4 init needs both halves, or reads `EPOCH_GONE`.
- **The header is checked before any key work** in the session layer too, ahead of the stale-init check, which may
  decapsulate.
- **Phase 3b** brings the lock's refusal and counting, its threshold-one reset, the re-root, the re-seals after a kind
  loss or a crossing re-root, no v1 to a locked peer, and knit-peer's T6 switches.

**Amended 2026-12-05, phase 3b (draft, the `pqxdh` contract at revision 18):**

- **Ready is a target, read in the seal's unit:** ready, waiting or classical. A lock or a row that cannot be read waits,
  never classical. Waiting, no session starts and no v1 goes; the DM waits for the pin, which flushes it.
- **`pqDowngradeRefused` counts every signed refusal from a locked peer,** before any reset gate: re-served, spool and
  pre-pin v1 copies included (revision 16). The reset goes only for a first verdict that may be evidence, past the era
  gate, our own pq init, the race branch's and the v1 DM's pin rule (`sentAt >= pinnedAt − skew`) and the 6 h floor,
  which now reads `lastUnreadableResetAt`. Not ready, it raises one want instead. A lock that cannot be read refuses
  uncounted and leaves the frame for the replay.
- **Contacts uncapped, rosters capped** (revision 16): a direct contact is reset at once; peers in the keep set only
  through a group roster share 4 resets an hour, past which they fall back to the 3-frame heuristic, counted
  (`pqRosterResetsDeclined`).
- **A re-root keeps the old root readable** (revisions 15 and 18): its send epochs number past every local epoch still
  held, and it keeps our receive state; over our own pending classical reset it carries `CTL_SESSION_RESET`, and over our
  own pending classical init it re-seals the whole unacked day (ADR 2026-09.2ved, amended).
- **The re-root** goes at once only from the smaller id, toward the keep set, on a session with a DM in the last 7 days,
  paced 4 in flight and 30 an hour in memory; else at the next DM the user sends, in that DM's own unit.
- **Ticks and key requests start a session as any seal does,** v4 toward a ready peer, accepted or not (§7 as written; the
  `quiet-ticks` contract). Brief 18's narrower reading is dropped.
- **knit-peer's T6 forges are built apart from the engine** (`PqForge`): a classical init or v1 DM sealed from the stores,
  never through a forging peer store, so nothing we hold moves, and injected on the links as `pad-profile`'s forge is.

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
