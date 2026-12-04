import KnitCrypto
import KnitStore
import KnitWire

/// The intro driver's send half, pure: `IntroSync`'s `want`, `cancel`, `trySend`, `settle` and `retry` (knit-next
/// `IntroSync.kt:132-151`, `:170-178`, `:246-265`, `:289-319` at `989abec66`; ADR 2026-11.a25p, which lifts ADR
/// 2026-10.tpr5's deferral), which the engine asks and acts on (``MeshEngine/wantIntro(_:)``). The answer half is
/// ``RatchetAnswers``.
///
/// A peer the user added gets one sealed `CTL_PROFILE` marked as a contact request, whose X3DH init rides every copy, as
/// soon as their profile has pinned `CAP_RATCHET` and a prekey, and a fresh copy every ``resendFloorMilliseconds`` while
/// the session stays unconfirmed (`RESEND_FLOOR_MS`, `:348-349`), shorter than custody's 24 h, so a copy is always
/// somewhere the peer can be served it. A confirmed session settles it, and a peer whose pinned profile lacks the ratchet
/// withdraws it (ADR 042's 2026-10 amendment). A pending intro never expires (the `one-sided-adds` contract §8).
///
/// Two deliberate differences from Kotlin:
/// - **The last send is persisted** (``PendingIntro/sentAt``), where Kotlin keeps it in memory and lets a restart send
///   once more (`:97-98`). An iPhone relaunches for Bluetooth far more often (the reasoning of
///   ``MeshEngine/seedSealedProfileVersions()``), and each relaunch would put a fresh intro per pending peer into every
///   custody in reach for a day. A stamp in the future, a clock set back, counts as due. Kotlin's floor in memory is kept
///   beside it (``lastSentAt``), so a write that failed never sends sooner than the floor within the process.
/// - **No pair scope and no grace**, which name the Internet relay's pair scope on Android: this port has none.
///
/// Held in memory, on our wall clock, as Kotlin's floor is.
internal struct IntroDriver {
    /// How long an unconfirmed intro waits before its next copy (`RESEND_FLOOR_MS`, `IntroSync.kt:349`): 20 h.
    static let resendFloorMilliseconds: Int64 = 72_000_000

    /// When each pending intro last went in this process (`lastSentAt`, `IntroSync.kt:98`).
    private var lastSentAt: [NodeId: Int64] = [:]

    /// Whether `intro` is due a copy at `now` (`trySend`'s floor, `IntroSync.kt:312-313`): never sent, or its last copy, in
    /// this process and as stored, at least the floor ago. A stored stamp past `now` is due; one in memory is not, as in
    /// Kotlin.
    func isDue(_ intro: PendingIntro, now: Int64) -> Bool {
        if let last = lastSentAt[intro.peer], now &- last < Self.resendFloorMilliseconds {
            return false
        }
        guard let stored = intro.sentAt, stored <= now else {
            return true
        }
        return now &- stored >= Self.resendFloorMilliseconds
    }

    /// A copy of the intro to `peer` went at `now` (`IntroSync.kt:316`).
    mutating func sent(to peer: NodeId, at now: Int64) {
        lastSentAt[peer] = now
    }

    /// Keeps the floors of `pending` alone: the rest were evicted.
    mutating func keep(_ pending: Set<NodeId>) {
        lastSentAt = lastSentAt.filter { pending.contains($0.key) }
    }

    /// The intro to `peer` is gone: settled, withdrawn or evicted (`lastSentAt.remove`, `IntroSync.kt:145`, `:176`, `:299`).
    mutating func forget(_ peer: NodeId) {
        lastSentAt[peer] = nil
    }
}

/// The two quiet-session predicates (ADR 2026-11.a25p), ``sparedByFanOut(_:)`` and ``owesAnswerOnAccept(_:)``. They differ on
/// purpose, and must never be unified. ``quietToward(_:accepts:)`` is the first with the peer's acceptance beside it.
internal enum QuietSession {
    /// Whether the sealed profile's fan-out spares `session` while its peer's DM is not accepted: we are its responder and
    /// have never sealed anything on it, under any root (`!weAreInitiator && sendEpoch == 0`, Android's `exports` filter,
    /// `RatchetSessions.kt:1099`). A responder session is confirmed from the moment it opens, so without this the next heal
    /// would seal our profile to a stranger whose intro we opened, answering it without the user's consent (knit-next
    /// #290). `sendEpoch` is monotone across a re-root, so a peer we have already sealed to stays served after it resets;
    /// a test on the current root alone would go quiet there, and since the answer gate holds every answer, nothing we
    /// send would ever end it.
    static func sparedByFanOut(_ session: RatchetEngine.SessionState) -> Bool {
        !session.weAreInitiator && session.sendEpoch == 0
    }

    /// Whether a seal of our own unprompted ctls (a delivery tick, a seed's ack, a key request) refuses `session`: it is a
    /// quiet responder by ``sparedByFanOut(_:)``'s test, and `accepts`, the acceptance half of the answer gate
    /// (``MeshEngine/mayAnswer(_:)``), says no (the `quiet-ticks` contract §1; knit-ios #66, knit-next #377). Such a seal
    /// would confirm the peer's session and end our quiet, so the answer gate would pass with no act of the user's. `accepts`
    /// is asked only of a quiet session. No session at all is not quiet: a seal there starts one as initiator, as before.
    /// `sendEpoch` only rises, so a stale acceptance read costs at most one tick in the clear that could have been sealed.
    static func quietToward(_ session: RatchetEngine.SessionState?, accepts: () -> Bool) -> Bool {
        guard let session, sparedByFanOut(session) else {
            return false
        }
        return !accepts()
    }

    /// Whether the user's accept owes `session` our sealed profile as its answer: we are its responder and have sealed
    /// nothing under its current root (`!weAreInitiator && sendChainKey == nil`; the chain is nulled exactly where a
    /// re-root leaves it, `RatchetEngine`'s replacement, race loss and reclaim, and set only by a new send epoch). Wider
    /// than ``sparedByFanOut(_:)`` on purpose: the user has just accepted the peer, so an answer on any such session is
    /// wanted, one re-rooted after earlier sends included.
    static func owesAnswerOnAccept(_ session: RatchetEngine.SessionState) -> Bool {
        !session.weAreInitiator && session.sendChainKey == nil
    }

    /// Whether the init `session` is anchored on may be kept in the identity's item (ADR 2026-10.wcex, amended by ADR
    /// 2026-11.a25p): only once the session is no quiet responder, the negation of ``owesAnswerOnAccept(_:)``, so the two
    /// never drift apart. A quiet responder has sealed nothing the peer could hold under the init, so a reinstall that lost
    /// it rebuilds the session fresh from the peer's next copy, where a kept init would read that copy as a lost session's
    /// and deadlock a race the peer wins. Never `sendChainKey != nil` alone: a reclaim makes us the initiator with no chain
    /// and keeps the lost race's init as the anchor, which must be kept.
    static func keepsAnchor(_ session: RatchetEngine.SessionState) -> Bool {
        !owesAnswerOnAccept(session)
    }

    /// The anchor a seal that left `sealed` from `held` makes kept: `sealed`'s, when the seal ended `held`'s quiet, and
    /// `nil` otherwise, a session already kept, or none held.
    static func anchorKept(by sealed: RatchetEngine.SessionState, over held: RatchetEngine.SessionState?) -> [UInt8]? {
        guard let held, !keepsAnchor(held), keepsAnchor(sealed) else {
            return nil
        }
        return sealed.peerInitEphPub
    }
}

/// The session held with one peer, read in a unit of its own (``RatchetSessions/heldSession(of:)``).
internal enum HeldSession {
    /// None is held.
    case absent
    /// This one is.
    case held(RatchetEngine.SessionState)
}

extension RatchetSessions {
    /// The session held with `peer`, read in a unit of its own, for a decision: `nil` when a store failed or a caller's unit
    /// is open, which the caller reads as "decide nothing" (``session(of:)`` reads a failure as none).
    func heldSession(of peer: NodeId) -> HeldSession? {
        let unit = transactor.atomically { () -> HeldSession? in
            store.session(peer).map { .held(RatchetRecords.session($0)) } ?? .absent
        }
        guard case .committed(let held) = unit else {
            return nil
        }
        return held
    }

    /// The target set of the sealed profile's fan-out, read in a unit of its own: every confirmed session but the quiet
    /// responders (``QuietSession/sparedByFanOut(_:)``) whose peer `isAccepted` does not answer, the filter Android's
    /// `exportedRoots` keeps since ADR 2026-11.a25p. `isAccepted` reads the engine's stores in the same unit, so a store
    /// that fails fails it, and `nil` sends nothing. `nil` too inside a caller's unit.
    func fanOutPeers(isAccepted: (NodeId) -> Bool) -> [NodeId]? {
        let unit = transactor.atomically { () -> [NodeId]? in
            store.sessionPeerIds().filter { peer in
                guard let session = store.session(peer).map(RatchetRecords.session), session.confirmed else {
                    return false
                }
                return !QuietSession.sparedByFanOut(session) || isAccepted(peer)
            }
        }
        guard case .committed(let peers) = unit else {
            return nil
        }
        return peers
    }
}
