import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

// The miner's load and writes through the plane (ADR 2026-11.adrq, G6a), here so `SpoolMinerPlaneTests` stays small.

extension SpoolMinerPlaneTests {
    /// A store that cannot be read at first: asks park the shortest park counted `minerUnloaded`, the next attempt is due
    /// with that park and commits, a run starts, and no load follows once one committed.
    @Test func aLoadThatFailsStartsNoSearchUntilOneCommitsAndNoneFollowsIt() throws {
        let memory = MeshStores.inMemory()
        let refusing = RefusingMinerLoads(memory.spoolMiner, refusals: 1, unit: memory.transactor)
        let lab = try SpoolEngineLabTests.greeted(
            spool: FakeSpool(powBits: 8, now: EngineFixture.start), bobStores: memory.replacing(spoolMiner: refusing))
        lab.holdsRuns = true
        lab.connect(1)
        lab.run(2)
        let miner = { lab.planes[1].miner }
        #expect(refusing.loads == 1 && miner().counts.loadFailed == 1 && !miner().loaded, "the resume tried, and failed")
        #expect(miner().counts.unloaded >= 1 && miner().counts.overBudget == 0, "asked, and parked as unloaded")
        #expect(miner().counts.runs == 0 && lab.heldRuns.isEmpty)
        let status = lab.planes[1].status(inbound: lab[1].engine.spoolInbound.counts, now: lab[1].clock.monotonicMilliseconds())
        #expect(status.counts["minerLoadFailed"] == 1 && (status.counts["minerUnloaded"] ?? 0) >= 1)
        lab.run(12, every: SpoolEngineLabTests.minute)
        #expect(refusing.loads == 2 && miner().loaded, "the ask after the park found the next attempt due")
        #expect(miner().counts.runs == 1 && lab.heldRuns.count == 1, "a run started")
        lab.endRun(1)
        lab.planes[1].pause(engine: lab[1].engine)
        lab.connect(1)
        lab.run(30, every: SpoolEngineLabTests.minute)
        #expect(refusing.loads == 2, "no load once one committed")
    }

    /// A run's reservation is on disk while it runs, a block deletes the peer's rows, and the run's end charges it nothing.
    @Test func aBlockDeletesThePeersSpendRows() throws {
        let memory = MeshStores.inMemory()
        let lab = try SpoolEngineLabTests.greeted(spool: FakeSpool(powBits: 8, now: EngineFixture.start), bobStores: memory)
        lab.holdsRuns = true
        lab.connect(1)
        lab.run(2)
        let alice = SpoolEngineLabTests.alice.nodeId
        let peerRows = { memory.spoolMiner.spendRows().filter { $0.code == 2 && $0.key == alice.bytes } }
        #expect(peerRows().map(\.spent) == [SpoolPow.maxTries], "the held run's whole range is reserved")
        lab.block(1, alice)
        lab.endRun(1, .cancelled(tried: 65_536))
        #expect(peerRows().isEmpty, "the block took the share's rows")
        #expect(memory.spoolMiner.spendRows().filter { $0.code == 0 }.map(\.spent) == [65_536], "the engine keeps what was hashed")
        #expect(lab.planes[1].miner.budget.spent(peer: alice, now: lab[1].clock.monotonicMilliseconds()) == 0)
    }

    /// The plane's own failed write: a store refusing every reservation's unit leaves the runner with no start, counts the
    /// failure, and parks the scope the shortest park, through ``SpoolLab``'s synchronous driver.
    @Test func aWriteTheStoreRefusesStartsNothingThroughThePlane() throws {
        let memory = MeshStores.inMemory()
        let refusing = RefusingMinerLoads(memory.spoolMiner, refusals: 0, unit: memory.transactor, refusesCharges: true)
        let lab = try SpoolEngineLabTests.greeted(
            spool: FakeSpool(powBits: 8, now: EngineFixture.start), bobStores: memory.replacing(spoolMiner: refusing))
        lab.holdsRuns = true
        lab.connect(1)
        lab.run(2)
        let miner = lab.planes[1].miner
        #expect(miner.counts.storeWriteFailed == 1 && miner.counts.runs == 0 && miner.running == nil)
        let started = lab.runnerActions[1].contains { if case .start = $0 { true } else { false } }
        #expect(lab.heldRuns.isEmpty && !started, "no start reached the runner")
        let scope = try #require(lab.scopes(1).first)
        let parked = try #require(lab.heal(1)?.state(scope.id)?.parkedUntil)
        let now = lab[1].clock.monotonicMilliseconds()
        #expect(parked > now && parked <= now + SpoolSession.minParkMilliseconds)
    }
}

/// A miner store whose first `refusals` loads fail their unit, as a database that cannot be read would, and, with
/// `refusesCharges`, whose every charge fails its unit, as a full disk would. A load is counted at its first statement, the
/// fold.
final class RefusingMinerLoads: SpoolMinerStore {
    private let base: any SpoolMinerStore
    private let unit: any StoreTransactor
    private let counted: Lock<(loads: Int, refusals: Int)>
    private let refusesCharges: Bool

    init(_ base: any SpoolMinerStore, refusals: Int, unit: any StoreTransactor, refusesCharges: Bool = false) {
        self.base = base
        self.unit = unit
        self.refusesCharges = refusesCharges
        counted = Lock((0, refusals))
    }

    var loads: Int { counted.withLock { $0.loads } }

    func fold(intoHour wallHour: Int64, maxSpent: Int64) {
        let refuse = counted.withLock { counted in
            counted.loads += 1
            defer { counted.refusals -= 1 }
            return counted.refusals > 0
        }
        if refuse, let memory = unit as? MemoryTransactor {
            memory.failCurrentUnit()
        }
        base.fold(intoHour: wallHour, maxSpent: maxSpent)
    }

    func prune(wallHour: Int64, days: ClosedRange<Int64>, maxStamps: Int) {
        base.prune(wallHour: wallHour, days: days, maxStamps: maxStamps)
    }

    func spendRows() -> [SpoolMinerSpendRow] { base.spendRows() }
    func stampRows() -> [SpoolMinerStampRow] { base.stampRows() }

    func dropSpend(code: Int64, key: [UInt8], hour: Int64) {
        base.dropSpend(code: code, key: key, hour: hour)
    }

    func dropStamps(scope: [UInt8], day: Int64) {
        base.dropStamps(scope: scope, day: day)
    }

    func charge(_ share: SpoolMinerShare, _ amount: Int64, wallHour: Int64) {
        if refusesCharges, let memory = unit as? MemoryTransactor {
            memory.failCurrentUnit()
        }
        base.charge(share, amount, wallHour: wallHour)
    }

    func refund(_ share: SpoolMinerShare, _ amount: Int64) {
        base.refund(share, amount)
    }

    func forget(_ share: SpoolMinerShare) {
        base.forget(share)
    }

    func record(_ row: SpoolMinerStampRow) {
        base.record(row)
    }

    func evict(scope: [UInt8], day: Int64) {
        base.evict(scope: scope, day: day)
    }
}
