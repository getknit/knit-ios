import KnitCrypto
import KnitStore
import Testing

@testable import KnitMesh

/// The miner's cache at rest (ADR 2026-11.adrq, G6a): what a run learnt answers after a relaunch with no run, a stopped
/// search resumes where it reached, and the rows on disk keep the cache's bound and drop what fails its check.
@Suite struct SpoolMinerCacheTests {
    private static let full = SpoolPow.maxTries

    @Test func aFoundStampAnswersAfterARelaunchWithNoRun() throws {
        let rest = MinerRest()
        let twenty = MinerVector.twenty
        var bench = MinerBench([twenty.scope])
        bench.ask([bench.request(twenty.scope, bits: 20)])
        bench.end(.found(twenty.counter, tried: twenty.counter + 1))
        rest.persist(&bench)
        var after = try rest.relaunch([twenty.scope], now: bench.later(monotonic: 0, wall: 60_000))
        let again = after.request(twenty.scope, bits: 18)
        after.ask([again])
        #expect(after.answer(again) == .found(counter: twenty.counter, bits: twenty.bits))
        #expect(after.starts().isEmpty && after.miner.counts.runs == 0 && after.miner.counts.fromCache == 1)
        #expect(after.miner.budget.spent(now: 0) == twenty.counter + 1, "its spend came along")
    }

    /// A stop set before the first counter ends at 0 from 0: it teaches nothing, so the entry it would have touched, a found
    /// stamp at fewer bits, is neither rewritten nor lost, and a relaunch answers from it with nothing dropped.
    @Test func aStopBeforeTheFirstCounterLeavesTheEntryAsItWas() throws {
        let rest = MinerRest()
        let twenty = MinerVector.twenty
        var bench = MinerBench([twenty.scope])
        bench.ask([bench.request(twenty.scope, bits: 20)])
        bench.end(.found(twenty.counter, tried: twenty.counter + 1))
        let deeper = bench.request(twenty.scope, bits: 22)
        bench.ask([deeper])
        #expect(bench.miner.running?.job.from == 0)
        bench.cancel(deeper)
        bench.end(.cancelled(tried: 0))
        let persisted = bench.miner.takePersists()
        let wroteReached = persisted.contains { if case .entry(_, let entry) = $0 { !entry.reached.isEmpty } else { false } }
        #expect(!wroteReached)
        let heldNoReached = bench.miner.cache.entries.values.allSatisfy(\.reached.isEmpty)
        #expect(heldNoReached, "a reached 0 is never held")
        let now = bench.now
        _ = rest.unit.atomically { () -> Int? in
            SpoolMinerDisk.write(persisted, to: rest.store, now: now)
            return persisted.count
        }
        var after = try rest.relaunch([twenty.scope], now: bench.later(monotonic: 0, wall: 60_000))
        let again = after.request(twenty.scope, bits: 20)
        after.ask([again])
        #expect(after.answer(again) == .found(counter: twenty.counter, bits: twenty.bits))
        #expect(after.miner.counts.fromCache == 1 && after.miner.counts.rowsDropped == 0)
    }

    @Test func anExhaustedValueAndAStoppedSearchCarryOverARelaunch() throws {
        let rest = MinerRest()
        var bench = MinerBench([1, 2])
        bench.ask([bench.request(1, bits: 22)])
        bench.end(.exhausted(tried: Self.full))
        let stopped = bench.request(2, bits: 22)
        bench.ask([stopped])
        bench.cancel(stopped)
        bench.end(.cancelled(tried: 3 * 65_536))
        rest.persist(&bench)
        var after = try rest.relaunch([1, 2], now: bench.later(monotonic: 0, wall: 60_000))
        let exhausted = after.request(1, bits: 23)
        after.ask([exhausted])
        #expect(after.answer(exhausted) == .exhausted && after.miner.counts.fromCache == 1, "more bits than came up empty")
        after.ask([after.request(2, bits: 22)])
        let resumed = try #require(after.starts().first)
        #expect(resumed.from == 3 * 65_536 && after.miner.counts.resumed == 1, "a relaunch resumes rather than restarts")
    }

    /// Six hundred finds across scopes and days leave at most the cache's bound on disk, the same entries as in memory.
    @Test func sixHundredFindsLeaveAtMostTheBoundOnDisk() {
        let rest = MinerRest()
        let scopes = Array(UInt8(1)...UInt8(200))
        var bench = MinerBench(scopes)
        let today = SpoolPow.utcDay(nowMs: bench.now.wall)
        for index in 0..<600 {
            bench.ask([bench.request(scopes[index % scopes.count], bits: 0, day: today - 1 + Int64(index / scopes.count))])
            bench.end(.found(5, tried: 6))
            rest.persist(&bench)
        }
        let rows = rest.store.stampRows()
        #expect(bench.miner.cache.entries.count == SpoolMinerCache.maxEntries)
        #expect(rows.count == SpoolMinerCache.maxEntries)
        let onDisk = Set(rows.map { SpoolMinerCache.Key(scope: MinerBench.id($0.scope[0]), day: $0.day) })
        #expect(onDisk == Set(bench.miner.cache.entries.keys), "the evicted entries left the file in their own units")
    }

    /// A stamp whose digest lacks the bits its row claims, or a row no build writes, is dropped and counted; the rest load.
    @Test func aStampFailingItsCheckIsDroppedAndCounted() throws {
        let rest = MinerRest()
        let twenty = MinerVector.twenty
        let bench = MinerBench([twenty.scope, 9])
        let day = MinerVector.day
        let scope = MinerBench.id(twenty.scope).bytes
        rest.store.plant(SpoolMinerStampRow(scope: scope, day: day, counter: twenty.counter, bits: 20, exhaustedBits: nil, reached: [:]))
        let lying = SpoolMinerStampRow(scope: MinerBench.id(9).bytes, day: day, counter: 1, bits: 24, exhaustedBits: nil, reached: [:])
        rest.store.plant(lying)
        for malformed in [
            SpoolMinerStampRow(scope: [1, 2], day: day, counter: nil, bits: nil, exhaustedBits: 3, reached: [:]),
            SpoolMinerStampRow(scope: MinerBench.id(3).bytes, day: day, counter: 4, bits: nil, exhaustedBits: nil, reached: [:]),
            SpoolMinerStampRow(scope: MinerBench.id(4).bytes, day: day, counter: nil, bits: nil, exhaustedBits: 25, reached: [:]),
            SpoolMinerStampRow(scope: MinerBench.id(5).bytes, day: day, counter: nil, bits: nil, exhaustedBits: nil, reached: [3: 0]),
            SpoolMinerStampRow(scope: MinerBench.id(6).bytes, day: day, counter: nil, bits: nil, exhaustedBits: nil, reached: [:]),
            SpoolMinerStampRow(scope: MinerBench.id(7).bytes, day: day, counter: Self.full, bits: 0, exhaustedBits: nil, reached: [:]),
        ] {
            rest.store.plant(malformed)
        }
        var after = try rest.relaunch([twenty.scope, 9], now: bench.now)
        #expect(after.miner.counts.rowsDropped == 7)
        #expect(rest.store.stampRows().map(\.scope) == [scope], "the dropped rows left the file")
        let ask = after.request(9, bits: 24)
        after.ask([ask])
        #expect(after.answer(ask) == nil && after.starts().count == 1, "a stamp the relay would refuse never answers")
        let held = after.request(twenty.scope, bits: 20)
        after.ask([held])
        #expect(after.answer(held) == .found(counter: twenty.counter, bits: 20))
    }
}
