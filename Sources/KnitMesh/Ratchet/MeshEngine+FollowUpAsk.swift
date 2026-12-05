import KnitCrypto
import KnitStore
import KnitWire

/// The one-off ask a locked peer's refused classical follow-up draws (the `pqxdh` contract, §8, revisions 22 and 25, F4).
/// The engine reads such a follow-up read-only (``KnitCrypto/RatchetEngine/OpenDelta/readRefusedFollowUp``), so it is
/// never counted as a refusal. If the flagged opener of the peer's reset never reached us, nothing else starts our v4 reset,
/// and the peer's direction could stay dark until its drained root expires. So we ask again, as the re-ask does: a
/// `CTL_SESSION_RESET` sealed under our post-quantum root, confirmed sessions only, which the peer's ctl arm answers with its
/// re-seal and seed flush.
extension MeshEngine {
    /// Sends the ask `open` owes, if it does: a first verdict, read under a refused follow-up's root from a locked peer,
    /// while the session held is post-quantum and the follow-up's init is newer than it, on the clock `establishedAt` is
    /// on, at most once per init ephemeral and once per peer per ``FollowUpAsks/floorMilliseconds``. After the open's unit
    /// committed.
    func askAfterRefusedFollowUp(_ delta: RatchetEngine.OpenDelta?, _ open: DirectOpen) {
        guard open.route.origin == .firstVerdict, let delta, delta.readRefusedFollowUp, let initial = open.header.initial,
            delta.session.pq.postQuantum, Self.followUpIsNewer(initial, than: delta.session)
        else {
            return
        }
        let now = clock.monotonicMilliseconds()
        guard postQuantumState.followUpAsks.mayAsk(open.sender, eph: initial.eph, now: now),
            readProfileLock(of: open.sender) == .locked
        else {
            return
        }
        let ask = MessageContent(body: "", ctl: MessageContent.Control.sessionReset)
        let frame = ControlFrame(relay: true, sentAt: nil, attachmentHash: nil, gate: .confirmedOnly)
        let sealing = sealControl(ask, to: open.sender, in: frame) {
            RatchetOutbound.receiptPlan(to: stores.peers.peer(open.sender), ratchet: true)
        }
        guard case .sealed(let sealed) = sealing else {
            return
        }
        originateSealed(sealed)
        postQuantumState.followUpAsks.asked(open.sender, eph: initial.eph, now: now)
        log.log(.info, "mesh asked \(open.sender) for its re-seal: we read a follow-up of a classical reset we refused")
    }

    /// Whether `initial` is newer than `session`, the post-quantum root held (Q4): as that root's responder, its
    /// `establishedAt` is the peer's own `init.at`, so the peer's stamps compare as they are; as its initiator, it is our
    /// clock, so the peer's stamp gets the skew bound.
    static func followUpIsNewer(_ initial: RatchetInit, than session: RatchetEngine.SessionState) -> Bool {
        guard session.weAreInitiator else {
            return initial.at > session.establishedAt
        }
        let (bound, overflow) = initial.at.addingReportingOverflow(WireProtocol.maxFutureSkewMilliseconds)
        return overflow || bound > session.establishedAt
    }
}

/// The asks a refused follow-up drew, per peer (F4): one per init ephemeral, and at most one per peer per 6 h, on the
/// monotonic clock. In memory, at most ``maxPeers`` peers, the one asked longest ago going first, and ``maxEphemerals``
/// ephemerals each, the oldest going first. A restart forgets both, which costs at most one ask more.
internal struct FollowUpAsks: Sendable {
    /// The per-peer floor, 6 h, as the undecryptable floor's.
    static let floorMilliseconds: Int64 = 21_600_000
    /// The most peers held.
    static let maxPeers = 256
    /// The most ephemerals held per peer.
    static let maxEphemerals = 16

    private struct Asked: Sendable {
        var at: Int64
        var ephemerals: [[UInt8]]
    }

    private var asked: [NodeId: Asked] = [:]

    /// Whether an ask for `eph` toward `peer` may go at `now`.
    func mayAsk(_ peer: NodeId, eph: [UInt8], now: Int64) -> Bool {
        guard let held = asked[peer] else {
            return true
        }
        return !held.ephemerals.contains(eph) && now &- held.at >= Self.floorMilliseconds
    }

    /// Records the ask for `eph` toward `peer` at `now`.
    mutating func asked(_ peer: NodeId, eph: [UInt8], now: Int64) {
        var held = asked[peer] ?? Asked(at: now, ephemerals: [])
        held.at = now
        held.ephemerals.append(eph)
        if held.ephemerals.count > Self.maxEphemerals {
            held.ephemerals.removeFirst(held.ephemerals.count - Self.maxEphemerals)
        }
        asked[peer] = held
        while asked.count > Self.maxPeers, let oldest = asked.min(by: { ($0.value.at, $0.key) < ($1.value.at, $1.key) }) {
            asked[oldest.key] = nil
        }
    }
}
