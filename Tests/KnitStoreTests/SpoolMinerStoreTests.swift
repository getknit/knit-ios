import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// The spool stamp miner's store over every store kind (ADR 2026-11.adrq, G6a; this port's own, with no Kotlin counterpart):
/// a charge never lands before its key's newest hour, a row dated past the clock folds into now, the prune keeps both bounds,
/// a stamp row never learns less, a refund and a forget delete what they empty, keys are their bytes, and a unit that is
/// undone takes every write along.
@Suite struct SpoolMinerStoreTests {
    static let kinds = RepositoryKind.allCases
    static let hour: Int64 = 490_000
    static let day: Int64 = 20_000
    static let days = day...(day + 1)
    static let peer = fixtureNodeId(3)

    static func scope(_ byte: UInt8) -> [UInt8] {
        [UInt8](repeating: byte, count: 32)
    }

    static func spend(_ store: any SpoolMinerStore, _ share: SpoolMinerShare) -> [Int64: Int64] {
        Dictionary(
            uniqueKeysWithValues: store.spendRows().filter { $0.code == share.code && $0.key == share.key }.map { ($0.hour, $0.spent) })
    }

    @Test func aShareKeysTheEngineEmptyARelayByEightBytesAndAPeerByItsSixteen() {
        #expect(SpoolMinerShare.engine.key.isEmpty && SpoolMinerShare.engine.code == 0)
        #expect(SpoolMinerShare.relay(258).key == [0, 0, 0, 0, 0, 0, 1, 2] && SpoolMinerShare.relay(258).code == 1)
        #expect(SpoolMinerShare.peer(Self.peer).key == Self.peer.bytes && SpoolMinerShare.peer(Self.peer).code == 2)
        for share in [SpoolMinerShare.engine, .relay(1), .relay(-7), .relay(Int.max), .peer(Self.peer)] {
            #expect(SpoolMinerShare(code: share.code, key: share.key) == share)
        }
        #expect(SpoolMinerShare(code: 0, key: [0]) == nil && SpoolMinerShare(code: 1, key: [1]) == nil)
        #expect(SpoolMinerShare(code: 2, key: [UInt8](repeating: 1, count: 15)) == nil && SpoolMinerShare(code: 3, key: []) == nil)
        // Each share describes its kind alone: never the relay's number or the peer's id.
        #expect(SpoolMinerShare.engine.description == "engine")
        #expect("\(SpoolMinerShare.relay(9))" == "relay" && "\(SpoolMinerShare.peer(Self.peer))" == "peer")
        #expect(!String(reflecting: SpoolMinerShare.peer(Self.peer)).contains(Self.peer.string))
    }

    @Test(arguments: kinds)
    func aChargeLandsAtItsHourOrInItsKeysNewestRow(kind: RepositoryKind) throws {
        let store = try kind.make().spoolMiner
        store.charge(.engine, 10, wallHour: Self.hour)
        store.charge(.engine, 5, wallHour: Self.hour + 2)
        // The clock went back: the charge folds into the newest row rather than landing before it.
        store.charge(.engine, 7, wallHour: Self.hour + 1)
        store.charge(.relay(1), 3, wallHour: Self.hour + 1)
        #expect(Self.spend(store, .engine) == [Self.hour: 10, Self.hour + 2: 12])
        #expect(Self.spend(store, .relay(1)) == [Self.hour + 1: 3], "each key has its own newest")
    }

    @Test(arguments: kinds)
    func aRowAheadOfTheClockFoldsIntoNowAndEverySpendIsHeldToTheCap(kind: RepositoryKind) throws {
        let store = try kind.make().spoolMiner
        store.charge(.peer(Self.peer), 4, wallHour: Self.hour)
        store.charge(.peer(Self.peer), 6, wallHour: Self.hour + 1000)
        store.charge(.engine, 9, wallHour: Self.hour + 3)
        store.fold(intoHour: Self.hour, maxSpent: 1 << 29)
        #expect(Self.spend(store, .peer(Self.peer)) == [Self.hour: 10])
        #expect(Self.spend(store, .engine) == [Self.hour: 9])
        let made = try kind.make()
        for (spent, at) in [(-5, Self.hour - 1), (Int64.max, Self.hour), (Int64.max, Self.hour + 1)] {
            made.spoolMiner.charge(.engine, spent, wallHour: at)
        }
        made.spoolMiner.fold(intoHour: Self.hour, maxSpent: 100)
        #expect(Self.spend(made.spoolMiner, .engine) == [Self.hour: 200, Self.hour - 1: 1], "held before the sum, so none overflows")
    }

    @Test(arguments: kinds)
    func thePruneDropsSpendTwentyFiveHoursOldStampsPastTheirDaysAndPastTheBound(kind: RepositoryKind) throws {
        let store = try kind.make().spoolMiner
        store.charge(.engine, 1, wallHour: Self.hour - 25)
        store.charge(.engine, 2, wallHour: Self.hour - 24)
        for byte in UInt8(0)..<UInt8(20) {
            store.record(
                SpoolMinerStampRow(
                    scope: Self.scope(byte), day: Self.day + Int64(byte % 3) - 1, counter: 1, bits: 1, exhaustedBits: nil, reached: [3: 9]))
        }
        store.prune(wallHour: Self.hour, days: Self.days, maxStamps: 5)
        #expect(Self.spend(store, .engine) == [Self.hour - 24: 2], "a charge counts in its hour and the 24 after it")
        let rows = store.stampRows()
        #expect(rows.count == 5 && rows.allSatisfy { Self.days.contains($0.day) })
        #expect(rows.map(\.day) == [Self.day + 1, Self.day + 1, Self.day + 1, Self.day + 1, Self.day + 1], "the newest days stay")
        #expect(rows.map(\.scope) == rows.map(\.scope).sorted { $0.lexicographicallyPrecedes($1) })
        #expect(rows.allSatisfy { $0.reached == [3: 9] })
    }

    @Test(arguments: kinds)
    func sixHundredFindsAcrossScopesLeaveAtMostTheBoundAndNoStrayReachedCounter(kind: RepositoryKind) throws {
        let made = try kind.make()
        for index in 0..<600 {
            let scope = [UInt8(index >> 8), UInt8(index & 0xFF)] + [UInt8](repeating: 7, count: 30)
            _ = made.transactor.atomically { () -> Int? in
                made.spoolMiner.record(
                    SpoolMinerStampRow(scope: scope, day: Self.day, counter: 1, bits: 2, exhaustedBits: nil, reached: [4: 8]))
                made.spoolMiner.prune(wallHour: Self.hour, days: Self.days, maxStamps: 512)
                return index
            }
        }
        let rows = made.spoolMiner.stampRows()
        #expect(rows.count == 512 && rows.allSatisfy { $0.reached == [4: 8] })
    }

    @Test(arguments: kinds)
    func aStampRowNeverLearnsLess(kind: RepositoryKind) throws {
        let store = try kind.make().spoolMiner
        let scope = Self.scope(1)
        store.record(SpoolMinerStampRow(scope: scope, day: Self.day, counter: nil, bits: nil, exhaustedBits: 20, reached: [16: 100]))
        store.record(SpoolMinerStampRow(scope: scope, day: Self.day, counter: 50, bits: 12, exhaustedBits: nil, reached: [16: 40, 18: 7]))
        store.record(SpoolMinerStampRow(scope: scope, day: Self.day, counter: 60, bits: 11, exhaustedBits: 22, reached: [:]))
        store.record(SpoolMinerStampRow(scope: scope, day: Self.day, counter: nil, bits: nil, exhaustedBits: 18, reached: [:]))
        let row = try #require(store.stampRows().first)
        #expect(row.counter == 50 && row.bits == 12, "fewer bits never replace a found stamp, nor does none")
        #expect(row.exhaustedBits == 18 && row.reached == [16: 100, 18: 7])
        store.record(SpoolMinerStampRow(scope: scope, day: Self.day, counter: 70, bits: 13, exhaustedBits: nil, reached: [:]))
        let replaced = try #require(store.stampRows().first)
        #expect(replaced.counter == 70 && replaced.bits == 13, "more bits do, counter with them")
    }

    @Test(arguments: kinds)
    func aRefundTakesFromTheNewestRowAndAForgetDropsEveryRowOfItsKey(kind: RepositoryKind) throws {
        let store = try kind.make().spoolMiner
        let share = SpoolMinerShare.peer(Self.peer)
        store.charge(share, 10, wallHour: Self.hour)
        store.charge(share, 30, wallHour: Self.hour + 1)
        store.refund(share, 20)
        #expect(Self.spend(store, share) == [Self.hour: 10, Self.hour + 1: 10])
        store.refund(share, 25)
        #expect(Self.spend(store, share) == [Self.hour: 10], "a row left with nothing goes")
        store.refund(.relay(4), 5)
        #expect(store.spendRows().count == 1, "a refund for a key with no row writes nothing")
        store.charge(.engine, 3, wallHour: Self.hour)
        store.charge(share, 3, wallHour: Self.hour + 2)
        store.forget(share)
        #expect(Self.spend(store, share).isEmpty && Self.spend(store, .engine) == [Self.hour: 3])
    }

    @Test(arguments: kinds)
    func keysAreTheirBytesAndADropOrAnEvictionTakesOneRowWithItsCounters(kind: RepositoryKind) throws {
        let store = try kind.make().spoolMiner
        let other = fixtureNodeId(4)
        store.charge(.peer(Self.peer), 1, wallHour: Self.hour)
        store.charge(.peer(other), 2, wallHour: Self.hour)
        store.dropSpend(code: 2, key: other.bytes, hour: Self.hour)
        #expect(Self.spend(store, .peer(Self.peer)) == [Self.hour: 1] && Self.spend(store, .peer(other)).isEmpty)
        for byte in UInt8(1)...UInt8(3) {
            store.record(
                SpoolMinerStampRow(scope: Self.scope(byte), day: Self.day, counter: 1, bits: 1, exhaustedBits: nil, reached: [2: 3]))
        }
        store.dropStamps(scope: Self.scope(1), day: Self.day)
        store.evict(scope: Self.scope(2), day: Self.day)
        store.prune(wallHour: Self.hour, days: Self.days, maxStamps: 512)
        #expect(store.stampRows().map(\.scope) == [Self.scope(3)])
        // A row planted back without counters reads none: the evicted row's went with it.
        store.record(SpoolMinerStampRow(scope: Self.scope(2), day: Self.day, counter: nil, bits: nil, exhaustedBits: 5, reached: [:]))
        #expect(store.stampRows().first { $0.scope == Self.scope(2) }?.reached.isEmpty == true)
    }

    @Test(arguments: kinds)
    func aUnitThatIsUndoneTakesItsMinerWritesAlong(kind: RepositoryKind) throws {
        let made = try kind.make()
        made.spoolMiner.charge(.engine, 5, wallHour: Self.hour)
        let outcome = made.transactor.atomically { () -> String? in
            made.spoolMiner.charge(.engine, 7, wallHour: Self.hour)
            made.spoolMiner.charge(.peer(Self.peer), 7, wallHour: Self.hour)
            made.spoolMiner.record(
                SpoolMinerStampRow(scope: Self.scope(1), day: Self.day, counter: 1, bits: 1, exhaustedBits: nil, reached: [:]))
            made.spoolMiner.forget(.engine)
            return nil
        }
        guard case .abandoned = outcome else {
            Issue.record("the unit was \(outcome)")
            return
        }
        #expect(Self.spend(made.spoolMiner, .engine) == [Self.hour: 5])
        #expect(Self.spend(made.spoolMiner, .peer(Self.peer)).isEmpty && made.spoolMiner.stampRows().isEmpty)
    }

    /// Rows hold a peer's id and a scope id: nothing that describes or reflects one shows either.
    @Test func aRowShowsNoKeyOrScope() {
        let spend = SpoolMinerSpendRow(code: 2, key: Self.peer.bytes, hour: 5, spent: 6)
        let stamps = SpoolMinerStampRow(scope: Self.scope(0xAB), day: 9, counter: 1, bits: 2, exhaustedBits: nil, reached: [1: 2])
        #expect(Mirror(reflecting: spend).children.isEmpty && Mirror(reflecting: stamps).children.isEmpty)
        for text in ["\(spend)", String(reflecting: spend), "\(stamps)", String(reflecting: stamps)] {
            #expect(!text.contains(Self.peer.string) && !text.contains("171") && !text.lowercased().contains("abab"))
        }
    }
}
