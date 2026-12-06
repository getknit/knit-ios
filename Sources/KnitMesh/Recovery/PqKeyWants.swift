import KnitCrypto
import KnitWire

/// The `pqkeys` frames we want, and whom each is asked of when (the `pqxdh` contract, §5, revisions 1, 6 and 8; ADR
/// 2026-12.w2fp, phase 2b). A table of its own, apart from ``KeyExchange``'s profile wants and wanters, so no number of
/// post-quantum wants can evict a profile want.
///
/// The engine raises a want (``want(_:atLeast:reason:now:)``) after a profile pins, at heal over the peers whose pinned
/// profile carries `CAP_PQ`, and at link-up, each time reading the pin columns alone (`PeerPostQuantum`), never whether a
/// frame is kept to serve, so the pool's eviction cannot start a want loop. Each raise refreshes the want's life. A want
/// ends when a frame at or above its version pins (``satisfied(_:version:)``), when nothing raised it for
/// ``expiryMilliseconds`` (``sweep(now:)``), or when none of its reasons holds any more (``prune(_:)``: a block, an
/// un-accept, a group left), never when it is asked or answered: a `keyreq` has no negative answer, and an answer can be
/// swallowed by the receiver's seen set for its ten minutes (ADR 2026-12.w2fp, 2a's amendment).
///
/// **When** (``plan(me:linked:kept:others:keepSet:now:)``): the first ask ``graceMilliseconds`` after the want was first raised,
/// so the `pqkeys` flood that came with the `pqv` has its time; then after a cooldown that starts at
/// ``cooldownMilliseconds`` and doubles at each ask to ``maxCooldownMilliseconds``, as Android's `PqAskPlanner` does, so a
/// want nobody can answer costs one small `keyreq` per 15 minutes, and one lands 10 to 30 minutes after a swallowed answer.
/// A raise naming a higher version starts the cooldown over; the heal's re-raise renews only the life (the 2b reviews).
///
/// **Who:**
/// - **the author, while it is linked,** the one certain holder;
/// - **one `CAP_PQ` neighbour more per ask** when the author is not linked, or once it has been asked
///   ``authorAloneAsks`` times and the want stands (revision 6: a stranger can drain the author's answer budget). Each ask
///   takes the next neighbour not yet asked in this cycle, those in our keep set first and a stranger only once they are
///   used up, each group in an order spread by (us, the author, the neighbour) so the askers around one holder do not all
///   pick it first; with every one asked, the cycle starts again. Never every neighbour at once (the blobs design pass).
///
/// "Carries `CAP_PQ`" is the neighbour's sticky `pqCapable`, never `capabilities & .pq`, and the caller reads it. A shipped
/// build ignores `pq` and answers nothing, so it is never a holder asked.
///
/// **Bounds.** Every key here is a peer of our own choosing (a keep-set peer, or a locked peer whose classical init we
/// refused), never an input a peer names: ``maxWants`` in all, and ``maxStrangerWants`` of them outside the keep set. A
/// full table refuses a new want, counted in ``refused``, and evicts none; the next heal raises it again. Each want
/// remembers at most ``maxAskedHolders`` neighbours asked. Times are on the monotonic clock.
///
/// Android derives its wants from the database at each pass and keeps only when each was seen and asked (`PqAskPlanner`,
/// `KeyExchange.kt:482-650` on knit-next's `feat/pqxdh` at `9a0d88d2f`): a 60 s grace, the same doubling cooldown, two
/// neighbours at a time from the second ask. The contract leaves the grace and the widening to each port.
internal struct PqKeyWants: Sendable {
    /// The most wants held at once.
    static let maxWants = 64
    /// The most wants held for peers outside the keep set: the refused classical init's (revision 8).
    static let maxStrangerWants = 16
    /// The shortest gap between two asks of one want (`REQUEST_COOLDOWN_MS`, as the profile wants').
    static let cooldownMilliseconds = KeyExchange.requestCooldownMilliseconds
    /// A want nothing raised again for this long is dropped (`MISSING_TTL_MS`, as the profile wants').
    static let expiryMilliseconds = KeyExchange.missingMilliseconds
    /// From a want's first raise to its first ask: one cooldown, the flood's time.
    static let graceMilliseconds = cooldownMilliseconds
    /// How many asks a linked author gets alone before the `CAP_PQ` neighbours join it (revision 6).
    static let authorAloneAsks = 2
    /// How old a held `pqkeys` frame may be, by its version, and still be ready (`PQ_PREKEY_MAX_AGE`, contract §7): 28
    /// days, four rotations of a prekey its author keeps for five. Past it, the next version is wanted.
    static let prekeyMaxAgeMilliseconds: Int64 = 2_419_200_000
    /// What each ask multiplies a want's cooldown by.
    static let backoffFactor: Int64 = 2
    /// The longest a want's cooldown grows to (`PqAskPlanner.MAX_COOLDOWN_MS`, Android's 15 minutes).
    static let maxCooldownMilliseconds: Int64 = 900_000
    /// The most neighbours one want remembers as asked in its cycle.
    static let maxAskedHolders = 32

    /// Why a want was raised.
    enum Reason: Sendable, Equatable {
        /// The peer is in the keep set and its pinned profile carries `CAP_PQ` (contract §5).
        case keepSet
        /// We refused a classical init from a locked peer we are not ready toward, stranger or not (revision 8): its KEM
        /// prekey may have left the stranger pool while its pin stayed. One want, under the same cap, cooldown and expiry.
        case refusedClassicalInit
    }

    /// What a raise did.
    enum Outcome: Sendable, Equatable {
        /// A new want.
        case added
        /// A want already held, its life renewed and its version raised to the larger.
        case refreshed
        /// The table, or its share for strangers, was full: nothing held.
        case refused
    }

    private struct Want: Sendable {
        let peer: NodeId
        var version: Int64
        /// Why it is held: it goes once none of these still holds (``prune(_:)``).
        var reasons: Set<Reason>
        /// The wait after the last ask before the next: ``cooldownMilliseconds``, doubled at each ask to
        /// ``maxCooldownMilliseconds``, and back to the first only when a raise names a higher version.
        var cooldown = PqKeyWants.cooldownMilliseconds
        /// When it was first raised: the grace runs from here.
        let firstWantedAt: Int64
        /// When it was last raised: its life runs from here.
        var wantedAt: Int64
        var askedAt: Int64?
        var authorAsks = 0
        /// The neighbours asked in this cycle, oldest first.
        var askedHolders: [NodeId] = []
    }

    /// Oldest first.
    private var wants: [Want] = []
    /// Raises refused because the table was full.
    private(set) var refused = 0

    /// An empty table.
    init() {
        // Nothing wanted.
    }

    /// The peers wanted, oldest first.
    var peers: [NodeId] { wants.map(\.peer) }

    /// The lowest version wanted of `peer`'s frame, or `nil` when none is wanted. Only the tests read it, and
    /// `check.sh analyze` lints Sources alone, so it is kept past `unused_declaration` (the `link-seal` precedent).
    func version(of peer: NodeId) -> Int64? { // swiftlint:disable:this unused_declaration
        wants.first { $0.peer == peer }?.version
    }

    /// Wants `peer`'s `pqkeys` frame at `version` or above, for `reason`, at `now`. A want already held is renewed: its
    /// version becomes the larger, and a keep-set raise makes it a keep-set want.
    @discardableResult
    mutating func want(_ peer: NodeId, atLeast version: Int64, reason: Reason, now: Int64) -> Outcome {
        if let index = wants.firstIndex(where: { $0.peer == peer }) {
            if version > wants[index].version {
                wants[index].version = version
                wants[index].cooldown = Self.cooldownMilliseconds
            }
            wants[index].wantedAt = now
            wants[index].reasons.insert(reason)
            return .refreshed
        }
        let strangers = wants.count { !$0.reasons.contains(.keepSet) }
        guard wants.count < Self.maxWants, reason == .keepSet || strangers < Self.maxStrangerWants else {
            refused += 1
            return .refused
        }
        wants.append(Want(peer: peer, version: version, reasons: [reason], firstWantedAt: now, wantedAt: now))
        return .added
    }

    /// `peer`'s frame at `version` pinned: a want at or below it ends. One above it, a newer `pqv` already pinned, stands.
    mutating func satisfied(_ peer: NodeId, version: Int64) {
        wants.removeAll { $0.peer == peer && $0.version <= version }
    }

    /// Keeps each want's reasons that `holds` still says hold for its peer, and drops a want left with none: a block drops
    /// every reason, an un-accept or a group left drops ``Reason/keepSet`` alone, so revision 8's refused-init want stands
    /// (the 2b reviews).
    mutating func prune(_ holds: (NodeId, Reason) -> Bool) {
        for index in wants.indices {
            let peer = wants[index].peer
            wants[index].reasons = wants[index].reasons.filter { holds(peer, $0) }
        }
        wants.removeAll { $0.reasons.isEmpty }
    }

    /// Drops the wants nothing raised for ``expiryMilliseconds``, and answers how many. A refused-init want whose peer is
    /// in `owed`, owed a downgrade reset, lives as long as that debt does, in place of the expiry (the `pqxdh` contract, §5,
    /// revision 42): ``Reason/refusedClassicalInit`` goes with the debt instead (``dropRefusedInitWant(of:)``).
    @discardableResult
    mutating func sweep(now: Int64, owed: Set<NodeId>) -> Int {
        let before = wants.count
        wants.removeAll { want in
            now - want.wantedAt > Self.expiryMilliseconds && !(want.reasons.contains(.refusedClassicalInit) && owed.contains(want.peer))
        }
        return before - wants.count
    }

    /// `peer`'s debt settled or expired: its refused-init reason goes, and the want with it unless another reason holds.
    mutating func dropRefusedInitWant(of peer: NodeId) {
        prune { wanted, reason in wanted != peer || reason != .refusedClassicalInit }
    }

    /// The asks due at `now`, by neighbour: each due want goes to its author when the author is in `linked`, and to the next
    /// holder (our linked neighbours whose pinned profile carries `CAP_PQ`) once the author is unlinked or has had its
    /// ``authorAloneAsks``: those of `kept`, in our keep set, first, and those of `others` only once every one of `kept`
    /// was asked in the cycle. `me` spreads the holders' order. Records each ask and doubles the want's cooldown. A want
    /// with nobody to ask is not asked, and is due again at the next pass. A want whose peer is outside `keepSet`, our keep
    /// set, is held but not asked (the `pqxdh` contract, §5, revision 37): asking names the peer to neighbours, and a peer
    /// outside the keep set is not locked, so no reset is owed to it. Asking resumes once it is back.
    mutating func plan( // swiftlint:disable:this function_parameter_count - the four sets an ask reads, and now
        me: NodeId, linked: Set<NodeId>, kept: [NodeId], others: [NodeId], keepSet: Set<NodeId>, now: Int64
    ) -> [NodeId: [PqWant]] {
        var asks: [NodeId: [PqWant]] = [:]
        for index in wants.indices where keepSet.contains(wants[index].peer) {
            var want = wants[index]
            guard now - want.firstWantedAt >= Self.graceMilliseconds, want.askedAt.map({ now - $0 >= want.cooldown }) ?? true else {
                continue
            }
            let authorLinked = linked.contains(want.peer)
            var targets: [NodeId] = authorLinked ? [want.peer] : []
            let widens = !authorLinked || want.authorAsks >= Self.authorAloneAsks
            if widens, let holder = Self.nextHolder(for: &want, me: me, kept: kept, others: others) {
                targets.append(holder)
            }
            guard !targets.isEmpty else {
                continue
            }
            if want.askedAt != nil {
                want.cooldown = min(want.cooldown * Self.backoffFactor, Self.maxCooldownMilliseconds)
            }
            want.askedAt = now
            if authorLinked {
                want.authorAsks += 1
            }
            wants[index] = want
            for target in targets {
                asks[target, default: []].append(PqWant(nodeId: want.peer.string, version: want.version))
            }
        }
        return asks
    }

    /// The next holder `want` has not asked in its cycle, other than its author: `kept` in the spread order, then `others`
    /// in theirs, recorded as asked; the cycle starts again once every one was. `nil` when there is none.
    private static func nextHolder(for want: inout Want, me: NodeId, kept: [NodeId], others: [NodeId]) -> NodeId? {
        let author = want.peer
        let order = { (holders: [NodeId]) in
            holders.filter { $0 != author }.sorted { lhs, rhs in
                let left = spread(me, author, lhs)
                let right = spread(me, author, rhs)
                return left != right ? left < right : lhs < rhs
            }
        }
        let candidates = order(kept) + order(others.filter { !kept.contains($0) })
        guard !candidates.isEmpty else {
            return nil
        }
        var fresh = candidates.filter { !want.askedHolders.contains($0) }
        if fresh.isEmpty {
            want.askedHolders.removeAll()
            fresh = candidates
        }
        let holder = fresh[0]
        want.askedHolders.append(holder)
        if want.askedHolders.count > maxAskedHolders {
            want.askedHolders.removeFirst()
        }
        return holder
    }

    /// FNV-1a-64 over `me/author/holder`: an order every asker computes alike for itself and differently from the others.
    private static func spread(_ me: NodeId, _ author: NodeId, _ holder: NodeId) -> UInt64 {
        ScopeCrypto.fnv64(Array("\(me.string)/\(author.string)/\(holder.string)".utf8))
    }
}
