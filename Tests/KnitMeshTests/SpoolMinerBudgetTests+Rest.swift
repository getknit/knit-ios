import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

// The budget at rest (ADR 2026-11.adrq, G6a), here so `SpoolMinerBudgetTests` stays small: a relaunch keeps the window,
// the clocks' mapping never frees a charge early, a clock set back binds once, and a row no build writes is dropped.

extension SpoolMinerBudgetTests {
    private static var maxTries: Int64 { SpoolPow.maxTries }
    private static var hour: Int64 { SpoolMinerBudget.hourMilliseconds }

    /// Eight full searches spend the engine's window over eight relays and peers; three hours on, a relaunch whose monotonic
    /// clock starts at 0 again, 37 wall minutes later, sees the same spend in each share and refuses a ninth search for no
    /// shorter.
    @Test func aRelaunchKeepsEveryShareAndParksNoShorter() throws {
        let rest = MinerRest()
        let scopes = Array(UInt8(1)...UInt8(9))
        var bench = MinerBench(scopes)
        bench.now = SpoolNow(monotonic: 5 * Self.hour + 1_234_567, wall: bench.now.wall + 22 * 60_000)
        for scope in scopes.dropLast() {
            bench.ask([bench.request(scope, bits: 22, relay: Int(scope))])
            bench.end(.exhausted(tried: Self.maxTries))
            rest.persist(&bench)
        }
        bench.advance(3 * Self.hour)
        let ninth = SpoolRelayHandle(number: 9)
        let before = try #require(
            bench.miner.budget.shortfall(need: Self.maxTries, relay: ninth, peer: MinerBench.peer(9), now: bench.now.monotonic))
        let elapsed: Int64 = 37 * 60_000
        var after = try rest.relaunch(scopes, now: bench.later(monotonic: 0, wall: elapsed))
        #expect(after.miner.budget.spent(now: 0) == SpoolMinerBudget.engineCap)
        for scope in scopes.dropLast() {
            #expect(after.miner.budget.spent(relay: SpoolRelayHandle(number: Int(scope)), now: 0) == Self.maxTries)
            #expect(after.miner.budget.spent(peer: MinerBench.peer(scope), now: 0) == Self.maxTries)
        }
        let again = try #require(after.miner.budget.shortfall(need: Self.maxTries, relay: ninth, peer: MinerBench.peer(9), now: 0))
        #expect(before.parkMilliseconds < SpoolPow.dayMilliseconds, "a park the day's hold does not hide")
        #expect(again.share == before.share && again.parkMilliseconds + elapsed >= before.parkMilliseconds, "frees no earlier")
        #expect(again.parkMilliseconds + elapsed <= before.parkMilliseconds + Self.hour, "and by less than an hour later")
        after.ask([after.request(9, bits: 22, relay: 9)])
        #expect(after.starts().isEmpty && after.miner.counts.overBudget == 1)
    }

    /// The monotonic bucket a wall hour maps to leaves the window no earlier than the wall hour would, at any offset.
    /// Every hour a folded load can hold, the current wall hour and the 24 before it, maps to its own monotonic hour, the
    /// newest at most the hour after now's, at any minute of either clock: two rows of one key never share a bucket.
    @Test func everyLoadableHourMapsToItsOwnBucketWithinTheHold() throws {
        let span = SpoolMinerBudget.hourMilliseconds
        for wallMinute in [Int64(0), 1, 30, 59] {
            for monoMinute in [Int64(0), 1, 30, 59] {
                let now = SpoolNow(monotonic: 3 * span + monoMinute * 60_000, wall: 490_000 * span + wallMinute * 60_000)
                let current = SpoolMinerBudget.wallHour(now.wall)
                let mapped = try (current - 24...current).map { try #require(SpoolMinerBudget.monotonicHour(wallHour: $0, now: now)) }
                #expect(zip(mapped, mapped.dropFirst()).allSatisfy { $0 + 1 == $1 }, "\(wallMinute), \(monoMinute)")
                #expect(mapped.last.map { $0 <= SpoolMinerBudget.hour(now.monotonic) + 1 } == true)
            }
        }
    }

    @Test func theMappingRoundsTowardLaterAndHoldsToTheNextHour() throws {
        let wall: Int64 = 490_000 * Self.hour + 1_800_000
        let span = SpoolMinerBudget.hourMilliseconds
        let monotonics: [Int64] = [0, 1, 59 * 60_000, span, 7 * span + 1, 1 << 40]
        for monotonic in monotonics {
            let now = SpoolNow(monotonic: monotonic, wall: wall)
            let rowHour = SpoolMinerBudget.wallHour(wall) - 3
            let mapped = try #require(SpoolMinerBudget.monotonicHour(wallHour: rowHour, now: now))
            // The row leaves the window at wall `(rowHour + 25) * H`, which is that instant moved by the clocks' offset.
            let leavesAt = (rowHour + SpoolMinerBudget.windowHours) * Self.hour + (monotonic - wall)
            #expect((mapped + SpoolMinerBudget.windowHours) * Self.hour >= leavesAt, "\(monotonic)")
            #expect((mapped + SpoolMinerBudget.windowHours) * Self.hour < leavesAt + Self.hour, "by less than an hour")
            #expect(mapped <= SpoolMinerBudget.hour(monotonic) + 1)
        }
        #expect(SpoolMinerBudget.monotonicHour(wallHour: .max, now: SpoolNow(monotonic: Self.hour, wall: 0)) == nil)
        #expect(SpoolMinerBudget.monotonicHour(wallHour: 0, now: SpoolNow(monotonic: .max, wall: -1)) == nil)
        #expect(SpoolMinerBudget.wallHour(-1) == -1 && SpoolMinerBudget.wallHour(Self.hour) == 1)
    }

    /// Several hours of one share load as that many buckets, oldest first, each where its hour maps: the window frees them
    /// one by one, the oldest first, as it would have in the process that charged them.
    @Test func aSharesHoursLoadAsTheirOwnBucketsOldestFirst() throws {
        let rest = MinerRest()
        let bench = MinerBench([1])
        for (ago, spent) in [(Int64(1), Int64(300)), (20, 100), (0, 400), (5, 200)] {
            rest.store.plant(SpoolMinerSpendRow(code: 0, key: [], hour: bench.wallHour - ago, spent: spent))
        }
        let after = try rest.relaunch([1], now: bench.later(monotonic: 0, wall: 0))
        let buckets = after.miner.budget.engine.buckets
        #expect(buckets.map(\.spent) == [100, 200, 300, 400])
        #expect(zip(buckets, buckets.dropFirst()).allSatisfy { $0.hour < $1.hour })
        #expect(after.miner.budget.spent(now: 0) == 1000)
        let mapped = try #require(SpoolMinerBudget.monotonicHour(wallHour: bench.wallHour - 20, now: after.now))
        #expect(after.miner.budget.spent(now: (mapped + SpoolMinerBudget.windowHours) * Self.hour) == 900, "the oldest leaves first")
    }

    /// A row 25 wall hours old leaves at the load, and one 24 hours old still binds.
    @Test func aRowTwentyFiveHoursOldIsDroppedAndOneTwentyFourOldBinds() throws {
        let rest = MinerRest()
        let bench = MinerBench([1])
        rest.store.charge(.engine, 1000, wallHour: bench.wallHour - 25)
        rest.store.charge(.engine, 2000, wallHour: bench.wallHour - 24)
        let after = try rest.relaunch([1], now: bench.now)
        #expect(after.miner.budget.spent(now: bench.now.monotonic) == 2000)
        #expect(rest.spend(.engine) == [bench.wallHour - 24: 2000], "the old row left the file too")
        #expect(after.miner.counts.rowsDropped == 0, "pruned in the load's unit, not dropped as a row no build writes")
    }

    /// The clock went back: a row 1,000 hours ahead binds now and is folded into this hour on disk, so a relaunch 26 wall
    /// hours later finds nothing, where a clamp kept in memory alone would bind for another 974 hours.
    @Test func aRowAheadOfTheClockBindsOnceAndIsGoneTwentySixHoursLater() throws {
        let rest = MinerRest()
        let bench = MinerBench([1])
        rest.store.charge(.engine, SpoolMinerBudget.engineCap, wallHour: bench.wallHour + 1000)
        var first = try rest.relaunch([1], now: bench.now)
        #expect(first.miner.budget.spent(now: bench.now.monotonic) == SpoolMinerBudget.engineCap)
        first.ask([first.request(1, bits: 20)])
        #expect(first.starts().isEmpty && first.miner.counts.overBudget == 1, "it binds")
        #expect(rest.spend(.engine) == [bench.wallHour: SpoolMinerBudget.engineCap], "folded into now in the load's unit")
        var second = try rest.relaunch([1], now: bench.later(monotonic: 0, wall: 26 * Self.hour))
        #expect(second.miner.budget.spent(now: 0) == 0 && rest.store.spendRows().isEmpty)
        second.ask([second.request(1, bits: 20)])
        #expect(second.starts().count == 1)
    }

    /// Rows no build writes are dropped one by one and counted, and the rest load: an unknown share, a key of the wrong
    /// length, a spend past the cap held to it.
    @Test func aMalformedRowIsDroppedAndCountedWhileTheRestLoad() throws {
        let rest = MinerRest()
        let bench = MinerBench([1])
        let now = bench.wallHour
        rest.store.plant(SpoolMinerSpendRow(code: 7, key: [], hour: now, spent: 5))
        rest.store.plant(SpoolMinerSpendRow(code: 2, key: [1, 2, 3], hour: now, spent: 5))
        rest.store.plant(SpoolMinerSpendRow(code: 1, key: [0, 0, 0, 0, 0, 0, 0, 4], hour: now, spent: .max))
        rest.store.plant(SpoolMinerSpendRow(code: 0, key: [], hour: now, spent: 77))
        let after = try rest.relaunch([1], now: bench.now)
        #expect(after.miner.counts.rowsDropped == 2)
        #expect(after.miner.budget.spent(now: bench.now.monotonic) == 77)
        #expect(after.miner.budget.spent(relay: SpoolRelayHandle(number: 4), now: bench.now.monotonic) == SpoolMinerBudget.engineCap)
        #expect(rest.store.spendRows().count == 2, "the dropped rows left the file")
    }

    /// A blocked peer's share goes at once, here and on disk, and the search running for it charges it nothing when it
    /// ends, while the engine and the relay keep what it spent.
    @Test func aBlockedPeersShareGoesAndItsRunningSearchChargesItNothing() throws {
        let rest = MinerRest()
        var bench = MinerBench([1, 2])
        bench.ask([bench.request(1, bits: 20)])
        bench.end(.exhausted(tried: Self.maxTries))
        bench.ask([bench.request(2, bits: 20)])
        rest.persist(&bench)
        let peer = MinerBench.peer(2)
        #expect(!rest.spend(.peer(peer)).isEmpty, "the running search's reservation is on disk")
        // As the plane's block does: the share goes, and the table change cancels the scope's request.
        bench.miner.forget(peer: peer)
        bench.cancel(try #require(bench.asked.values.first))
        bench.end(.cancelled(tried: 1000))
        rest.persist(&bench)
        #expect(bench.miner.budget.spent(peer: peer, now: bench.now.monotonic) == 0 && rest.spend(.peer(peer)).isEmpty)
        #expect(rest.spend(.peer(MinerBench.peer(1))) == [bench.wallHour: Self.maxTries], "another peer's stays")
        #expect(
            rest.spend(.engine) == [bench.wallHour: Self.maxTries + 1000]
                && bench.miner.budget.spent(now: bench.now.monotonic) == Self.maxTries + 1000)
    }
}
