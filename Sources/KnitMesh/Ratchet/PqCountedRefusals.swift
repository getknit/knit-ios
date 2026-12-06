import KnitWire

/// The signed frames whose downgrade refusal ``PostQuantumCounts/pqDowngradeRefused`` counted, per sender and frame id (the
/// `pqxdh` contract, §10, revisions 16 and 37): each counts once, however many copies arrive, since how many do depends on
/// the paths, not the peer. A frame first seen re-served, from the spool, or a v1 from before the pin still counts once.
/// Kept per sender, since the author chose the id: at most ``perSender`` ids each, the oldest going first, so one locked
/// fork's flood evicts only its own; and at most ``maxSenders`` senders, the least recently refused going first (Android's
/// `PqRefusedFrames`, `REFUSED_FRAME_SENDERS` and `REFUSED_FRAMES_PER_SENDER`). In memory: a restart may count one copy
/// again. Ids compare by their bytes (ADR 2026-09.jc2x).
internal struct PqCountedRefusals: Sendable {
    /// The most senders remembered.
    static let maxSenders = 64
    /// The most frame ids remembered per sender.
    static let perSender = 32

    /// Senders, the least recently refused first, each with its ids, oldest first.
    private var senders: [(sender: NodeId, ids: [ExactKey])] = []

    /// Whether `id` from `sender` is counted now, the first time it is refused here; remembers it either way.
    mutating func first(_ sender: NodeId, id: String) -> Bool {
        let key = ExactKey(id)
        var ids = senders.firstIndex { $0.sender == sender }.map { senders.remove(at: $0).ids } ?? []
        let fresh = !ids.contains(key)
        if fresh {
            ids.append(key)
            if ids.count > Self.perSender {
                ids.removeFirst(ids.count - Self.perSender)
            }
        }
        senders.append((sender: sender, ids: ids))
        if senders.count > Self.maxSenders {
            senders.removeFirst(senders.count - Self.maxSenders)
        }
        return fresh
    }
}
