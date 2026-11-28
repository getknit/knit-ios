import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

// The miner's persist intents and its load state (ADR 2026-11.adrq, G6a), here so `SpoolMinerTests` stays small.

extension SpoolMinerTests {
    private static var tries: Int64 { SpoolPow.maxTries }

    /// Until a load commits nothing starts: every value the cache cannot answer parks the shortest park, under its own word.
    @Test func anUnloadedMinerStartsNothingAndParksEveryAskTheShortestPark() {
        var bench = MinerBench([1, 2], loaded: false)
        let asks = [bench.request(1, bits: 20), bench.request(2, bits: 20, relay: 2)]
        bench.ask(asks)
        #expect(bench.starts().isEmpty && bench.miner.running == nil)
        for ask in asks {
            #expect(bench.answer(ask) == .overBudget(parkMilliseconds: SpoolSession.minParkMilliseconds))
        }
        #expect(bench.miner.counts.unloaded == 2 && bench.miner.counts.overBudget == 0, "counted as unloaded, never over budget")
        #expect(bench.miner.takePersists().isEmpty)
        bench.miner.load(SpoolMinerSnapshot())
        bench.ask([bench.request(1, bits: 20)])
        #expect(bench.starts().count == 1)
    }

    /// A second load is ignored: it would add the rows on disk on top of this process's own charges.
    @Test func aMinerLoadsOnce() {
        var bench = MinerBench([1])
        bench.ask([bench.request(1, bits: 20)])
        bench.end(.exhausted(tried: Self.tries))
        var snapshot = SpoolMinerSnapshot()
        snapshot.dropped = 3
        bench.miner.load(snapshot)
        #expect(bench.miner.budget.spent(now: bench.now.monotonic) == Self.tries && bench.miner.counts.rowsDropped == 0)
    }

    /// Every start is preceded, in the same turn, by the reservation of its whole range against its three shares, and its
    /// end settles that reservation down to its `tried`.
    @Test func aRunsWholeRangeIsReservedBeforeItStartsAndSettledAtItsEnd() throws {
        var bench = MinerBench([1])
        let ask = bench.request(1, bits: 22, relay: 3)
        bench.ask([ask])
        let job = try #require(bench.miner.running?.job)
        let peer = MinerBench.peer(1)
        let relay = SpoolRelayHandle(number: 3)
        #expect(bench.miner.takePersists() == [.reserve(run: job.run, need: Self.tries, relay: relay, peer: peer)])
        bench.end(.cancelled(tried: 65_536))
        let resumed = try #require(bench.miner.running?.job)
        let persisted = bench.miner.takePersists()
        #expect(persisted.first == .settle(need: Self.tries, tried: 65_536, relay: relay, peer: peer))
        #expect(persisted.contains(.reserve(run: resumed.run, need: Self.tries - 65_536, relay: relay, peer: peer)))
        let key = SpoolMinerCache.Key(scope: MinerBench.id(1), day: MinerVector.day)
        #expect(persisted.contains(.entry(key, SpoolMinerCache.Entry(found: nil, exhaustedBits: nil, reached: [22: 65_536]))))
    }

    /// A reservation that did not commit starts nothing: its start is withdrawn before the runner sees it, and its requests
    /// park the shortest park.
    @Test func aReservationThatDidNotCommitWithdrawsItsStart() {
        var bench = MinerBench([1])
        let ask = bench.request(1, bits: 20)
        bench.ask([ask])
        let persisted = bench.miner.takePersists()
        bench.record(bench.miner.writeFailed(persisted))
        #expect(bench.starts().isEmpty && bench.miner.running == nil)
        #expect(bench.answer(ask) == .overBudget(parkMilliseconds: SpoolSession.minParkMilliseconds))
        #expect(bench.miner.counts.runs == 0 && bench.miner.counts.storeWriteFailed == 1)
        bench.ask([bench.request(1, bits: 20)])
        #expect(bench.starts().count == 1, "the next ask tries again")
        // A failed write with no reservation in it only counts.
        bench.end(.exhausted(tried: Self.tries))
        bench.record(bench.miner.writeFailed(bench.miner.takePersists()))
        #expect(bench.miner.counts.storeWriteFailed == 2 && bench.miner.budget.spent(now: bench.now.monotonic) == Self.tries)
    }

    /// The cache's eviction is persisted after the entry that caused it, so the file keeps the bound.
    @Test func anEvictionIsPersistedAfterTheEntryThatCausedIt() {
        let scopes = Array(UInt8(1)...UInt8(200))
        var bench = MinerBench(scopes)
        let today = SpoolPow.utcDay(nowMs: bench.now.wall)
        var evicted: [SpoolMinerCache.Key] = []
        for index in 0...SpoolMinerCache.maxEntries {
            bench.ask([bench.request(scopes[index % scopes.count], bits: 0, day: today - 1 + Int64(index / scopes.count))])
            bench.end(.found(5, tried: 6))
            let persisted = bench.miner.takePersists()
            evicted += persisted.compactMap { if case .evict(let key) = $0 { key } else { nil } }
            if case .evict = persisted.last {
                #expect(persisted.dropLast().last.map { if case .entry = $0 { true } else { false } } == true)
            }
        }
        #expect(evicted == [SpoolMinerCache.Key(scope: MinerBench.id(1), day: today - 1)], "the oldest day's lowest scope")
    }

    /// A block in the same turn as the first load: its forget is still queued when the rows are read, so the peer starts
    /// with no share rather than carrying its old spend for up to 25 h, and the engine keeps what was spent.
    @Test func aPeerBlockedBeforeTheLoadCommitsStartsWithNoShare() throws {
        let rest = MinerRest()
        var bench = MinerBench([1], loaded: false)
        let peer = MinerBench.peer(1)
        rest.store.charge(.peer(peer), 1000, wallHour: bench.wallHour)
        rest.store.charge(.engine, 1000, wallHour: bench.wallHour)
        bench.miner.forget(peer: peer)
        bench.miner.load(try #require(rest.load(now: bench.now)))
        #expect(bench.miner.budget.spent(peer: peer, now: bench.now.monotonic) == 0)
        #expect(bench.miner.budget.spent(now: bench.now.monotonic) == 1000)
        rest.persist(&bench)
        #expect(rest.spend(.peer(peer)).isEmpty, "and the queued forget still deletes the rows")
    }

    /// A failed write that withdraws a resumed run takes back its stop and its resumed count with its start, and the
    /// request it served parks the shortest park.
    @Test func aFailedWriteWithdrawsAResumedRunItsStopAndItsResumedCount() throws {
        var bench = MinerBench([1])
        let ask = bench.request(1, bits: 22)
        bench.ask([ask])
        #expect(bench.starts().count == 1)
        bench.end(.cancelled(tried: 65_536))
        let resumed = try #require(bench.miner.running?.job)
        #expect(resumed.from == 65_536 && bench.miner.counts.resumed == 1 && bench.miner.counts.runs == 2)
        bench.miner.pause()
        bench.record(bench.miner.writeFailed(bench.miner.takePersists()))
        #expect(bench.miner.takeActions().isEmpty, "neither the start nor the pause's stop reaches the runner")
        #expect(bench.miner.running == nil && bench.miner.counts.resumed == 0 && bench.miner.counts.runs == 1)
        #expect(bench.answer(ask) == .overBudget(parkMilliseconds: SpoolSession.minParkMilliseconds))
    }

    /// What a load read back mirrors nothing and prints no peer id, scope id or relay handle.
    @Test func aSnapshotMirrorsAndPrintsNoIdentifier() throws {
        let rest = MinerRest()
        let bench = MinerBench([1])
        let peer = MinerBench.peer(0xAB)
        let scope = MinerBench.id(0xCD)
        rest.store.charge(.peer(peer), 10, wallHour: bench.wallHour)
        rest.store.charge(.relay(4242), 10, wallHour: bench.wallHour)
        rest.store.record(
            SpoolMinerStampRow(scope: scope.bytes, day: MinerVector.day, counter: nil, bits: nil, exhaustedBits: 20, reached: [:]))
        let snapshot = try #require(rest.load(now: bench.now))
        #expect(snapshot.entries.count == 1 && snapshot.budget.peers.count == 1)
        #expect(Mirror(reflecting: snapshot).children.isEmpty)
        for text in [String(describing: snapshot), String(reflecting: snapshot)] {
            #expect(!text.contains(peer.string) && !text.lowercased().contains("cdcd") && !text.contains("4242"))
        }
    }
}
