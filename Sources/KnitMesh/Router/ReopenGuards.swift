public import KnitWire

/// The router's reopen guards (knit-next `SeenSet.kt:44-170` at `main`, `bfdbad276`; knit-next ADR 2026-10.dmgw's
/// 2026-11-18 amendment): one per DM id this node took, could not open, and let past its dedup for the sender's re-seal.
///
/// A reopened id stays unmarked until a copy of it opens (``settle(_:sender:now:)``) or ``guardMilliseconds`` pass.
/// Without it, a stale copy that landed between a reset's two re-seal passes would keep the id marked across the second.
/// While a guard stands the router delivers only its sender's own signed copies, each signature up to ``triesPerWindow``
/// times a window (``spendTry(_:signature:now:)``), and never marks or relays one.
///
/// Kotlin keeps the table inside its one seen set; this port has two (the radios' and the spool's, ADR 2026-11.adrq,
/// P4b1), so ``Router`` keeps one table for both and asks it before either set. Ids and senders compare by their bytes
/// (``ExactKey``, ADR 2026-09.jc2x), and a try is keyed on a signature's bytes, never on a `String`. Plain state on an
/// injected clock: every method takes `now`, in milliseconds on the monotonic clock.
public struct ReopenGuards: Sendable {
    /// How long a guard keeps its id unmarked when no copy opens (`REOPEN_GUARD_MS`, `SeenSet.kt:219`): two dedup windows
    /// and two minutes, so it outlasts the reset's second pass (``ResetReseal/secondPassMilliseconds`` after the first,
    /// which leaves up to a window after the failure) with a tick to spare. Past it the next copy is marked, fails, and
    /// arms the guard again: the path every id took before. 22 minutes.
    public static let guardMilliseconds: Int64 = 1_320_000
    /// Deliveries of one signature of a guarded id per window (`REOPEN_TRIES`, `SeenSet.kt:222`).
    public static let triesPerWindow = 3
    /// Signatures a guard counts tries for, the least recently tried evicted (`REOPEN_KEYS`, `SeenSet.kt:225`).
    public static let signaturesPerGuard = 8
    /// Guards kept (`REOPENED_MAX`, `SeenSet.kt:211`): sized for a restore's backlog, which custody bounds at 1,000 rows, so
    /// an honest restore's failures fit; past it, ``makeRoom(now:)``.
    public static let defaultCapacity = 1024

    /// One signature's tries inside its window.
    private struct Tries: Sendable {
        var firstAt: Int64
        var count = 1
        /// When it was last tried, as a sequence: the smallest is evicted first.
        var lastTried: Int
    }

    /// One reopen: when, by whose frame, whether a copy has opened since, and the tries per signature.
    private struct Guard: Sendable {
        let at: Int64
        let sender: ExactKey
        /// Its place in the table's insertion order: a re-arm after a lapse moves it to the newest end.
        let sequence: Int
        var settled = false
        var tries: [[UInt8]: Tries] = [:]
        var nextTry = 0

        func guards(now: Int64) -> Bool {
            !settled && now - at < ReopenGuards.guardMilliseconds
        }
    }

    private let window: Int64
    private let capacity: Int
    private var table: [ExactKey: Guard] = [:]
    private var nextSequence = 0

    /// A table of `capacity` guards whose once-per-id refusal and tries refill after `windowMilliseconds`: knit-next's sizes
    /// unless told otherwise. A lab fills a small table by hand.
    public init(capacity: Int = Self.defaultCapacity, windowMilliseconds: Int64 = SeenSet.defaultWindowMilliseconds) {
        self.capacity = max(1, capacity)
        window = windowMilliseconds
    }

    /// The entries held, settled and lapsed ones included until ``makeRoom(now:)`` drops them.
    public var count: Int { table.count }

    /// The sender of the live guard on `id`, by its bytes, or `nil`: none was set, the id has settled, or
    /// ``guardMilliseconds`` have passed since the reopen (`guardFor`, `SeenSet.kt:102-106`).
    public func sender(guarding id: String, now: Int64) -> ExactKey? {
        table[ExactKey(id)].flatMap { $0.guards(now: now) ? $0.sender : nil }
    }

    /// Whether a live guard on `id` names `sender`, by bytes.
    public func guards(_ id: String, sender: String, now: Int64) -> Bool {
        self.sender(guarding: id, now: now) == ExactKey(sender)
    }

    /// Arms a guard on `id` for `sender` (`reopen`, `SeenSet.kt:59-74`), once per id per window judged from the last
    /// reopen's time, settled since or not, so a peer re-serving an unopenable frame cannot buy a second. The caller has
    /// checked that a seen set holds the id inside its window (Kotlin's `seen[id] ?: return false`) and removes it from
    /// both once this answers `true`. A re-arm after a lapse moves the entry to the newest end; a new id first makes room.
    public mutating func reopen(_ id: String, sender: String, now: Int64) -> Bool {
        let key = ExactKey(id)
        if let before = table[key], now - before.at < window {
            return false
        }
        if table.removeValue(forKey: key) == nil, table.count >= capacity {
            makeRoom(now: now)
        }
        table[key] = Guard(at: now, sender: ExactKey(sender), sequence: nextSequence)
        nextSequence += 1
        return true
    }

    /// Spends one of ``triesPerWindow`` deliveries for the copy of `id` signed `signature`, checked and counted in one step
    /// (`spendTry`, `SeenSet.kt:115-130`). A signature's count refills a window after its first try, so a copy that can
    /// open later (a follow-up that rode ahead of its reset, a peek that raced a commit) is never refused for good, and a
    /// replayer is bounded to ``triesPerWindow`` opens per signature per window. At most ``signaturesPerGuard`` signatures are
    /// kept per id, the least recently tried evicted, a refused try counting as one: a new one always gets its try.
    /// `false` for an id with no live guard.
    public mutating func spendTry(_ id: String, signature: [UInt8], now: Int64) -> Bool {
        let key = ExactKey(id)
        guard var entry = table[key], entry.guards(now: now) else {
            return false
        }
        defer { table[key] = entry }
        let order = entry.nextTry
        entry.nextTry += 1
        guard var tries = entry.tries[signature] else {
            if entry.tries.count >= Self.signaturesPerGuard, let eldest = entry.tries.min(by: { $0.value.lastTried < $1.value.lastTried }) {
                entry.tries[eldest.key] = nil
            }
            entry.tries[signature] = Tries(firstAt: now, lastTried: order)
            return true
        }
        tries.lastTried = order
        defer { entry.tries[signature] = tries }
        if now - tries.firstAt >= window {
            tries = Tries(firstAt: now, lastTried: order)
            return true
        }
        guard tries.count < Self.triesPerWindow else {
            return false
        }
        tries.count += 1
        return true
    }

    /// A copy of `id` from `sender` opened (`settle`, `SeenSet.kt:137-146`): its guard ends, keeping its time, so a stale
    /// copy failing now still has its reopen refused inside the window. Answers whether a live guard naming `sender` ended,
    /// which is when the caller marks the id: a no-op for an id with no live guard, and for a guard another sender's frame
    /// set, since only the guarded sender's copy ends it.
    public mutating func settle(_ id: String, sender: String, now: Int64) -> Bool {
        let key = ExactKey(id)
        guard var entry = table[key], entry.guards(now: now), entry.sender == ExactKey(sender) else {
            return false
        }
        entry.settled = true
        table[key] = entry
        return true
    }

    /// Drops one entry from a full table (`makeRoom`, `SeenSet.kt:82-96`). One that no longer guards goes first, oldest
    /// first: a lapsed guard, or a settled one, whose id the settle marked. Only then a live one, and it is the newest guard
    /// of the sender holding the most, so one sender's run of reopens evicts its own and never another sender's guard. Ties
    /// go to the sender whose guard is newest. An evicted live guard leaves its id unmarked, and the next copy that fails
    /// reopens it afresh: no worse than before the guard.
    private mutating func makeRoom(now: Int64) {
        let byAge = table.sorted { $0.value.sequence < $1.value.sequence }
        if let spent = byAge.first(where: { !$0.value.guards(now: now) }) {
            table[spent.key] = nil
            return
        }
        var held: [ExactKey: Int] = [:]
        for entry in byAge {
            held[entry.value.sender, default: 0] += 1
        }
        let most = held.values.reduce(0, max)
        if let victim = byAge.last(where: { held[$0.value.sender] == most }) {
            table[victim.key] = nil
        }
    }
}

extension Router {
    /// What a door found of a copy under a reopen guard, which ``takeGuarded(_:_:now:)`` counts and, for a verified copy,
    /// spends a try on (`handleGuarded`, `MeshRouter.kt:187-218` at knit-next `main`).
    public enum GuardedCheck: Sendable, Equatable {
        /// Not the guarded sender's signed DM to us, or its signature did not verify: dropped, no try spent
        /// (`REOPENED_UNVERIFIED`).
        case unverified
        /// The store unit that reads the sender's key did not commit: dropped as unverified would be, no try spent and no
        /// key asked for, and counted apart, since the copy may be the one the guard waits for.
        case unread
        /// The guarded sender's signature, verified, by its bytes: delivered if a try is left.
        case verified(signature: [UInt8])
    }
}
