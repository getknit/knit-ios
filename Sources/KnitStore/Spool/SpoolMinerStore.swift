import KnitSync
public import KnitWire

/// Whom one spend row charges, and how it is keyed at rest (schema `v31-spool-miner`): the engine, a relay by the number
/// the relay book gave it, or a peer by its node id. A relay's number is minted from a persisted counter and never reused
/// (`RelayBook`), so it keys a relay at rest without its address or token; a peer's id is its 16 raw bytes. Neither is
/// hashed: whoever holds the file can match them against the peers table and the relay book anyway.
public enum SpoolMinerShare: Sendable, Hashable, CustomStringConvertible {
    case engine
    case relay(Int)
    case peer(NodeId)

    /// The `share` column's codes, frozen with the schema.
    public static let engineCode: Int64 = 0
    public static let relayCode: Int64 = 1
    public static let peerCode: Int64 = 2
    /// A relay key's length: its number, big-endian.
    static let relayKeyBytes = MemoryLayout<Int64>.size

    /// The row's `share` column: 0 for the engine, 1 for a relay, 2 for a peer.
    public var code: Int64 {
        switch self {
        case .engine:
            Self.engineCode
        case .relay:
            Self.relayCode
        case .peer:
            Self.peerCode
        }
    }

    /// The row's `key` column: empty for the engine, the relay's number as 8 bytes big-endian, the peer's 16 raw bytes.
    public var key: [UInt8] {
        switch self {
        case .engine:
            []
        case .relay(let number):
            (0..<Self.relayKeyBytes).reversed().map { UInt8(truncatingIfNeeded: Int64(number) >> ($0 * UInt8.bitWidth)) }
        case .peer(let peer):
            peer.bytes
        }
    }

    /// The share a stored `code` and `key` name, or `nil` for a row no build writes: an unknown code, or a key of the wrong
    /// length for its code.
    public init?(code: Int64, key: [UInt8]) {
        switch code {
        case Self.engineCode where key.isEmpty:
            self = .engine
        case Self.relayCode where key.count == Self.relayKeyBytes:
            self = .relay(Int(truncatingIfNeeded: key.reduce(Int64(0)) { $0 << UInt8.bitWidth | Int64($1) }))
        case Self.peerCode:
            guard let peer = NodeId(bytes: key) else {
                return nil
            }
            self = .peer(peer)
        default:
            return nil
        }
    }

    /// The kind alone: never the relay's number or the peer's id.
    public var description: String {
        switch self {
        case .engine:
            "engine"
        case .relay:
            "relay"
        case .peer:
            "peer"
        }
    }
}

/// One stored hour of one share's spend, as the table holds it: the columns before any check, so a row no build writes
/// can be found and dropped (``SpoolMinerStore/dropSpend(code:key:hour:)``). `hour` counts wall-clock UTC hours since the
/// epoch. It shows its hour and spend alone, and mirrors nothing, since its key may be a peer's id.
public struct SpoolMinerSpendRow: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// The hours a charge counts in: its own and the 24 after it, the miner budget's window (`SpoolMinerBudget`). A row
    /// with `hour + windowHours <= now` has left it.
    public static let windowHours: Int64 = 25

    public let code: Int64
    public let key: [UInt8]
    public let hour: Int64
    public let spent: Int64

    public init(code: Int64, key: [UInt8], hour: Int64, spent: Int64) {
        self.code = code
        self.key = key
        self.hour = hour
        self.spent = spent
    }

    public var description: String { "spend: share \(code), hour \(hour), \(spent)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// What the miner learnt for one scope on one UTC day, as stored: the best stamp found and its bits, the fewest bits a
/// whole search came up empty at, and per bits the counter a stopped search reached. The columns before any check, as
/// ``SpoolMinerSpendRow``'s are. It shows its day and which parts it holds, and mirrors nothing, since its scope id is
/// derivable from a session root.
public struct SpoolMinerStampRow: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let scope: [UInt8]
    public let day: Int64
    /// The found stamp's counter and its leading zero bits, both or neither.
    public let counter: Int64?
    public let bits: Int64?
    public let exhaustedBits: Int64?
    /// The counter a stopped search reached, by the bits it searched at.
    public let reached: [Int64: Int64]

    public init(scope: [UInt8], day: Int64, counter: Int64?, bits: Int64?, exhaustedBits: Int64?, reached: [Int64: Int64]) {
        self.scope = scope
        self.day = day
        self.counter = counter
        self.bits = bits
        self.exhaustedBits = exhaustedBits
        self.reached = reached
    }

    public var description: String {
        "stamps: day \(day), found \(bits != nil), exhausted \(exhaustedBits != nil), \(reached.count) reached"
    }

    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The stamp miner's persistence (ADR 2026-11.adrq, G6a; this port's own guard, since Kotlin persists neither its search
/// budget nor its stamps, `ScopeSync.kt:1084`, `:3706-3723`, `:3878-3879`): the spend window's hourly rows, so a relaunch
/// or a crash loop cannot spend the day's CPU cap again, and the cache's entries, so a relaunch resumes rather than mines
/// again what it already holds.
///
/// Like every store here it is synchronous and never throws (ADR 2026-09.nyya). The miner reads it only inside a store unit
/// (``StoreTransactor``), where any error, a read's as much as a write's, fails the unit, so a broken database never reads
/// as an empty budget: a load that did not commit leaves the miner unloaded, and an unloaded miner starts no search.
///
/// Bounds, both kept on every write and every load:
/// - **Spend.** Per wall hour at most one engine row, one per relay charged and one per peer charged, for the 25 hours a
///   charge counts in: ``prune(wallHour:days:maxStamps:)`` deletes every row with `hour + 25 <= wallHour`, and
///   ``fold(intoHour:maxSpent:)`` folds a row dated past the clock into the current hour's, so every row is within 25 h of a real
///   now and a clock set back binds once.
/// - **Stamps.** Only days still reusable, at most `maxStamps` rows (the newest days kept), and per row at most one reached
///   counter per bits searched.
///
/// Every key is compared as bytes. What a prune, a drop or a forget deletes is zeroed in the next write of its page on the
/// database (`secure_delete`).
public protocol SpoolMinerStore: AnyObject, Sendable {
    /// Holds every spend row's spend to `1...maxSpent`, then folds every row dated after `wallHour` into its key's row at
    /// `wallHour`, adding their spend, and deletes them. The hold comes first, so no sum overflows whatever a file held.
    func fold(intoHour wallHour: Int64, maxSpent: Int64)

    /// Deletes every spend row with `hour + 25 <= wallHour`, every stamp row whose day is outside `days`, every stamp row past
    /// the newest `maxStamps` (by day, then scope), and every reached counter whose stamp row is gone.
    func prune(wallHour: Int64, days: ClosedRange<Int64>, maxStamps: Int)

    /// Every spend row, by share, key and hour.
    func spendRows() -> [SpoolMinerSpendRow]

    /// Every stamp row with its reached counters, newest day first, then by scope.
    func stampRows() -> [SpoolMinerStampRow]

    /// Deletes one spend row, as stored.
    func dropSpend(code: Int64, key: [UInt8], hour: Int64)

    /// Deletes one stamp row and its reached counters.
    func dropStamps(scope: [UInt8], day: Int64)

    /// Adds `amount` to `share`'s row at `wallHour`, or to its newest row when that is later: a charge never lands before
    /// the newest row for its key, as the budget's buckets never do.
    func charge(_ share: SpoolMinerShare, _ amount: Int64, wallHour: Int64)

    /// Takes `amount` back from `share`'s newest row, where its reservation landed, and deletes the row once it holds
    /// nothing.
    func refund(_ share: SpoolMinerShare, _ amount: Int64)

    /// Deletes every row of `share`: a blocked peer's.
    func forget(_ share: SpoolMinerShare)

    /// Merges `row` into its scope and day's: a found stamp replaces the stored one only with more bits, the exhausted bits
    /// keep the fewest, and each reached counter the furthest. A stored row never learns less.
    func record(_ row: SpoolMinerStampRow)

    /// Deletes one scope and day's row and its reached counters: the cache evicted it.
    func evict(scope: [UInt8], day: Int64)
}

/// A ``SpoolMinerStore`` in memory, for knit-peer, the tests and the demo, with the database's rules. Keys are their bytes.
/// It is ``Checkpointing``, so a ``MemoryTransactor`` over it undoes a unit's writes.
public final class MemorySpoolMinerStore: SpoolMinerStore {
    private struct SpendKey: Hashable {
        let code: Int64
        let key: [UInt8]
        let hour: Int64
    }

    private struct StampKey: Hashable {
        let scope: [UInt8]
        let day: Int64
    }

    private struct Held: Sendable {
        var spend: [SpendKey: Int64] = [:]
        var stamps: [StampKey: SpoolMinerStampRow] = [:]
    }

    private let held = Lock(Held())

    /// An empty store.
    public init() {
        // Nothing to set up.
    }

    /// Writes `row` as it is, unchecked: how a test plants what a broken file or another build could hold.
    public func plant(_ row: SpoolMinerSpendRow) {
        held.withLock { $0.spend[SpendKey(code: row.code, key: row.key, hour: row.hour)] = row.spent }
    }

    /// Writes `row` as it is, unchecked, replacing its scope and day's.
    public func plant(_ row: SpoolMinerStampRow) {
        held.withLock { $0.stamps[StampKey(scope: row.scope, day: row.day)] = row }
    }

    public func fold(intoHour wallHour: Int64, maxSpent: Int64) {
        held.withLock { held in
            held.spend = held.spend.mapValues { min(max($0, 1), max(maxSpent, 1)) }
            for (key, spent) in held.spend where key.hour > wallHour {
                held.spend[key] = nil
                let into = SpendKey(code: key.code, key: key.key, hour: wallHour)
                held.spend[into, default: 0] += spent
            }
        }
    }

    public func prune(wallHour: Int64, days: ClosedRange<Int64>, maxStamps: Int) {
        let (oldest, overflow) = wallHour.subtractingReportingOverflow(SpoolMinerSpendRow.windowHours)
        held.withLock { held in
            held.spend = held.spend.filter { overflow || $0.key.hour > oldest }
            held.stamps = held.stamps.filter { days.contains($0.key.day) }
            let kept = held.stamps.keys.sorted(by: Self.newestFirst).prefix(max(maxStamps, 0))
            held.stamps = held.stamps.filter { kept.contains($0.key) }
        }
    }

    public func spendRows() -> [SpoolMinerSpendRow] {
        held.withLock { held in
            held.spend.map { SpoolMinerSpendRow(code: $0.key.code, key: $0.key.key, hour: $0.key.hour, spent: $0.value) }
        }
        .sorted { lhs, rhs in
            if lhs.code != rhs.code {
                return lhs.code < rhs.code
            }
            if lhs.key != rhs.key {
                return lhs.key.lexicographicallyPrecedes(rhs.key)
            }
            return lhs.hour < rhs.hour
        }
    }

    public func stampRows() -> [SpoolMinerStampRow] {
        held.withLock { held in held.stamps.keys.sorted(by: Self.newestFirst).compactMap { held.stamps[$0] } }
    }

    public func dropSpend(code: Int64, key: [UInt8], hour: Int64) {
        held.withLock { $0.spend[SpendKey(code: code, key: key, hour: hour)] = nil }
    }

    public func dropStamps(scope: [UInt8], day: Int64) {
        held.withLock { $0.stamps[StampKey(scope: scope, day: day)] = nil }
    }

    public func charge(_ share: SpoolMinerShare, _ amount: Int64, wallHour: Int64) {
        held.withLock { held in
            let newest = Self.newest(share, in: held)
            let key = SpendKey(code: share.code, key: share.key, hour: max(wallHour, newest ?? wallHour))
            held.spend[key, default: 0] += amount
        }
    }

    public func refund(_ share: SpoolMinerShare, _ amount: Int64) {
        held.withLock { held in
            guard let newest = Self.newest(share, in: held) else {
                return
            }
            let key = SpendKey(code: share.code, key: share.key, hour: newest)
            if let spent = held.spend[key] {
                held.spend[key] = spent - amount > 0 ? spent - amount : nil
            }
        }
    }

    public func forget(_ share: SpoolMinerShare) {
        held.withLock { held in
            held.spend = held.spend.filter { $0.key.code != share.code || $0.key.key != share.key }
        }
    }

    public func record(_ row: SpoolMinerStampRow) {
        held.withLock { held in
            let key = StampKey(scope: row.scope, day: row.day)
            held.stamps[key] = Self.merged(held.stamps[key], row)
        }
    }

    public func evict(scope: [UInt8], day: Int64) {
        dropStamps(scope: scope, day: day)
    }

    private static func newestFirst(_ lhs: StampKey, _ rhs: StampKey) -> Bool {
        lhs.day != rhs.day ? lhs.day > rhs.day : lhs.scope.lexicographicallyPrecedes(rhs.scope)
    }

    private static func newest(_ share: SpoolMinerShare, in held: Held) -> Int64? {
        held.spend.keys.filter { $0.code == share.code && $0.key == share.key }.map(\.hour).max()
    }

    /// The database's upsert: more bits replace a found stamp, the fewest exhausted bits stay, the furthest counter per bits.
    private static func merged(_ stored: SpoolMinerStampRow?, _ row: SpoolMinerStampRow) -> SpoolMinerStampRow {
        guard let stored else {
            return row
        }
        let takesFound = row.bits.map { new in stored.bits.map { new > $0 } ?? true } ?? false
        let exhausted = [stored.exhaustedBits, row.exhaustedBits].compactMap(\.self).min()
        let reached = stored.reached.merging(row.reached) { max($0, $1) }
        return SpoolMinerStampRow(
            scope: row.scope,
            day: row.day,
            counter: takesFound ? row.counter : stored.counter,
            bits: takesFound ? row.bits : stored.bits,
            exhaustedBits: exhausted,
            reached: reached
        )
    }
}

extension MemorySpoolMinerStore: Checkpointing {
    /// Every row, together.
    public func checkpoint() -> StoreCheckpoint {
        let saved = held.withLock { $0 }
        return StoreCheckpoint { [self] in held.withLock { $0 = saved } }
    }
}
