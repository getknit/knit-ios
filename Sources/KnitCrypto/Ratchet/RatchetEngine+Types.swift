public import KnitWire

extension RatchetEngine {
    /// One peer's session, as its row will hold it (`SessionState`, `RatchetEngine.kt:41-65`). Field names are
    /// Kotlin's, so a column, a state digest and a vector read the same. Fields are `var` where Kotlin has `copy`.
    ///
    /// Left out: Kotlin's `sendEpochExport`, the epoch's export half, which only knit-next's spool reads and which
    /// production never reads back. Of the spool's exports this port takes the root's alone, derived from ``root`` and
    /// ``prevRoot`` on demand (`RatchetCrypto.exportRoot`, ADR 2026-11.adrq); the epoch's stays out.
    public struct SessionState: Sendable, Equatable {
        /// The peer.
        public var peerId: NodeId
        /// Whether the peer has shown it holds this root: a responder's session is confirmed from the start, and an
        /// initiator's once the peer seals against an epoch of ours under it. Until then every frame carries the init.
        public var confirmed: Bool
        /// Whether we sent the init this root came from. It sets each direction's epoch label.
        public var weAreInitiator: Bool
        /// The session root, which never changes for the session's life. A secret.
        public var root: [UInt8]
        /// The other root a resolution kept: the one a replacement, a reset or a race's loss left, or the loser's root a
        /// race's winner reads. It opens frames still on their way, read-only, until ``prevRootExpiresAt``.
        public var prevRoot: [UInt8]?
        /// Our role under ``prevRoot``.
        public var prevRootWeAreInitiator: Bool
        /// When ``prevRoot`` stops opening frames, on our clock.
        public var prevRootExpiresAt: Int64
        /// Set exactly while ``prevRoot`` is our own init, abandoned unconfirmed because we lost a race to the peer's
        /// (`prevRootOwnInitAt`, knit-next `RatchetEngine.kt:55-61` at `f018bc8ce`, its ADR 2026-10.4mjm's rule C): that
        /// init's own ``establishedAt``, our clock, read before the race-loser branch overwrote it with the winner's
        /// `init.at`. Only that branch sets it; every other write of ``prevRoot`` clears it, so a root that was confirmed and
        /// later replaced never qualifies. The reclaim restores ``establishedAt`` from it. Not in the ratchet vectors' state
        /// digest, which knit-next's pins without it.
        public var prevRootOwnInitAt: Int64?
        /// When the session started: our clock exactly when we initiated, else the peer's `init.at` (Kotlin's
        /// `establishedAtIsOurOwnClockExactlyWhenWeAreTheInitiator`). The session layer's era gate relies on that split.
        public var establishedAt: Int64
        /// Our pending init's ephemeral, sent until the session confirms.
        public var initEphPub: [UInt8]?
        /// The id of the peer's prekey our init names.
        public var initPkid: Int
        /// The peer init we last resolved (answered, adopted or drained): known by its ephemeral, never its stamp, so a
        /// re-served init is inert.
        public var peerInitEphPub: [UInt8]?
        /// The base we DH our next epoch against: the peer's newest epoch once it has contributed one, else, for a session
        /// we initiated, the prekey our init names, at ``peerBaseEpoch`` 0 (#174). `nil` for a session that holds neither:
        /// a replacement we adopted before the peer's first epoch, or a row an older build initiated.
        public var peerBasePub: [UInt8]?
        /// That epoch's number, 0 for none.
        public var peerBaseEpoch: Int
        /// Our send epoch's number, 0 before the first.
        public var sendEpoch: Int
        /// Our send epoch's public key, the header's `ek`.
        public var sendEpochPub: [UInt8]?
        /// The chain key the next seal spends. A secret.
        public var sendChainKey: [UInt8]?
        /// How many frames the send epoch has sealed, the next one's `n`.
        public var sendCount: Int
        /// When the send epoch started, on our clock.
        public var sendEpochStartedAt: Int64
        /// The peer epoch the send epoch is based on, the header's `pe`: 0 for the peer's prekey.
        public var sendEpochBaseEpoch: Int
        /// The highest of our epochs the peer has sealed against.
        public var highestPeAcked: Int
        /// When we last sealed a reset to this peer, on our clock; the session layer's.
        public var lastResetSentAt: Int64
        /// When we last sealed a reset that starts our own undecryptable floor (the `pqxdh` contract, §9); the session layer's.
        public var lastUnreadableResetAt: Int64
        /// The post-quantum half of the row (``PqSession``), carried as stored until phase 3 reads it.
        public var pq: PqSession

        /// A session, every optional field defaulting as Kotlin's do.
        public init(
            peerId: NodeId,
            confirmed: Bool,
            weAreInitiator: Bool,
            root: [UInt8],
            prevRoot: [UInt8]? = nil,
            prevRootWeAreInitiator: Bool = false,
            prevRootExpiresAt: Int64 = 0,
            prevRootOwnInitAt: Int64? = nil,
            establishedAt: Int64,
            initEphPub: [UInt8]? = nil,
            initPkid: Int = 0,
            peerInitEphPub: [UInt8]? = nil,
            peerBasePub: [UInt8]? = nil,
            peerBaseEpoch: Int = 0,
            sendEpoch: Int = 0,
            sendEpochPub: [UInt8]? = nil,
            sendChainKey: [UInt8]? = nil,
            sendCount: Int = 0,
            sendEpochStartedAt: Int64 = 0,
            sendEpochBaseEpoch: Int = 0,
            highestPeAcked: Int = 0,
            lastResetSentAt: Int64 = 0,
            lastUnreadableResetAt: Int64 = 0,
            pq: PqSession = PqSession()
        ) {
            self.peerId = peerId
            self.confirmed = confirmed
            self.weAreInitiator = weAreInitiator
            self.root = root
            self.prevRoot = prevRoot
            self.prevRootWeAreInitiator = prevRootWeAreInitiator
            self.prevRootExpiresAt = prevRootExpiresAt
            self.prevRootOwnInitAt = prevRootOwnInitAt
            self.establishedAt = establishedAt
            self.initEphPub = initEphPub
            self.initPkid = initPkid
            self.peerInitEphPub = peerInitEphPub
            self.peerBasePub = peerBasePub
            self.peerBaseEpoch = peerBaseEpoch
            self.sendEpoch = sendEpoch
            self.sendEpochPub = sendEpochPub
            self.sendChainKey = sendChainKey
            self.sendCount = sendCount
            self.sendEpochStartedAt = sendEpochStartedAt
            self.sendEpochBaseEpoch = sendEpochBaseEpoch
            self.highestPeAcked = highestPeAcked
            self.lastResetSentAt = lastResetSentAt
            self.lastUnreadableResetAt = lastUnreadableResetAt
            self.pq = pq
        }
    }

    /// One of our own epoch pairs, which a peer DHes against (`LocalEpoch`, `:68-73`). A number minted again, after our
    /// reset restarted the numbering, replaces the dead era's key (knit-next ADR 027).
    public struct LocalEpoch: Sendable, Equatable {
        /// The epoch's number, a peer's `pe`.
        public let epoch: Int
        /// The private scalar. A secret.
        public let privateKey: [UInt8]
        /// The public value, the header's `ek` while it sends.
        public let publicKey: [UInt8]
        /// When it was minted, on our clock: retention orders by it, never by number.
        public let createdAt: Int64

        /// An epoch pair.
        public init(epoch: Int, privateKey: [UInt8], publicKey: [UInt8], createdAt: Int64) {
            self.epoch = epoch
            self.privateKey = privateKey
            self.publicKey = publicKey
            self.createdAt = createdAt
        }
    }

    /// One peer epoch's receive chain (`RecvEpoch`, `:79-85`), tagged with the root that derived it: only that root's
    /// candidate reads it (knit-next ADR 2026-10.gcrd).
    public struct RecvEpoch: Sendable, Equatable {
        /// The peer's epoch number.
        public var epoch: Int
        /// ``RatchetCrypto/rootTag(_:)`` of the root it was derived under.
        public var rootTag: Int64
        /// The chain key at ``next``. A secret.
        public var chainKey: [UInt8]
        /// The next index the chain has not spent; an index below it is consumed under this root.
        public var next: Int
        /// When it last opened a frame, on our clock: retention drops a chain unused for 48 h.
        public var lastUsedAt: Int64

        /// A receive chain.
        public init(epoch: Int, rootTag: Int64, chainKey: [UInt8], next: Int, lastUsedAt: Int64) {
            self.epoch = epoch
            self.rootTag = rootTag
            self.chainKey = chainKey
            self.next = next
            self.lastUsedAt = lastUsedAt
        }
    }

    /// A stored message key for a frame that has not arrived yet (`SkippedKey`, `:88-94`), tagged like ``RecvEpoch``.
    /// Inserted only if absent, and spent by its own root's tag (`RatchetDao.kt:92-102`).
    public struct SkippedKey: Sendable, Equatable {
        /// The peer's epoch number.
        public let epoch: Int
        /// ``RatchetCrypto/rootTag(_:)`` of the root it was derived under.
        public let rootTag: Int64
        /// The chain index it opens, Kotlin's `idx`.
        public let index: Int
        /// The message key. A secret.
        public let messageKey: [UInt8]
        /// When it was derived, on our clock: skipped keys age from creation.
        public let createdAt: Int64

        /// A skipped key.
        public init(epoch: Int, rootTag: Int64, index: Int, messageKey: [UInt8], createdAt: Int64) {
            self.epoch = epoch
            self.rootTag = rootTag
            self.index = index
            self.messageKey = messageKey
            self.createdAt = createdAt
        }
    }

    /// What ``RatchetEngine/open(_:header:nonce:ct:aad:now:)`` needs from storage (`OpenContext`, `:135-168`): the
    /// caller reads rows, the engine does the math.
    public struct OpenContext: Sendable {
        /// Our node id: the race tiebreak and the remnant guard compare it with the peer's, as ASCII.
        public var selfNodeId: NodeId
        /// The peer, the frame's verified sender.
        public var peerId: NodeId
        /// The session held with the peer, if any.
        public var session: SessionState?
        /// Every stored receive chain for the header's `se`, whatever root derived it; each candidate takes its own tag's.
        public var recvEpochs: [RecvEpoch]
        /// Every stored skipped key for the header's `(se, n)`, whatever root derived it.
        public var skippedKeys: [SkippedKey]
        /// Our local epoch's private key for the header's `pe`, when `pe ≥ 1` and we still hold it: looked up by number
        /// alone (`RatchetSessions.kt:134`).
        public var ownBasePrivateKey: [UInt8]?
        /// Our identity, whose X25519 half X3DH answers with.
        public var identity: IdentityKeys
        /// The peer's pinned bundle, whose X25519 half X3DH answers to.
        public var peerIdentity: PublicKeyBundle
        /// Our prekey the init names by `pkid`, while we keep it (``PrekeyRing/prekey(id:)``); `nil` with no init.
        public var prekeyForInit: SignedPrekey?
        /// Our ML-KEM-1024 prekey a v4 init names by `kpkid`, while we keep it (``PrekeyRing/kemPrekey(id:)``); `nil` with no
        /// init, a classical init, or a `kpkid` we never held or have rotated out (the `pqxdh` contract, §6).
        public var kemPrekeyForInit: KemPrekey?
        /// Whether the peer is locked (the `pqxdh` contract, §8, revision 10): its ML-DSA key pinned and it in the keep set,
        /// or a lock the store could not read, which counts as locked. A classical init from it never establishes, races or
        /// replaces a session (``OpenOutcome/Failed/downgradeRefused``).
        public var peerLocked = false
        /// Whether an init that would replace a resolved session may do so now. The session layer floors replacements
        /// per peer, an hour, or a minute for an init flagged `FLAG_RESET` (knit-next ADR 023); `false` leaves the init
        /// inert, and the frame is read under the roots already held.
        public var allowReplacement: Bool
        /// Whether the frame's header carries `FLAG_RESET`: the peer asking to start over. It exempts the init from the
        /// race-remnant guard and keeps it out of the read-only remnant candidate, since a reset is minted fresh and is
        /// adopted or refused, never read without adoption (knit-next ADR 024).
        public var resetRequested: Bool
        /// Whether an init the held session has not resolved may move its era at all, by a race or a replacement. `false`
        /// only for a frame this port's own custody hands back at start (ADR 2026-10.5sk9, phase P5a), which is read
        /// under the roots already held: its first verdict came before the restart, and an era it would move to may be
        /// one the pair has since left. Kotlin replays nothing from its own custody, so it has no such open. With no
        /// session held, an init still establishes one.
        public var allowEraChange: Bool
        /// Whether the frame's init is one a session of ours anchored before and no longer holds: its ephemeral is among
        /// those the identity's item keeps (``PrekeyRing/answered(_:by:now:)``, ADR 2026-10.wcex), and the session held, if
        /// any, is anchored on another. Such an init is resolved: it neither establishes, races nor replaces, and with no
        /// session held the frame is `NO_SESSION`, whatever prekey it names; with one, it is read under the roots held, as
        /// ``allowEraChange`` `false` reads it. Kotlin's anchor rule (`RatchetEngine.kt:575-578` at `4f3cd995`) carried
        /// across an iPhone reinstall, which keeps the Keychain and loses the session rows.
        public var initAnsweredBefore: Bool
        /// Whether the session layer judged the frame sealed before the session we hold began (`predatesSession`, knit-next
        /// `RatchetEngine.kt:181-187` at `f018bc8ce`): its raw signed `sentAt`, the sender's clock, more than the skew bound
        /// before our `establishedAt`, which is our clock because we initiated (knit-next ADR 026). Only the race branch of
        /// the resolution reads it, for an init that derives our draining `prevRoot` (knit-next ADR 2026-10.j67x's rule 2).
        public var predatesSession: Bool
        /// Whether the session layer judged the frame sealed after the init we lost a race to (`sealedSinceLostRace`,
        /// `:188-196`, knit-next ADR 2026-10.4mjm): the session holds ``SessionState/prevRootOwnInitAt``, and the frame's raw
        /// signed `sentAt` is more than the skew bound past the session's `establishedAt`, the winning init's `at`, both the
        /// peer's clock. Only the draining `prevRoot` candidate reads it, to tell whether opening under it reclaims our init.
        public var sealedSinceLostRace: Bool

        /// A context; replacement and era changes allowed, no reset requested, no init answered before, and neither of the
        /// session layer's era stamps judged, unless said.
        public init(
            selfNodeId: NodeId,
            peerId: NodeId,
            session: SessionState?,
            recvEpochs: [RecvEpoch],
            skippedKeys: [SkippedKey],
            ownBasePrivateKey: [UInt8]?,
            identity: IdentityKeys,
            peerIdentity: PublicKeyBundle,
            prekeyForInit: SignedPrekey?,
            kemPrekeyForInit: KemPrekey? = nil,
            allowReplacement: Bool = true,
            resetRequested: Bool = false,
            allowEraChange: Bool = true,
            initAnsweredBefore: Bool = false,
            predatesSession: Bool = false,
            sealedSinceLostRace: Bool = false
        ) {
            self.selfNodeId = selfNodeId
            self.peerId = peerId
            self.session = session
            self.recvEpochs = recvEpochs
            self.skippedKeys = skippedKeys
            self.ownBasePrivateKey = ownBasePrivateKey
            self.identity = identity
            self.peerIdentity = peerIdentity
            self.prekeyForInit = prekeyForInit
            self.kemPrekeyForInit = kemPrekeyForInit
            self.allowReplacement = allowReplacement
            self.resetRequested = resetRequested
            self.allowEraChange = allowEraChange
            self.initAnsweredBefore = initAnsweredBefore
            self.predatesSession = predatesSession
            self.sealedSinceLostRace = sealedSinceLostRace
        }
    }

    /// How an open ended (`OpenOutcome`, `:170-193`).
    public enum OpenOutcome: Sendable {
        /// The frame opened.
        case opened(Opened)
        /// It did not, and nothing changed.
        case failed(Failed)

        /// The plaintext and what to persist with the message row.
        public struct Opened: Sendable {
            /// The frame's plaintext: `MessageContent` for v2, `MessageContentV2` for v3.
            public let plaintext: [UInt8]
            /// The state change to commit in the message's store unit.
            public let delta: OpenDelta
        }

        /// The typed failures, which the session layer maps to drop reasons and the reset heuristic. Only `NO_SESSION`,
        /// `EPOCH_GONE` and `AEAD_FAIL` from an authenticated frame count toward a reset; `DUPLICATE`, `BAD_HEADER` and
        /// `RESET_FLOORED` never do (`RESET_TRIGGERING_DROPS`, `InboundPipeline.kt:3690-3704`).
        public enum Failed: Sendable, Equatable, Hashable {
            /// No session and no usable init: the peer assumes state we do not have.
            case noSession
            /// The header names one of our epochs or prekeys we no longer hold, or never did.
            case epochGone
            /// The index is already spent and no skipped key is held: a benign re-delivery.
            case duplicate
            /// A structurally invalid or out-of-bounds header.
            case badHeader
            /// Keys resolved and the AEAD refused: another era's root, a corrupt frame, or tampering.
            case aeadFail
            /// A `FLAG_RESET` init refused by the replacement floor alone (``OpenContext/allowReplacement`` false, a newer
            /// `at`, an ephemeral never resolved, our prekey held), whose frame nothing opened and whose root is none the
            /// session holds: not the active root, not `prevRoot`, live or past its drain, not a race's other root
            /// (`RESET_FLOORED`, knit-next `RatchetEngine.kt:222-233` at `f018bc8ce`, its ADR 2026-11.sfms). A flagged init is
            /// adopted or refused, never read (knit-next ADR 2026-09.pz9g), so its frame was never opened and is no re-serve
            /// of a spent index: it outranks ``duplicate``, which the resetter's restarted `se = 1 n = 0` would otherwise meet
            /// on the previous reset's row (knit-next #251). It never counts toward a reset: the peer asked to re-root inside
            /// our floor, and the caller holds the frame and opens it again once the floor ends. This port also answers it at
            /// the start's replay, whatever the floor that died with the process said (ADR 2026-10.5sk9's P9b amendment).
            case resetFloored
            /// A classical init that would replace a session whose root is post-quantum, read past the anchor, the held roots
            /// and the staleness check, whose frame nothing we hold opened (the kind rule, the `pqxdh` contract, §8, revision
            /// 10): a classical init never replaces a post-quantum session, from any peer. Below ``duplicate``, so a re-serve of
            /// a frame we already read stays the benign verdict, and never evidence for a reset; phase 3b's downgrade lock
            /// counts it toward its own, threshold-one reset for a locked peer.
            case downgradeRefused
        }
    }

    /// What an open changes (`OpenDelta`, `:195-204`), to apply in one store unit in this order: the purge, the session,
    /// the receive chain, the skipped keys inserted if absent, then the spent key deleted by its own root's tag
    /// (`applyOpen`, `RatchetRepository.kt:54-92`).
    public struct OpenDelta: Sendable {
        /// The session after the open: upsert.
        public let session: SessionState
        /// The receive chain to upsert, keyed by `(epoch, rootTag)`; `nil` when only a skipped key was spent and its
        /// chain is gone.
        public let recvEpoch: RecvEpoch?
        /// Keys for the indices the frame skipped, inserted only where none is stored.
        public let skippedInserts: [SkippedKey]
        /// The tag of the skipped key the frame spent at the header's `(se, n)`: only that root's key goes.
        public let consumedSkippedTag: Int64?
        /// Whether a root change was adopted: drop every receive chain and skipped key held for the peer first, but
        /// ``keepRecvTag``'s.
        public let purgePeerRecvState: Bool
        /// With ``purgePeerRecvState``, the one root whose receive state survives the purge, by its tag: the root a reclaim
        /// moved back to, whose chains and skipped keys are the era we hold next, an earlier frame of it perhaps read
        /// read-only (`keepRecvTag`, knit-next `RatchetEngine.kt:246-251` at `f018bc8ce`). `nil` purges everything.
        public let keepRecvTag: Int64?
        /// Whether this open moved the session back onto our own init, lost to a race, because the peer sealed under it as
        /// responder (`reclaimed`, `:252-253`, knit-next ADR 2026-10.4mjm). The session layer reads it as our init answered.
        public let reclaimed: Bool
        /// The tag of the root candidate the frame opened under (`openedRootTag`, `RatchetEngine.kt:523`, `:901`): set on
        /// every rung, a skipped key's, a live chain's and a fresh derivation's alike, so no caller falls back to reading
        /// the session's root as the one that opened it. A ctl that files what it carries by era reads it with
        /// ``openedUnderActiveRoot`` (the presence key, ADR 2026-11.sv5t).
        public let openedRootTag: Int64
        /// Whether this open established or replaced the session under a post-quantum init, the responder's half of
        /// `pqRoots` (the `pqxdh` contract, §10, revision 7): an establish, a replacement or a race lost to a v4 init, read
        /// under the root it adopted. Never a reclaim, and never an init already resolved.
        public var adoptedPqRoot = false
        /// When this open adopted the peer's post-quantum init over our own unconfirmed classical one (the kind rule, the
        /// `pqxdh` contract, §8): that init's `establishedAt`, our clock, from which our DMs sealed under it, which a locked
        /// peer refused, are sealed again. 0 when a race resolved over our own pending re-root or reset, won or lost, whose
        /// drained root left the slot (revision 11): the whole re-seal window. `nil` otherwise.
        public var abandonedOwnInitAt: Int64?
        /// With ``abandonedOwnInitAt``, whether the classical init abandoned was our own reset, so its ask goes again under
        /// the adopted root (revision 10).
        public var abandonedOwnReset = false
        /// With ``abandonedOwnInitAt``, when this open left our own unconfirmed **classical** init for the peer's root (a race
        /// lost by kind, or over our own pending classical reset): that init's root tag, under which the ✓✓ we sealed rode it,
        /// so the caller re-sends them under the root held now (the `pqxdh` contract, §9, revision 22, F2; Android's
        /// `OpenedUnder.abandonedOwnRootTag`). Chosen by root, never by a stamp, which a seal reads before it commits. `nil`
        /// otherwise, a v4 init of ours included.
        public var abandonedOwnRootTag: Int64?
        /// Whether the frame opened read-only under its own init's root, F4's or the race remnant's read (`pqxdh`, §8, F4).
        public var readClassicalRemnant = false

        /// Whether the frame opened under the root the session holds once this open commits
        /// (`RatchetSessions.OpenedUnder`, `RatchetSessions.kt:290-292` at knit-next `cad69c77b`; the pz9g predicate):
        /// true for a fresh session, an adopted replacement or race, a reclaim, and for a skipped key or live chain under that root;
        /// false for a drain under `prevRoot` or a late read under a race's other root. It is not the era effects of
        /// ``Ladder``'s `touch`: a skipped-key or live-chain open under the active root is active here and moves no era there.
        public var openedUnderActiveRoot: Bool {
            openedRootTag == RatchetCrypto.rootTag(session.root)
        }
    }
}
