import KnitCrypto
import KnitWire

/// The owed reset a locked peer's classical remnant draws (the `pqxdh` contract, §8, revisions 22, 25 and 28, F4). The engine
/// reads such a frame read-only, through F4's follow-up read or the race remnant's (`OpenDelta.readClassicalRemnant`), so
/// it is never counted as a refusal, and if the flagged opener of the peer's classical reset never reached us, nothing
/// else starts our v4 reset: the peer's direction would stay dark for hours. So the read makes our own v4 `UNREADABLE` reset
/// owed, uncounted, through the refusal's own reset path, with its floors. The peer adopts it over its pending classical init
/// by the kind rule, and its `CTL_SESSION_RESET` makes the peer re-seal its day under the post-quantum root. Revision 22's
/// ask, a `CTL_SESSION_RESET` sealed under our post-quantum root, could not: a peer that wiped its state cannot open it, and
/// one that can re-seals classically, which F4 then reads uncounted again (revision 28).
extension MeshEngine {
    /// Makes our v4 reset owed after `open`, if it is: a signed first verdict read as a classical remnant from a locked peer,
    /// while the session held is post-quantum and confirmed and the remnant's init is newer than it, on the clock
    /// `establishedAt` is on, at most once per init ephemeral and once per peer per ``RemnantResets/floorMilliseconds``.
    /// After the open's unit committed. The reset then goes as a counted refusal's does, uncounted
    /// (``sendOwedDowngradeReset(to:frame:remnant:counts:now:)``), or stays owed for the pin and the heal. An unsigned frame raises
    /// nothing: the v3 door admits a classical init unsigned, and only a signed one is evidence (knit-next ADR 059).
    func oweResetAfterRemnant(_ delta: RatchetEngine.OpenDelta?, _ open: DirectOpen) {
        guard open.route.signed, open.route.origin == .firstVerdict, let delta, delta.readClassicalRemnant,
            let initial = open.header.initial, initial.pq == nil
        else {
            return
        }
        // Compared raw: as the root's responder, `establishedAt` is the peer's own stamp, and a clamp to our clock would
        // drop a peer whose clock runs ahead below it (revision 31). Stored clamped past the session held, as signed times
        // are elsewhere, so a forged far-future stamp still lets the entry settle once the root moves.
        guard Self.remnantPostdates(delta.session, initAt: initial.at) else {
            return
        }
        let bound = max(clock.wallMilliseconds(), delta.session.establishedAt) &+ WireProtocol.maxFutureSkewMilliseconds
        let initAt = min(initial.at, bound)
        let monotonic = clock.monotonicMilliseconds()
        // A newer remnant keeps a reset already owed alive: its day runs from the newest (revision 29).
        postQuantumState.remnantResets.refresh(open.sender, initAt: initAt, now: monotonic)
        guard postQuantumState.remnantResets.mayRaise(open.sender, eph: initial.eph, now: monotonic),
            readProfileLock(of: open.sender) == .locked
        else {
            return
        }
        postQuantumState.remnantResets.raised(open.sender, eph: initial.eph, now: monotonic)
        log.log(.info, "mesh owes \(open.sender) a post-quantum reset: we read a classical remnant of theirs (\(open.envelope.id))")
        // A re-raise keeps the entry's declines, so a decline now backs off from the count reached, but its first run goes at
        // once, never deferred to the previous retry time (revisions 31 and 32, Android's `PqOwedResets`).
        let held = postQuantumState.remnantResets.owed(open.sender)
        // The stamp is raised, never lowered (revision 37): over a remnant's entry, the larger of the one held, which the
        // refresh above raised, and this remnant's; a refusal's entry holds no init stamp to keep. The signed time is
        // clamped to our clock plus the skew bound, as a refusal's is, so a far-future remnant cannot keep a later refusal
        // from taking the entry over.
        let owed = OwedRemnantReset(
            frameId: open.envelope.id,
            sentAt: min(open.envelope.sentAt, clock.wallMilliseconds() &+ WireProtocol.maxFutureSkewMilliseconds),
            initAt: held.map { $0.remnant ? max(initAt, $0.initAt) : initAt } ?? initAt,
            owedAt: monotonic,
            declines: held?.declines ?? 0,
            retryAt: 0
        )
        attempt(owed, toward: open.sender, now: monotonic, counts: false)
    }

    /// Our v4 reset for a counted refusal of `envelope` from `sender`, past its evidence gate, through the owed-downgrade path
    /// at once, and owed per sender whenever it does not go: not ready, inside our 6 h floor, declined by qerd, or past the
    /// roster's budget for a remnant (the `pqxdh` contract, §8, revision 37). A frame signed later than the one owed takes
    /// the entry over and restarts its day; one signed no later keeps it and its day, so a fork replaying old frames cannot
    /// hold an entry past it. The declines carry over either way (Android's `PqOwedResets.owe`). The signed time is stored
    /// clamped to our clock plus the skew bound, so a stamp far ahead cannot hold the entry.
    func oweResetAfterRefusal(from sender: NodeId, envelope: RelayEnvelope, now: Int64) {
        let monotonic = clock.monotonicMilliseconds()
        let signedAt = min(envelope.sentAt, now &+ WireProtocol.maxFutureSkewMilliseconds)
        let held = postQuantumState.remnantResets.owed(sender)
        var owed: OwedRemnantReset
        if let held, held.frameId == envelope.id || signedAt <= held.sentAt {
            owed = held
        } else {
            owed = OwedRemnantReset(
                frameId: envelope.id, sentAt: signedAt, initAt: signedAt, owedAt: monotonic, declines: held?.declines ?? 0, retryAt: 0)
            owed.remnant = false
        }
        attempt(owed, toward: sender, now: monotonic, counts: true)
    }

    /// Tries again the reset a remnant made owed toward `peer` and that did not go: at its pin (`force`, whatever its
    /// back-off) and at every heal. It is settled with nothing sent when `peer` is no longer locked, past
    /// ``RemnantResets/ttlMilliseconds`` after its newest remnant (revision 29), and when the session held is no longer
    /// post-quantum and confirmed or the remnant no longer newer than it, by the clock rule alone (revision 33, withdrawing
    /// revision 32's root tag, which settled a debt the peer's own older v4 reset, landing late, still left owed).
    func retryOwedRemnantReset(of peer: NodeId, force: Bool) {
        guard let owed = postQuantumState.remnantResets.owed(peer) else {
            return
        }
        let monotonic = clock.monotonicMilliseconds()
        guard force || monotonic >= owed.retryAt else {
            return
        }
        guard readProfileLock(of: peer) == .locked, monotonic &- owed.owedAt < RemnantResets.ttlMilliseconds, stillCallsForReset(owed, peer)
        else {
            settleOwedReset(of: peer)
            log.log(.info, "mesh the reset owed \(peer) is settled: nothing calls for it any more")
            return
        }
        attempt(owed, toward: peer, now: monotonic, counts: false)
    }

    /// Whether `owed` still calls for a reset toward `peer`, its own gate run again: a remnant's while the session held is
    /// post-quantum, confirmed and older than the remnant's init (the clock rule alone, revision 33); a refusal's while its
    /// frame is still evidence against the session held, its era and our own unconfirmed v4 init judged again (revision 37).
    /// A session read that fails keeps a refusal's debt, which the reset's own unit then answers.
    private func stillCallsForReset(_ owed: OwedRemnantReset, _ peer: NodeId) -> Bool {
        guard owed.remnant else {
            let evidence = ratchet.downgradeEvidence(from: peer, sentAt: owed.sentAt, now: clock.wallMilliseconds())
            return evidence != .preEra && evidence != .meetsOwnInit
        }
        guard let session = ratchet.session(of: peer), Self.remnantPostdates(session, initAt: owed.initAt) else {
            return false
        }
        return true
    }

    /// `peer`'s owed downgrade reset is settled, and the one-off want for its `pqkeys` that lived with it ends (the `pqxdh`
    /// contract, §5, revision 42).
    func settleOwedReset(of peer: NodeId) {
        postQuantumState.remnantResets.settle(peer)
        keyExchange.pqWants.dropRefusedInitWant(of: peer)
    }

    /// The heal's pass over every owed downgrade reset, a remnant's or a refusal's.
    func retryOwedRemnantResets() {
        for peer in postQuantumState.remnantResets.owedPeers {
            retryOwedRemnantReset(of: peer, force: false)
        }
    }

    /// One attempt at `owed` toward `peer` at `now` (monotonic): settled when sent, else kept, a decline backing off.
    private func attempt(_ owed: OwedRemnantReset, toward peer: NodeId, now: Int64, counts: Bool) {
        var next = owed
        let frame = (id: owed.frameId, sentAt: owed.sentAt)
        switch sendOwedDowngradeReset(to: peer, frame: frame, remnant: owed.remnant, counts: counts, now: clock.wallMilliseconds()) {
        case .sent:
            settleOwedReset(of: peer)
            return
        case .waiting:
            next.retryAt = now
        case .declined:
            next.declines += 1
            next.retryAt = RemnantResets.declineRetryAt(now, declines: next.declines)
        }
        // Read only now that it is owed, after the send's own reads: a full table keeps a direct contact's debt (revision 39).
        next.direct = isDirectContact(peer)
        // A debt evicted ends the one-off want that lived with it (revision 42; Android's `endOwed`).
        if let gone = postQuantumState.remnantResets.owe(peer, next) {
            keyExchange.pqWants.dropRefusedInitWant(of: gone)
        }
    }

    /// Whether a remnant whose init is stamped `initAt` still calls for a reset over `session`: post-quantum and confirmed,
    /// and the remnant newer than it (``remnantIsNewer(_:than:)``).
    static func remnantPostdates(_ session: RatchetEngine.SessionState, initAt: Int64) -> Bool {
        session.pq.postQuantum && session.confirmed && remnantIsNewer(initAt, than: session)
    }

    /// Whether a remnant's init stamped `initAt` is newer than `session`, the post-quantum root held (Q4): as that root's responder, its
    /// `establishedAt` is the peer's own `init.at`, so the peer's stamps compare as they are; as its initiator, it is our
    /// clock, so the peer's stamp gets the skew bound.
    static func remnantIsNewer(_ initAt: Int64, than session: RatchetEngine.SessionState) -> Bool {
        guard session.weAreInitiator else {
            return initAt > session.establishedAt
        }
        let (bound, overflow) = initAt.addingReportingOverflow(WireProtocol.maxFutureSkewMilliseconds)
        return overflow || bound > session.establishedAt
    }
}

/// The owed resets classical remnants raised, per peer (F4, revision 28): one per init ephemeral, and at most one per peer
/// per 6 h, on the monotonic clock. In memory, at most ``maxPeers`` peers, the one raised longest ago going first, and
/// ``maxEphemerals`` ephemerals each, the oldest going first. A restart forgets both, which costs at most one reset more,
/// within the reset's own floors.
internal struct RemnantResets: Sendable {
    /// The per-peer floor, 6 h, as the undecryptable floor's.
    static let floorMilliseconds: Int64 = 21_600_000
    /// The most peers held.
    static let maxPeers = 256
    /// The most ephemerals held per peer.
    static let maxEphemerals = 16

    private struct Raised: Sendable {
        var at: Int64
        var ephemerals: [[UInt8]]
    }

    private var raised: [NodeId: Raised] = [:]
    /// The resets raised that did not go yet, per peer, with the frame that raised each: at most ``maxPeers``.
    /// The resets raised that did not go yet, per peer: at most ``maxPeers``.
    private var owing: [NodeId: OwedRemnantReset] = [:]
    /// How long a reset stays owed, on the monotonic clock: a day, past which the peer's re-seal of its day brings nothing
    /// back (Android's `PqOwedResets.DEFAULT_TTL_MS`).
    static let ttlMilliseconds: Int64 = 86_400_000
    /// A decline's first back-off, doubling per decline up to the 6 h floor (Android's `declineRetryAt`).
    static let firstRetryMilliseconds: Int64 = 60_000
    /// Past this many doublings the back-off would only overflow the shift.
    static let maxRetryStep = 9

    /// When a reset declined for the `declines`th time (1 the first) may run again after `now`.
    static func declineRetryAt(_ now: Int64, declines: Int) -> Int64 {
        now &+ min(firstRetryMilliseconds << min(max(declines - 1, 0), maxRetryStep), floorMilliseconds)
    }

    /// The peers owed a reset that did not go, in node id order.
    var owedPeers: [NodeId] {
        owing.keys.sorted()
    }

    /// The peers owed a reset still inside its ``ttlMilliseconds`` at `now`, on the monotonic clock: those whose one-off want
    /// lives on (revision 42).
    func livePeers(now: Int64) -> Set<NodeId> {
        Set(owing.filter { now &- $0.value.owedAt < Self.ttlMilliseconds }.keys)
    }

    /// `peer`'s owed reset not yet sent, or `nil`.
    func owed(_ peer: NodeId) -> OwedRemnantReset? {
        owing[peer]
    }

    /// Keeps `peer`'s owed reset for a retry. At ``maxPeers`` peers the oldest debt of the lowest tier present, the new one
    /// included, goes (the `pqxdh` contract, §8, revisions 39 and 42): roster-only below direct, so a swarm of roster-only
    /// identities one hostile contact minted cannot push a contact's debt out, a new direct debt over a table of direct
    /// debts evicts the oldest, and a new roster-only debt over a table with none is dropped. Answers the peer whose debt
    /// went, the new one included, or `nil`.
    @discardableResult
    mutating func owe(_ peer: NodeId, _ owed: OwedRemnantReset) -> NodeId? {
        if owing[peer] == nil, owing.count >= Self.maxPeers {
            // The lowest tier present, the new debt included: roster-only below direct.
            let tier = owed.direct && !owing.values.contains { !$0.direct }
            let candidates = owing.filter { $0.value.direct == tier }
            guard let out = candidates.min(by: { ($0.value.owedAt, $0.key) < ($1.value.owedAt, $1.key) }) else {
                return peer
            }
            owing[out.key] = nil
            owing[peer] = owed
            return out.key
        }
        owing[peer] = owed
        return nil
    }

    /// A newer remnant from `peer`, its init stamped `initAt`, read at `now`: an owed reset's day runs from it, and its gate
    /// reads the newest init. Nothing when none is owed.
    mutating func refresh(_ peer: NodeId, initAt: Int64, now: Int64) {
        guard var held = owing[peer] else {
            return
        }
        held.owedAt = max(held.owedAt, now)
        held.initAt = max(held.initAt, initAt)
        owing[peer] = held
    }

    /// `peer`'s owed reset is settled.
    mutating func settle(_ peer: NodeId) {
        owing[peer] = nil
    }

    /// Whether a remnant with `eph` from `peer` may raise a reset at `now`.
    func mayRaise(_ peer: NodeId, eph: [UInt8], now: Int64) -> Bool {
        guard let held = raised[peer] else {
            return true
        }
        return !held.ephemerals.contains(eph) && now &- held.at >= Self.floorMilliseconds
    }

    /// Records the reset raised for `eph` from `peer` at `now`.
    mutating func raised(_ peer: NodeId, eph: [UInt8], now: Int64) {
        var held = raised[peer] ?? Raised(at: now, ephemerals: [])
        held.at = now
        held.ephemerals.append(eph)
        if held.ephemerals.count > Self.maxEphemerals {
            held.ephemerals.removeFirst(held.ephemerals.count - Self.maxEphemerals)
        }
        raised[peer] = held
        while raised.count > Self.maxPeers, let oldest = raised.min(by: { ($0.value.at, $0.key) < ($1.value.at, $1.key) }) {
            raised[oldest.key] = nil
        }
    }
}

/// One owed downgrade reset, a classical remnant's or a counted refusal's: the frame id and signed time, all the reset's
/// path reads of it; its newest init's stamp, which each retry checks against the session then held; when its newest
/// remnant was read and when it may run again, on the monotonic clock; and how often it was declined.
internal struct OwedRemnantReset: Sendable, Equatable {
    let frameId: String
    let sentAt: Int64
    var initAt: Int64
    var owedAt: Int64
    var declines: Int
    var retryAt: Int64
    /// Whether a classical remnant raised it (F4), else a counted refusal whose reset did not go (revision 37), whose frame's
    /// signed time its retries judge by and whose id they reopen.
    var remnant = true
    /// Whether its peer is a direct contact, which a full table keeps over a roster-only peer's debt (revision 39).
    var direct = true
}
