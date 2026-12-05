import KnitWire

/// The pace of this phone's at-once post-quantum re-roots (the `pqxdh` contract, §9, revisions 1 and 7): the smaller node id
/// re-roots an active classical session toward an accepted peer as soon as it is ready, and an app update makes that every
/// eligible session at once. Each re-root is a flooded, custodied 1.6 kB init under our id, so at most ``maxInFlight`` wait
/// for their answer at a time and at most ``maxPerHour`` start in any hour, or an update, or a Sybil swarm the user
/// accepted, would burn this phone's custody quota of 200 frames per sender. The re-root at the next seal is never paced:
/// a DM the user sends pays for its own frame.
///
/// A slot frees on the first of: the session confirms, its root moves another way (``settle(now:stillPending:)``), or
/// ``slotMilliseconds`` pass. Pure and in memory, on the monotonic clock: a restart frees every slot, which costs at most one
/// more window's worth of re-roots, never a stuck one. Android's `PqReRootPacer` keeps the same numbers.
internal struct PqRootPacer {
    /// At-once re-roots waiting for an answer at one time.
    static let maxInFlight = 4
    /// At-once re-roots started in any hour.
    static let maxPerHour = 30
    /// When a re-root's slot frees without an answer (revision 7).
    static let slotMilliseconds: Int64 = 900_000
    static let hourMilliseconds: Int64 = 3_600_000

    private struct Slot {
        let at: Int64
        var rootTag: Int64?
    }

    private var inFlight: [NodeId: Slot] = [:]
    /// Start times inside the last hour, oldest first.
    private var starts: [Int64] = []

    /// How many re-roots wait for their answer now. Only the tests read it, and `check.sh analyze` lints Sources alone, so it
    /// is kept past `unused_declaration` (the `link-seal` precedent).
    var inFlightCount: Int { inFlight.count } // swiftlint:disable:this unused_declaration

    /// Reserves a slot for `peer` at `now`, or `false`: one is already in flight for it, ``maxInFlight`` are, or
    /// ``maxPerHour`` started in the last hour. A reservation that sealed nothing goes back with ``cancel(_:)``.
    mutating func tryStart(_ peer: NodeId, now: Int64) -> Bool {
        expire(now: now)
        guard inFlight[peer] == nil, inFlight.count < Self.maxInFlight, starts.count < Self.maxPerHour else {
            return false
        }
        inFlight[peer] = Slot(at: now)
        starts.append(now)
        return true
    }

    /// The reservation's re-root went out, leaving the session on the root `rootTag` names.
    mutating func started(_ peer: NodeId, rootTag: Int64?) {
        inFlight[peer]?.rootTag = rootTag
    }

    /// The reservation sealed nothing: the slot and its hourly count go back.
    mutating func cancel(_ peer: NodeId) {
        guard let slot = inFlight.removeValue(forKey: peer), let index = starts.lastIndex(of: slot.at) else {
            return
        }
        starts.remove(at: index)
    }

    /// Frees every slot whose re-root no longer waits, `stillPending` false (the session confirmed, or its root moved), and
    /// every one older than ``slotMilliseconds``.
    mutating func settle(now: Int64, stillPending: (NodeId, Int64?) -> Bool) {
        for (peer, slot) in inFlight where !stillPending(peer, slot.rootTag) {
            inFlight[peer] = nil
        }
        expire(now: now)
    }

    private mutating func expire(now: Int64) {
        inFlight = inFlight.filter { now &- $0.value.at < Self.slotMilliseconds }
        starts.removeAll { now &- $0 >= Self.hourMilliseconds }
    }
}

/// The one budget the threshold-one resets toward peers in the keep set only through a group roster share (the `pqxdh`
/// contract, §8, revision 16, the security finding): 4 in any hour, on the monotonic clock, in memory. A direct contact never
/// draws on it.
internal struct PqRosterResetBudget {
    /// Resets toward roster-only peers in any hour.
    static let perHour = 4

    private var sent: [Int64] = []

    /// Whether one more may go at `now`.
    mutating func available(now: Int64) -> Bool {
        sent.removeAll { now &- $0 >= PqRootPacer.hourMilliseconds }
        return sent.count < Self.perHour
    }

    /// One went at `now`.
    mutating func take(now: Int64) {
        sent.append(now)
    }
}
