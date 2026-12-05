import KnitCrypto
import KnitStore
import KnitWire

/// The ✓✓ that rode an abandoned classical init of ours, re-sent under the root held now (the `pqxdh` contract, §9,
/// revision 22, F2; Android's uncommitted `InboundPipeline.reAckAbandonedEra`). A tick for a DM we read while our own
/// classical init was pending rides that init, a locked peer refuses it unread as a downgrade, and once we abandon the init
/// (a race lost by kind, a race over our own pending classical reset, or our own re-root over it) nothing of the peer's
/// re-sends it: its DM would stay unacked for good.
///
/// **Which.** The ledger's entries filed under the abandoned init's root tag, within its 24 h
/// (``DmReAckLedger/sealedUnder(author:rootTag:now:)``), chosen by root, never by time. They are held again and the
/// held-tick flush (``flushHeldTicks(for:)``) seals them as one answer per chunk under the root held now, or holds them until
/// the peer answers ours. The seal and the ledger's record run in one actor turn, so no root can move between them, and
/// Kotlin's `reHoldIfRootMoved` has nothing to close here.
///
/// **Quiet (#377).** Toward a peer we are quiet toward (``QuietSession/quietToward(_:accepts:)``), a sealed ✓✓ would answer
/// its init with no act of the user's, and the held-tick flush seals as an answer, which has no quiet gate. So the ids wait
/// apart (``QuietReAcks``) until the user accepts the peer or a session held stops being quiet, never at the peer's next
/// DM alone. Unreachable today, since `sendEpoch` only rises and our own init sealed, but guarded.
extension MeshEngine {
    /// Re-sends the ✓✓ filed under `rootTag`, the root of our own classical init toward `peer` that was just abandoned, under
    /// the root held now. After the unit that abandoned it committed, never inside one, where the flush's seal would join.
    /// Nothing when no session is held, or the root held is still that one.
    func reAckAbandonedEra(of peer: NodeId, abandoning rootTag: Int64) {
        guard let current = ratchet.rootTag(of: peer), current != rootTag else {
            return
        }
        let now = clock.wallMilliseconds()
        let ids = reAcks.sealedUnder(author: peer.string, rootTag: rootTag, now: now)
        guard !ids.isEmpty else {
            return
        }
        guard !quietTowardNow(peer) else {
            presentation.quietReAcks.hold(ids, for: peer, now: now)
            log.log(.info, "mesh holding \(ids.count) ✓✓ of \(peer)'s DMs that rode our abandoned init: we are quiet toward them")
            return
        }
        log.log(.info, "mesh re-acking \(ids.count) of \(peer)'s DMs whose ✓✓ rode an init of ours now abandoned")
        presentation.heldTicks.hold(ids, for: peer)
        flushHeldTicks(for: peer)
    }

    /// Moves `peer`'s ✓✓ held apart while we were quiet toward them into the ordinary hold and flushes it, once we no longer
    /// are: the user accepted them (`accepted`, ``onAccepted(_:)``), or we hold a session with them that is no quiet
    /// responder. No session held is not enough: a forgotten row's next init would make us quiet again, and the ids keep
    /// apart until they age out.
    func releaseQuietReAcks(of peer: NodeId, accepted: Bool) {
        guard presentation.quietReAcks.holds(peer) else {
            return
        }
        guard accepted || (ratchet.rootTag(of: peer) != nil && !quietTowardNow(peer)) else {
            return
        }
        let ids = presentation.quietReAcks.take(for: peer, now: clock.wallMilliseconds())
        guard !ids.isEmpty else {
            return
        }
        presentation.heldTicks.hold(ids, for: peer)
        flushHeldTicks(for: peer)
    }

    /// The heal's pass over the ✓✓ held apart: aged out at the ledger's TTL, and released for every author we are no longer
    /// quiet toward.
    func releaseAllQuietReAcks() {
        presentation.quietReAcks.expire(now: clock.wallMilliseconds())
        for peer in presentation.quietReAcks.authors {
            releaseQuietReAcks(of: peer, accepted: false)
        }
    }

    /// Whether we are quiet toward `peer` now, its session and acceptance read in one unit. A unit that failed reads as
    /// quiet, the safe side: the ids wait apart, never sealed.
    private func quietTowardNow(_ peer: NodeId) -> Bool {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in
            let held = stores.ratchet.session(peer).map(RatchetRecords.session)
            return QuietSession.quietToward(held) { acceptsUnprompted(peer) }
        }
        guard case .committed(let quiet) = read else {
            return true
        }
        return quiet
    }
}

/// The ✓✓ of an abandoned init held apart per author while we are quiet toward them (the `pqxdh` contract, §9, revision 22,
/// F2; #377): never flushed by the heal, released by an accept or the quiet's end, dropped by a block, and aged out at the
/// re-ack ledger's TTL after the newest hold. In memory, as the ordinary hold is. At most ``HeldTicks/maxPerAuthor`` ids per
/// author, the oldest going first, and at most ``maxAuthors`` authors, the one held longest going first.
internal struct QuietReAcks: Sendable {
    /// The most authors held at once: a bound of this port's own.
    static let maxAuthors = 256

    private struct Held: Sendable {
        var ids: [String]
        var heldAt: Int64
    }

    private var held: [NodeId: Held] = [:]
    /// How long after its newest hold an author's ids age out: the re-ack ledger's, custody's TTL.
    private let ttlMilliseconds: Int64

    /// A hold apart aged out at the re-ack ledger's TTL.
    init() {
        self.init(ttlMilliseconds: DmReAckLedger().ttlMilliseconds)
    }

    /// A hold apart aged out `ttlMilliseconds` after an author's newest hold: for a test.
    init(ttlMilliseconds: Int64) {
        self.ttlMilliseconds = ttlMilliseconds
    }

    /// The authors with ids held, in node id order.
    var authors: [NodeId] {
        held.keys.sorted()
    }

    /// Whether `author` has ids held.
    func holds(_ author: NodeId) -> Bool {
        held[author] != nil
    }

    /// Holds `ids` for `author` at `now`, after any already held, an id held already keeping its place.
    mutating func hold(_ ids: [String], for author: NodeId, now: Int64) {
        var entry = held[author] ?? Held(ids: [], heldAt: now)
        for id in ids where !entry.ids.contains(where: { ExactKey($0) == ExactKey(id) }) {
            entry.ids.append(id)
        }
        if entry.ids.count > HeldTicks.maxPerAuthor {
            entry.ids.removeFirst(entry.ids.count - HeldTicks.maxPerAuthor)
        }
        entry.heldAt = now
        held[author] = entry
        while held.count > Self.maxAuthors, let oldest = held.min(by: { ($0.value.heldAt, $0.key) < ($1.value.heldAt, $1.key) }) {
            held[oldest.key] = nil
        }
    }

    /// Takes `author`'s ids, oldest first, leaving none: empty when they aged out by `now`.
    mutating func take(for author: NodeId, now: Int64) -> [String] {
        expire(now: now)
        return held.removeValue(forKey: author)?.ids ?? []
    }

    /// Drops `author`'s ids: a block.
    mutating func drop(_ author: NodeId) {
        held[author] = nil
    }

    /// Drops every author whose newest hold is past the TTL at `now`, or dated ahead of it, a clock stepped back.
    mutating func expire(now: Int64) {
        held = held.filter { _, entry in
            let (age, overflow) = now.subtractingReportingOverflow(entry.heldAt)
            return !overflow && age >= 0 && age < ttlMilliseconds
        }
    }
}
