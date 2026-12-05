public import KnitCrypto
public import KnitWire

extension RatchetSessions {
    /// What one of the facade's calls came to, under the store unit's contract (ADR 2026-10.5sk9's P4a amendment).
    public enum Answer<Result> {
        /// The call's unit ended on its own, committed as the outermost or having changed nothing, and the floors held in
        /// memory already moved: `Result` may be used now.
        case settled(Result)
        /// The call ran inside a unit the caller opened. `Result` stands only once that outermost unit commits; the caller
        /// then passes the ``Settlement`` to ``RatchetSessions/settle(_:)``, and only then sends or delivers what `Result`
        /// holds. A helper that sent on a joined answer whose outer unit then failed would have put a frame on air whose
        /// chain advance rolled back, and the next seal would reuse its message key.
        case joined(Result, Settlement)
        /// A store failed: nothing persisted, no floor moved, and nothing in the call may be used. An inbound frame whose
        /// open failed this way is kept in memory as the copy that failed, and the engine opens it again at the next sweep
        /// (``RatchetReplay``).
        case failed
    }

    /// A DM seal's result (`sealDm`'s `EncEnvelope?`, `RatchetSessions.kt:223-277`).
    public enum Sealing: Sendable, Equatable {
        /// The envelope, persisted with the chain it spent, and the ``RatchetCrypto/rootTag(_:)`` of the session root that
        /// very seal committed under (`TaggedSeal`, knit-next `RatchetSessions.kt` at `afdd37204`, ADR 2026-10.8hn6): on
        /// first contact the session its own initiation created, which no read before the seal could see. It is the era a
        /// caller files the frame under (the sealed receipt's re-ack memo, ``DmReAckLedger``); compare it with
        /// ``RatchetSessions/rootTag(of:)``, and never re-read the session after the seal to stand in for it.
        case sealed(EncEnvelope, rootTag: Int64)
        /// No session and no prekey to start one, or a new epoch due with no base: nothing changed. A chat then goes as
        /// v1, a ctl as its cleartext frame, and a seed waits.
        case unavailable
        /// X25519 refused the peer's identity key or prekey, which a peer signs as it likes: nothing changed, handled as
        /// ``unavailable``, and nothing counts toward a reset.
        case refusedKey
        /// An answer's seal (``RatchetSessions/sealAnswer(to:prekey:plaintext:aad:now:ridesOwnFirstContact:)``) found no
        /// session the peer holds: none at all, or our own init still unanswered. Nothing changed, and nothing may go in its
        /// place: never a cleartext or v1 form, since a sealed tick is never downgraded, and never dropped for good either.
        /// It waits for the session to be answered (`AnswerSeal.Declined`, knit-next `RatchetSessions.kt:390-403` at
        /// `989abec66`).
        case declined
        /// A seal asked as one of our own unprompted ctls (``RatchetSessions/sealTick(to:prekey:plaintext:aad:now:accepts:)``:
        /// a delivery tick, a seed's ack, a key request) found a quiet responder session, one the peer's init began and we
        /// have never sealed on, toward a peer the user has not accepted (``QuietSession/quietToward(_:accepts:)``; knit-ios
        /// #66, knit-next #377). Nothing changed: the seal would have confirmed the peer and opened the answer gate with no
        /// act of the user's (ADR 2026-11.a25p). The caller sends the frame's cleartext form or nothing, and never holds it.
        case quiet
        /// No session, toward a locked peer this phone is not ready toward (the `pqxdh` contract, §8): nothing changed, and
        /// nothing may go in its place, neither a classical init nor v1. A DM waits while this phone asks for the peer's
        /// `pqkeys`, and goes once they pin.
        case waitsForPostQuantum
    }

    /// An open's result (`peekOpen` and `commitOpen`, `RatchetSessions.kt:161-221`, in one phase).
    public enum Opening<Work> {
        /// The frame opened, and its changes stand with the caller's: the plaintext, `MessageContent` for v2 and
        /// `MessageContentV2` for v3, and the work the caller's body answered for after the commit.
        case opened(plaintext: [UInt8], work: Work)
        /// The frame opened as ``opened(plaintext:work:)`` did, read under the roots held, though its init is one a session
        /// of ours anchored before a reinstall (ADR 2026-10.wcex): the late race loser's read-only remnant. Its init is never
        /// answered.
        case openedStale(plaintext: [UInt8], work: Work)
        /// The engine refused the frame with a typed failure: nothing changed. Only an authenticated frame's failure in
        /// ``RatchetResetPolicy/triggeringFailures`` may go on to
        /// ``RatchetSessions/noteUndecryptable(from:frameId:sentAt:now:epochGoneBase:)``.
        case refused(RatchetEngine.OpenOutcome.Failed)
        /// The frame's init is one a session of ours anchored before a reinstall, and the engine refused it with this
        /// failure, under the session held or with none: nothing changed, and it is evidence about no era we hold, so it
        /// counts toward a reset only as `NO_SESSION`, while no session is held (ADR 2026-10.wcex). It proves the peer holds a
        /// session we lost, and `resetsAtOnce` says whether that calls for our flagged reset now, by
        /// ``RatchetResetPolicy/resetsOnAnsweredInit(_:)`` on the session the open's unit read.
        case stale(RatchetEngine.OpenOutcome.Failed, resetsAtOnce: Bool)
        /// X25519 refused the init's ephemeral or the peer's identity key in the X3DH respond, where Tink throws out of
        /// Kotlin's engine (`InboundPipeline`'s `runCatching`, `DECRYPT_FAILED`): nothing committed, and nothing counts
        /// toward a reset.
        case rejected
        /// It opened, and the caller's body answered `nil`: every write of the unit, the open's included, is undone.
        case abandoned
    }

    /// What the retired-base gate judged an `EPOCH_GONE` on (`RetiredBase`, knit-next `RatchetSessions.kt:612-617` at
    /// `4f3cd995`): the frame's base, our lowest epoch still held, and the newest of ours the peer has sealed against.
    public struct RetiredBase: Sendable, Equatable {
        /// The local epoch the frame's header named, `pe`.
        public let pe: Int
        /// The lowest epoch number we still hold for the peer.
        public let lowestRetained: Int
        /// The session's `highestPeAcked`.
        public let highestPeAcked: Int
    }

    /// A reset's result (`ResetSeal`, `RatchetSessions.kt:516-531`), with the plan that decided it.
    public enum ResetSealing: Sendable, Equatable {
        /// The reset marker, sealed v2 and persisted: under a fresh root when the plan re-rooted, else under the session
        /// held, flagged while an init rides.
        case sealed(EncEnvelope, plan: RatchetResetPolicy.Plan)
        /// Nothing sealed: the plan declined, for `reason`, in Android's words.
        case declined(reason: String, plan: RatchetResetPolicy.Plan)
        /// The peer has no usable prekey, or the session held cannot be sealed under: nothing changed.
        case noPrekey
        /// X25519 refused the peer's identity key or prekey: nothing changed.
        case refusedKey
    }

    /// A DM ratchet frame as an open reads it: the header, the envelope's scheme (``DmScheme``), the carried v2 nonce
    /// (`nil` for v3 and v4, whose nonce derives), the ciphertext with its tag, and the AAD, the v1 header
    /// `"{id}|{senderId}|{sentAt}|{recipientId}"`.
    public struct Frame: Sendable, Equatable {
        /// The ratchet header.
        public let header: RatchetHeader
        /// The envelope's version, as the engine reads it: how the header is bound and the nonce made.
        public let scheme: DmScheme
        /// The 12-byte v2 IV, or `nil` for v3 and v4.
        public let nonce: [UInt8]?
        /// The ciphertext followed by its tag.
        public let ct: [UInt8]
        /// The frame's v1 header, as bytes.
        public let aad: [UInt8]

        /// A frame of `scheme`.
        public init(header: RatchetHeader, scheme: DmScheme, nonce: [UInt8]?, ct: [UInt8], aad: [UInt8]) {
            self.header = header
            self.scheme = scheme
            self.nonce = nonce
            self.ct = ct
            self.aad = aad
        }

        /// A v2 frame when it carries `nonce`, else a v3 one: the two forms before post-quantum, for a caller that seals no
        /// v4.
        public init(header: RatchetHeader, nonce: [UInt8]?, ct: [UInt8], aad: [UInt8]) {
            self.init(header: header, scheme: nonce == nil ? .compact : .named, nonce: nonce, ct: ct, aad: aad)
        }

        /// The frame a v2, v3 or v4 envelope carries, or `nil` for any other. A v3 or v4 envelope's nonce is not read, since
        /// the nonce derives (`decryptAndDeliverV2`'s `enc.nonce.takeIf { !v3 }`); that it is empty, and that a v2 one is 12
        /// bytes, is the pipeline's to check first (`InboundPipeline.kt:1025-1028`), which the engine's inbound path does
        /// with `RatchetInbound.frame(_:aad:)`.
        public init?(envelope: EncEnvelope, aad: [UInt8]) {
            guard let ratchet = envelope.ratchet, let form = DmScheme(envelopeVersion: envelope.version) else {
                return nil
            }
            self.init(header: ratchet, scheme: form, nonce: form == .named ? envelope.nonce : nil, ct: envelope.ct, aad: aad)
        }
    }

    /// The floors held in memory for one peer, `nil` where none is held: what the vectors' `floorsBefore` states.
    public struct Floors: Sendable, Equatable {
        /// When we last adopted a replacement from the peer, or lost a race to it.
        public let lastReplacementAt: Int64?
        /// When the peer answered our own init.
        public let confirmedAt: Int64?
        /// When we last sealed a reset, held for a peer with no session row (`lastResetSentAtInMemory`).
        public let lastResetSentAt: Int64?
        /// How many distinct undecryptable frame ids are held.
        public let undecryptableIds: Int

        /// Floors as stated.
        public init(lastReplacementAt: Int64?, confirmedAt: Int64?, lastResetSentAt: Int64?, undecryptableIds: Int) {
            self.lastReplacementAt = lastReplacementAt
            self.confirmedAt = confirmedAt
            self.lastResetSentAt = lastResetSentAt
            self.undecryptableIds = undecryptableIds
        }
    }

    /// How a call moves the floors held in memory once its unit commits (``RatchetSessions/settle(_:)``).
    public struct Settlement: Sendable, Equatable {
        /// The peer whose floors move.
        public let peer: NodeId
        /// A replacement adopted, or a race lost, at this time: the replacement floor starts, and the heuristic's ids from
        /// the era left are moot.
        let replacementAdoptedAt: Int64?
        /// The peer answered our own init at this time.
        let initAnsweredAt: Int64?
        /// We sealed a reset at this time, which answers the heuristic's ids.
        let resetSealedAt: Int64?
        /// Whether that reset starts our own undecryptable floor: every cause but the post-quantum re-root (§9).
        var unreadableReset = true
        /// Our init's answer is moot: we left that root.
        let clearsConfirmedAt: Bool
        /// An open moved the session row's root, previous root or confirmation without any of the above: a first session
        /// established, or a responder's confirmed from the start (ADR 2026-11.adrq, P4a).
        var movedRow = false
        /// An open moved the session back onto our own init, lost to a race, because the peer sealed under it as responder
        /// (knit-next ADR 2026-10.4mjm). It also sets ``replacementAdoptedAt`` (the reclaim's purge), ``initAnsweredAt``
        /// (the answer floor) and ``peerReplaced``; this one adds only the log line and the count (`commitOpen`, knit-next
        /// `RatchetSessions.kt:308-311` at `f018bc8ce`).
        var reclaimed = false
        /// With ``initAnsweredAt``: the peer took our init as a replacement of a session of its own, a reclaim or what
        /// ``RatchetSessions/peerReplacedWith(_:)`` reads on the row the answer found, so the sender's `replacedAt` is
        /// stamped too (`commitOpen`, knit-next `RatchetSessions.kt:304-306` at `f018bc8ce`, the 2026-11-01 amendment to its
        /// ADR 2026-09.qerd).
        var peerReplaced = false
        /// A post-quantum root this settlement counts toward `pqRoots` (the `pqxdh` contract, §10, revision 7): our own v4
        /// init minted by a seal, or a peer's adopted by an open, an establish, a replacement or a race lost. Never a
        /// reclaim, nor an init already resolved.
        var pqRoot = false
        /// Every row dropped: the one settlement that clears `replacedAt` (`forget`, knit-next `RatchetSessions.kt:929`).
        private(set) var forgotten = false
        /// A seal that ended a quiet responder's quiet (``QuietSession/keepsAnchor(_:)``) under this anchor: the peer's init,
        /// which the engine keeps in the identity's item once the outermost unit commits (ADR 2026-10.wcex, amended by ADR
        /// 2026-11.a25p). Memory and the Keychain alone; the facade's floors ignore it.
        var keepsAnchor: [UInt8]?

        /// Whether the peer's root generation moves (``RatchetSessions/rootGeneration(of:)``): a replacement or race
        /// adopted, which a reclaim's purge reports too, our own re-root, or every row forgotten, Kotlin's sites
        /// (`RatchetSessions.kt:293-298`, `:787`, `:930` at `f018bc8ce`). ``clearsConfirmedAt`` is set by exactly the re-root
        /// and the forget. Not a session first established, nor a race we won: neither leaves a root the peer holds.
        var movesRoot: Bool {
            replacementAdoptedAt != nil || clearsConfirmedAt
        }

        /// Whether the session row's scopes may have moved (``RatchetSessions/dmScopes(now:)``): a replacement or reset
        /// adopted (a race lost among them), our reset sealed (a re-root, which starts or moves our pending reset and its
        /// drain, or a mark, which ends it), our init answered (which ends it), a row moved (``movedRow``: its root, previous
        /// root, drain, confirmation or pending reset's init, a race we won while our reset waits among them), or every row
        /// forgotten. What bumps ``RatchetSessions/generation`` once the unit commits. A drain that runs out moves no row: the
        /// plane's own timer reads the table again at ``RatchetSessions/DMScopes/retiringUntil``.
        var movesScopes: Bool {
            movedRow || replacementAdoptedAt != nil || initAnsweredAt != nil || resetSealedAt != nil || clearsConfirmedAt
        }

        /// Whether the heuristic's frame ids go: a fresh session or our own reset makes them moot (`RatchetSessions.kt:211`,
        /// `:435`, `:466`).
        var clearsUndecryptable: Bool {
            replacementAdoptedAt != nil || resetSealedAt != nil
        }

        /// Nothing moves.
        static func unchanged(_ peer: NodeId) -> Self {
            Self(peer: peer, replacementAdoptedAt: nil, initAnsweredAt: nil, resetSealedAt: nil, clearsConfirmedAt: false)
        }

        /// An open at `now` that adopted a replacement, or answered our own init.
        static func opened(from peer: NodeId, at now: Int64, adoptedReplacement: Bool, answeredOurInit: Bool) -> Self {
            Self(
                peer: peer,
                replacementAdoptedAt: adoptedReplacement ? now : nil,
                initAnsweredAt: answeredOurInit ? now : nil,
                resetSealedAt: nil,
                clearsConfirmedAt: false
            )
        }

        /// A reset sealed at `now`, under a fresh root when `reRooted`, starting our own undecryptable floor when `unreadable`.
        static func reset(to peer: NodeId, at now: Int64, reRooted: Bool) -> Self {
            reset(to: peer, at: now, reRooted: reRooted, unreadable: true)
        }

        /// ``reset(to:at:reRooted:)``, starting our own undecryptable floor only when `unreadable`.
        static func reset(to peer: NodeId, at now: Int64, reRooted: Bool, unreadable: Bool) -> Self {
            var settlement = Self(
                peer: peer, replacementAdoptedAt: nil, initAnsweredAt: nil, resetSealedAt: now, clearsConfirmedAt: reRooted)
            settlement.unreadableReset = unreadable
            return settlement
        }

        /// Every row dropped.
        static func forgotten(_ peer: NodeId) -> Self {
            var settlement = Self(peer: peer, replacementAdoptedAt: nil, initAnsweredAt: nil, resetSealedAt: nil, clearsConfirmedAt: true)
            settlement.forgotten = true
            return settlement
        }
    }
}

extension RatchetSessions.Answer: Sendable where Result: Sendable {}

extension RatchetSessions.Answer: Equatable where Result: Equatable {}

extension RatchetSessions.Opening: Sendable where Work: Sendable {}

extension RatchetSessions.Opening: Equatable where Work: Equatable {}
