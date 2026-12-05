public import KnitWire

/// The DM ratchet's state machine (`RatchetEngine` in knit-next's `mesh/crypto/ratchet/RatchetEngine.kt`, at
/// `ac491f4c`; companion change A9 adds only the IV source, `newIv`). Pure, as the Kotlin is: a session comes in as a
/// value and every change goes out as a ``SealResult`` or an ``OpenOutcome`` the caller persists in one store unit
/// with the message row (ADR 2026-10.5sk9). No store, no clock and no randomness of its own: a key pair and a v2 IV
/// come from injected sources that default to the system's generator, never the mesh's injected one (`crypto.md`).
/// Nothing calls it yet: the session layer is P4c's, the mesh's wiring P5's, and the ratchet stays dark behind
/// `MeshConfiguration.ratchet`.
///
/// The invariants custody forces on it (`:5-33`):
/// - **Epochs derive independently** from a session root that never changes, so a peer's epochs open in any order
///   and an epoch lost whole loses only itself.
/// - **Our send numbering is monotone** across the roots a peer hands us (a race, a replacement), but not across our
///   own reset, which restarts at 1 (knit-next ADR 027). So a peer and an epoch number can name two eras at once.
/// - **Receive state carries the tag of the root that derived it** (``RecvEpoch/rootTag``, ``SkippedKey/rootTag``;
///   knit-next ADR 2026-10.gcrd), and each root candidate reads only its own: an old era's chain, drained under a
///   kept `prevRoot`, never decides a new-era frame of the same number (#135).
/// - **A receive chain never needs its root again**, which is what lets a superseded root drain for a while and
///   vanish.
/// - **Only a fresh derivation under the active root moves the session's era**: adopting the peer's epoch as our DH
///   base, raising `highestPeAcked` and confirming are claims about the era we hold now, and a frame read under any
///   other root, on a live chain or from a skipped key says nothing about it (knit-next ADR 2026-09.pz9g). One
///   exception (knit-next ADR 2026-10.4mjm, `RatchetEngine.kt:34-36` at `f018bc8ce`): a race loser whose `prevRoot` is its
///   own abandoned init (``SessionState/prevRootOwnInitAt``) moves back onto that root when the peer seals under it as
///   responder after the init we lost to, on any rung. Only a peer that adopted our init can, so that frame is the era we
///   hold next.
public struct RatchetEngine: Sendable {
    /// Messages per send epoch, the mesh's per-sender custody quota (`MAX_EPOCH_MESSAGES`, `:863`); `n` stays below it.
    public static let maxEpochMessages = 200
    /// The highest epoch number either side may name (`MAX_EPOCH_NUMBER`, `:871`): about 16 million turnarounds, so a
    /// header near `Int32.max` is refused before it can pin our DH base.
    public static let maxEpochNumber = 1 << 24
    /// How far past our anchor a peer's epoch may be and still become our DH base (`MAX_EPOCH_JUMP`, `:879`): custody
    /// holds 200 frames a sender for a day, so nothing we can still receive is more than a few hundred ahead.
    public static let maxEpochJump = 1024
    /// A send epoch's age cap, the custody TTL (`MAX_EPOCH_AGE_MS`, `:882`).
    public static let maxEpochAgeMilliseconds: Int64 = 86_400_000
    /// How long a superseded root keeps opening frames still on their way, twice the custody TTL (`PREV_ROOT_TTL_MS`,
    /// `:885`).
    public static let previousRootMilliseconds: Int64 = 172_800_000

    private let keyPair: @Sendable () -> RatchetCrypto.KeyPair
    let iv: @Sendable () -> [UInt8]
    private let encapsulate: PostQuantumCrypto.Encapsulate
    let decapsulate: PostQuantumCrypto.Decapsulate

    /// An engine whose X3DH ephemerals and epoch keys come from `keyPair`, whose v2 nonces come from `iv`
    /// (`RatchetEngine(newKeyPair, newIv)`, `:37-39` and A9's `:40-41`), and whose v4 inits encapsulate through `encapsulate`
    /// (the `pqxdh` contract, "Vectors": neither backend can seed an encapsulation, so a replay passes the recorded one), and
    /// whose v4 responds decapsulate through `decapsulate`. Leave all four at the system's: only a test or a vector replay
    /// passes others.
    @preconcurrency
    public init(
        keyPair: @escaping @Sendable () -> RatchetCrypto.KeyPair = { RatchetCrypto.generateKeyPair() },
        iv: @escaping @Sendable () -> [UInt8] = { RatchetCrypto.randomNonce() },
        encapsulate: @escaping PostQuantumCrypto.Encapsulate = { key throws(PostQuantumError) in
            try PostQuantumCrypto.encapsulate(to: key)
        },
        decapsulate: @escaping PostQuantumCrypto.Decapsulate = { kct, seed throws(PostQuantumError) in
            try PostQuantumCrypto.decapsulate(kct, seed: seed)
        }
    ) {
        self.keyPair = keyPair
        self.iv = iv
        self.encapsulate = encapsulate
        self.decapsulate = decapsulate
    }

    /// Starts a session toward `peerId` by X3DH against its identity and its verified signed prekey, with our first
    /// send epoch based on that prekey (`initiate`, `:216-237`). The ephemeral's private half is spent on the root and
    /// never kept; its public half rides every frame as the init until the session confirms. `establishedAt` is our
    /// clock, `now`, which is what lets the session layer compare it with our own stamps alone.
    ///
    /// `peerPrekey` is also the session's DH base (``SessionState/peerBasePub``, at `peerBaseEpoch` 0) until the peer
    /// contributes an epoch of its own, which an open under the active root adopts over it (knit-next
    /// `RatchetEngine.kt:226-231`, `:250` at `4f3cd995`, #174). So every `pe = 0` epoch of the session is based on the
    /// prekey its init names, the one the receiver resolves by `init.pkid`: one based on a prekey the peer had rotated to
    /// since was unreadable there until a reset.
    ///
    /// `afterEpoch` numbers the new session's send epochs after an old era's (the `pqxdh` contract, §9, revision 15): a
    /// re-root keeps the old root readable while it drains, so its local epoch keys must not be overwritten by the new era's
    /// of the same number. So does a reset toward a post-quantum peer (revision 22, F1), which may have locked us and keep
    /// sealing on the root the reset replaced. A reset toward a classical peer restarts at 1 (knit-next ADR 027), the
    /// default.
    ///
    /// With `peerKem`, the peer's KEM prekey while we are ready toward it, the init is post-quantum (the `pqxdh` contract,
    /// §6 and §7): the root also takes the secret an encapsulation to that key gives, and the row keeps `kpkid` and the
    /// ciphertext `kct`, never the secret, so every seal rebuilds the init from the row until the peer answers, as v4.
    ///
    /// Throws where Tink throws: a peer key X25519 refuses (a low-order or malformed identity key or prekey), and a KEM
    /// prekey the modulus check or the encapsulation refuses (``RatchetCryptoError/postQuantum(_:)``), the check first, so
    /// the encapsulation seam is never called for a key it fails, and nothing is drawn after the ephemeral.
    public func initiate(
        peerId: NodeId,
        identity: IdentityKeys,
        peerIdentity: PublicKeyBundle,
        peerPrekey: PeerPrekey,
        peerKem: PeerKemKey? = nil,
        afterEpoch: Int = 0,
        now: Int64
    ) throws(RatchetCryptoError) -> Initiation {
        let ephemeral = keyPair()
        let root: [UInt8]
        var pq = PqSession()
        if let peerKem {
            // The modulus check runs here, ahead of the seam, as Android runs it ahead of its encapsulation (the `pqxdh`
            // contract, §4 step 6, revision 2; `negative.malformedEncapsulationKey`): so a replay's recorded seam is never
            // handed a key the system's encapsulation would refuse.
            guard PostQuantumCrypto.acceptsEncapsulationKey(peerKem.publicKey) else {
                throw .postQuantum(.invalidKey)
            }
            let sent: PostQuantumCrypto.Encapsulation
            do {
                sent = try encapsulate(peerKem.publicKey)
            } catch {
                throw .postQuantum(error)
            }
            root = try RatchetCrypto.pqxdhInitiate(
                ikPriv: identity.agreementScalar,
                ekPriv: ephemeral.privateKey,
                peerIkPub: peerIdentity.agreementKey,
                peerSpkPub: peerPrekey.publicKey,
                kemSecret: sent.secret
            )
            pq = PqSession(postQuantum: true, kpkid: peerKem.id, kct: sent.kct)
        } else {
            root = try RatchetCrypto.x3dhInitiate(
                ikPriv: identity.agreementScalar,
                ekPriv: ephemeral.privateKey,
                peerIkPub: peerIdentity.agreementKey,
                peerSpkPub: peerPrekey.publicKey
            )
        }
        let session = SessionState(
            peerId: peerId,
            confirmed: false,
            weAreInitiator: true,
            root: root,
            establishedAt: now,
            initEphPub: ephemeral.publicKey,
            initPkid: peerPrekey.id,
            peerBasePub: peerPrekey.publicKey,
            sendEpoch: afterEpoch,
            pq: pq
        )
        let started = try startSendEpoch(session, basePub: peerPrekey.publicKey, baseEpoch: 0, now: now)
        return Initiation(session: started.session, epoch: started.epoch)
    }

    /// Seals `plaintext` in the session's send epoch, moving first to a fresh epoch when one is due (`seal`,
    /// `:248-298`; knit-next `:258-319` at `4f3cd995`). The fresh epoch's DH base is ``SessionState/peerBasePub``: the
    /// peer's newest epoch once it has contributed one, else the prekey our init named, which `initiate` records.
    /// `peerPrekey` is only the fallback for a session that holds neither, one an older build initiated before the init's
    /// prekey was recorded (#174), and the session layer passes it through ``prekeyBase(_:peerPrekey:)``, which refuses a
    /// prekey the init does not name.
    ///
    /// The scheme is the session row's, decided here and never by the caller (the `pqxdh` contract, §6, revision 1;
    /// ``sealScheme(_:compactOffered:)``): v4 while our own post-quantum init is unconfirmed, then v3 when `plaintext`
    /// offers the compact layout (knit-next ADR 059), else v2. v3 and v4 bind the header into the AAD and derive the nonce
    /// from the message key and that AAD, so nothing random rides the wire; v4 binds the 140-byte header with the init's
    /// KEM half under its own labels, and seals the named layout. The chain and the header are v2's throughout.
    ///
    /// `resetFlag` asks for `FLAG_RESET`, set on the header only while an init rides, the one place a receiver reads it
    /// (`RatchetSessions.kt:436`), and set before the AEAD, which v3 and v4 bind it under.
    ///
    /// Answers `nil` when a new epoch is due and there is no base: a chat then goes as v1, a ctl as its cleartext frame,
    /// and a seed waits. It also answers `nil`
    /// for a session missing its send chain or, unconfirmed, its init: unreachable by construction, where Kotlin's
    /// `checkNotNull` throws. Throws where Tink throws, on a base X25519 refuses, and on an IV that is not 12 bytes,
    /// which Java's GCM would seal under and no receiver would open (`InboundPipeline.kt:1746-1747`); only a test passes
    /// such a source. Nothing is committed when it throws.
    public func seal(
        _ state: SessionState,
        plaintext: SealPlaintext,
        aad: [UInt8],
        peerPrekey: PeerPrekey?,
        now: Int64,
        forceNewEpoch: Bool = false,
        resetFlag: Bool = false
    ) throws(RatchetCryptoError) -> SealResult? {
        var session = state
        var newLocalEpoch: LocalEpoch?
        if forceNewEpoch || Self.needsNewEpoch(session, now: now) {
            guard let basePub = session.peerBasePub ?? peerPrekey?.publicKey else {
                return nil
            }
            let started = try startSendEpoch(session, basePub: basePub, baseEpoch: session.peerBaseEpoch, now: now)
            session = started.session
            newLocalEpoch = started.epoch
        }
        guard let chainKey = session.sendChainKey, let ek = session.sendEpochPub else {
            return nil
        }
        // The pending init rides every frame until the session confirms (`:270-279`), its KEM half with it while the init
        // is post-quantum.
        let initial: RatchetInit?
        if session.confirmed {
            initial = nil
        } else if let eph = session.initEphPub {
            initial = RatchetInit(eph: eph, pkid: session.initPkid, at: session.establishedAt, pq: Self.pendingPqInit(session))
        } else {
            return nil
        }
        let scheme = Self.sealScheme(session, compactOffered: plaintext.compact != nil)
        let flags = resetFlag && initial != nil ? RatchetHeader.resetFlag : 0
        let header = RatchetHeader(
            se: session.sendEpoch, ek: ek, pe: session.sendEpochBaseEpoch, n: session.sendCount, initial: initial, flags: flags)
        guard let (nonce, ct) = try aead(plaintext.bytes(for: scheme), scheme: scheme, header: header, chainKey: chainKey, aad: aad) else {
            return nil
        }
        session.sendChainKey = RatchetCrypto.nextChainKey(chainKey)
        session.sendCount += 1
        return SealResult(header: header, scheme: scheme, nonce: nonce, ct: ct, session: session, newLocalEpoch: newLocalEpoch)
    }

    /// Opens one inbound DM frame (`open`, `:324-335`). The ladder runs over the root candidates the session and the
    /// init resolve to (the active root first, a draining `prevRoot` second and, for an unanchored race winner, a late
    /// loser's root last), each reading only the receive state its own root derived: a stored skipped key, then the
    /// live chain of a known epoch, then, for a candidate holding neither, a fresh derivation. Every change rides the
    /// answer's ``OpenDelta``, and nothing changes on a failure.
    ///
    /// `scheme` is the envelope's version (``DmScheme``), and `nonce` the carried v2 IV, or `nil` for v3 and v4, whose nonce
    /// derives from each candidate key. A header that does not fit its scheme is `BAD_HEADER` before any key work
    /// (``headerSane(_:scheme:)``; the `pqxdh` contract, §6): a v4 one without its init or the init's KEM half, a KEM half
    /// out of shape, or a v2 or v3 init carrying one. So is a carried nonce that is not 12 bytes on v2, or any on v3 and v4,
    /// where Kotlin's pipeline refuses it before its engine (`InboundPipeline.kt:1025-1028`, `:1746-1747`): AES-GCM would
    /// only refuse it as `AEAD_FAIL`, which counts toward a reset. The pipeline's other shape rules (a v3 or v4 envelope
    /// carries an empty nonce and no keys, a DM form is never addressed to a group) are the caller's, before it calls this.
    ///
    /// A flagged init the replacement floor alone refused, for a root the session does not hold, is `RESET_FLOORED` when
    /// nothing opens, above every other verdict (knit-next ADR 2026-11.sfms): its derivation runs here, after the ladder.
    ///
    /// Throws only where Tink throws out of Kotlin's engine: an X3DH respond over a key X25519 refuses, the init's
    /// ephemeral or the peer's identity key (`respond`, `:707-716`), the floored init's derivation included, and a
    /// decapsulation that gives nothing (``RatchetCryptoError/postQuantum(_:)``): a KEM seed of ours the library refuses. The caller
    /// refuses that frame with nothing committed and counts nothing toward a reset, as `InboundPipeline`'s `runCatching`
    /// records `DECRYPT_FAILED`; it is never `AEAD_FAIL`. A bad `ek` is the typed `BAD_HEADER` instead (`:456-460`).
    public func open( // swiftlint:disable:this function_parameter_count - Kotlin's signature (`:324-331`), as P4c calls it
        _ context: OpenContext,
        header: RatchetHeader,
        scheme: DmScheme,
        nonce: [UInt8]?,
        ct: [UInt8],
        aad: [UInt8],
        now: Int64
    ) throws(RatchetCryptoError) -> OpenOutcome {
        guard Self.headerSane(header, scheme: scheme), Self.nonceSane(nonce, scheme: scheme) else {
            return .failed(.badHeader)
        }
        // With no session there is nothing an anchor, a held root or a staleness check could read it under: a classical init
        // from a locked peer would only establish, which the lock refuses (the `pqxdh` contract, §8).
        if context.session == nil, context.peerLocked, let initial = header.initial, initial.pq == nil {
            return .failed(.downgradeRefused)
        }
        guard let resolved = try resolveSession(context, header: header, now: now) else {
            return .failed(Self.sessionFailure(context, header: header))
        }
        var ladder = Ladder(
            context: context, resolved: resolved, header: header, scheme: scheme, nonce: nonce, ct: ct, aad: aad, now: now)
        var outcome = ladder.climb()
        // A frame read under its own init's root, F4's follow-up read or the race remnant's, says so, for the reset its caller
        // may owe (F4, revision 28).
        if case .opened(let opened) = outcome, [resolved.followUpTag, resolved.remnantTag].contains(opened.delta.openedRootTag) {
            var delta = opened.delta
            delta.readClassicalRemnant = true
            outcome = .opened(OpenOutcome.Opened(plaintext: opened.plaintext, delta: delta))
        }
        guard case .failed = outcome, let floored = resolved.flooredReset else {
            return outcome
        }
        return try holds(resolved, rootOf: floored, context: context) ? outcome : .failed(.resetFloored)
    }

    /// Whether the floored init derives a root `resolved` holds (`floored`, knit-next `RatchetEngine.kt:592-603` at
    /// `f018bc8ce`, its ADR 2026-11.sfms): a root candidate's, the active root, or `prevRoot`, live or past its drain and not
    /// yet retired. Such an init is an era we took and left, since our own re-root drops the anchor and keeps the peer's
    /// root in the slot, and it keeps the ladder's verdict: answered `RESET_FLOORED`, its re-open would adopt a root the
    /// peer has left. One X3DH, the first on the init's ephemeral on this path, and outside the ladder, which does not
    /// throw: an ephemeral X25519 refuses throws out of ``open(_:header:nonce:ct:aad:now:)``, which the caller refuses with
    /// nothing counted, never as `AEAD_FAIL` or `DUPLICATE`.
    private func holds(_ resolved: ResolvedSession, rootOf floored: FlooredReset, context: OpenContext) throws(RatchetCryptoError) -> Bool {
        let root = try respond(context, keys: floored.keys, initial: floored.initial)
        let held = resolved.candidates.map(\.root) + [resolved.session.root] + [resolved.session.prevRoot].compactMap(\.self)
        return held.contains(root)
    }

    // MARK: Sending

    /// The prekey to hand ``seal(_:plaintext:aad:peerPrekey:now:forceNewEpoch:resetFlag:)`` as its fallback base for `session`,
    /// from the peer's pinned `peerPrekey` (`prekeyBase`, knit-next `RatchetEngine.kt:320-333` at `4f3cd995`, #174): the
    /// one place the rule lives. A session we initiated that the peer has not answered bases every `pe = 0` epoch on the
    /// prekey its init names, the key the receiver resolves by `init.pkid`. ``initiate(peerId:identity:peerIdentity:peerPrekey:now:)``
    /// records it, so this matters only for a row an older build initiated with no base recorded: the peer's current
    /// prekey serves it only while it is still that one, and `nil` otherwise makes the next epoch boundary answer `nil`
    /// (a chat then goes v1, which the peer reads) rather than seal a frame the peer cannot open. Any other session is
    /// based on the peer's own epoch and never reads the prekey.
    public static func prekeyBase(_ session: SessionState, peerPrekey: PeerPrekey?) -> PeerPrekey? {
        guard let peerPrekey, !(session.weAreInitiator && !session.confirmed && peerPrekey.id != session.initPkid) else {
            return nil
        }
        return peerPrekey
    }

    /// Whether the next seal needs a fresh epoch (`needsNewEpoch`, `:300-311`): none yet, or a resolution that took the
    /// root away nulled the chain; the peer has contributed an epoch newer than our base (every turnaround is a fresh
    /// DH); the epoch is full; or it is a day old. The age reads our own clock against our own stamp, wrapping as
    /// Kotlin's `Long` does.
    static func needsNewEpoch(_ session: SessionState, now: Int64) -> Bool {
        if session.sendEpoch == 0 || session.sendChainKey == nil {
            return true
        }
        let healing = session.peerBaseEpoch > session.sendEpochBaseEpoch
        let full = session.sendCount >= maxEpochMessages
        let aged = now &- session.sendEpochStartedAt >= maxEpochAgeMilliseconds
        return healing || full || aged
    }

    /// A session with its send epoch just started, and that epoch's pair (`Started`, `:825-828`).
    private struct Started {
        let session: SessionState
        let epoch: LocalEpoch
    }

    /// A fresh send epoch (`startSendEpoch`, `:830-859`): a new pair, numbered one past the last, DHed against
    /// `basePub` under the session root, with the epoch sender's role as the direction.
    private func startSendEpoch(
        _ session: SessionState,
        basePub: [UInt8],
        baseEpoch: Int,
        now: Int64
    ) throws(RatchetCryptoError) -> Started {
        let pair = keyPair()
        let se = session.sendEpoch + 1
        let keys = RatchetCrypto.deriveEpoch(
            sessionRoot: session.root,
            dhShared: try RatchetCrypto.dh(pair.privateKey, basePub),
            senderIsInitiator: session.weAreInitiator,
            senderEpoch: se,
            baseEpoch: baseEpoch
        )
        var fresh = session
        fresh.sendEpoch = se
        fresh.sendEpochPub = pair.publicKey
        fresh.sendChainKey = keys.chainKey
        fresh.sendCount = 0
        fresh.sendEpochStartedAt = now
        fresh.sendEpochBaseEpoch = baseEpoch
        let epoch = LocalEpoch(epoch: se, privateKey: pair.privateKey, publicKey: pair.publicKey, createdAt: now)
        return Started(session: fresh, epoch: epoch)
    }

    // MARK: Opening

    /// Structural bounds only (`headerSane`, `:346-349`): nothing here reads the session, so what it refuses is
    /// `BAD_HEADER`, which never counts toward a reset. Both epoch numbers are bounded on both sides, since a negative or
    /// absurd `pe` used to reach a missing-key report (`EPOCH_GONE`), which does count. `pe = 0` names our signed prekey
    /// and is legal only while an init rides.
    ///
    /// The scheme's own rules come with it (the `pqxdh` contract, §6, revisions 1, 7 and 10): a v4 header carries an init
    /// and that init its KEM half, a v2 or v3 init never does, and a KEM half is a `kct` of exactly 1,568 bytes and a
    /// `kpkid` of 1 or more. A `kpkid` in range that we never held is no bad header: it takes the missing-prekey path, as an
    /// unknown `pkid` does (``OpenContext/responderKeys(for:)``).
    public static func headerSane(_ header: RatchetHeader, scheme: DmScheme) -> Bool {
        let bounded =
            (1...maxEpochNumber).contains(header.se) && (0..<maxEpochMessages).contains(header.n)
            && header.ek.count == RatchetCrypto.keyByteCount && (0...maxEpochNumber).contains(header.pe)
            && (header.pe >= 1 || header.initial != nil)
        let pq = header.initial?.pq
        let fits = scheme == .pqInit ? pq != nil : pq == nil
        return bounded && fits && pq.map(pqInitSane) ?? true
    }

    /// A KEM half's structure, before any key work (contract §6, revisions 1 and 7): a `kct` of exactly 1,568 bytes and a
    /// `kpkid` of 1 or more.
    static func pqInitSane(_ pq: PqInit) -> Bool {
        pq.kpkid >= 1 && pq.kct.count == PostQuantumCrypto.kemCiphertextByteCount
    }

    /// Whether `nonce` fits `scheme`: v2 carries a 12-byte IV, v3 and v4 none, their nonce derived.
    public static func nonceSane(_ nonce: [UInt8]?, scheme: DmScheme) -> Bool {
        guard let nonce else {
            return scheme != .named
        }
        return scheme == .named && nonce.count == RatchetCrypto.nonceByteCount
    }

    /// Why a frame with no session to read it under fails (`sessionFailure`, `:494-502`): an init naming a prekey we no
    /// longer hold, its X25519 prekey or, for a v4 init, its KEM prekey (the `pqxdh` contract, §6), is `EPOCH_GONE`,
    /// anything else `NO_SESSION`, an init a session of ours anchored before included, which says only that the peer holds
    /// a session we lost, whichever prekey it names (ADR 2026-10.wcex).
    static func sessionFailure(_ context: OpenContext, header: RatchetHeader) -> OpenOutcome.Failed {
        guard let initial = header.initial, !context.initAnsweredBefore, context.responderKeys(for: initial) == nil else {
            return .noSession
        }
        return .epochGone
    }
}
