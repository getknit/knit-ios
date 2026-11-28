import KnitStore
import Testing

@testable import KnitMesh

/// The miner's store in memory under a unit of its own (ADR 2026-11.adrq, G6a): a bench writes what its miner persisted,
/// and a fresh bench loads it back, as the plane's ``SpoolPlane/persistMiner(engine:)`` and
/// ``SpoolPlane/loadMiner(engine:now:)`` do.
final class MinerRest {
    let store = MemorySpoolMinerStore()
    let unit: MemoryTransactor

    init() {
        unit = MemoryTransactor(stores: [store])
    }

    /// Writes what `bench`'s miner persisted since the last take, at the bench's clock. Answers whether the unit committed.
    @discardableResult
    func persist(_ bench: inout MinerBench) -> Bool {
        let persists = bench.miner.takePersists()
        let now = bench.now
        let wrote = unit.atomically { () -> Int? in
            SpoolMinerDisk.write(persists, to: store, now: now)
            return persists.count
        }
        return wrote == .committed(persists.count)
    }

    /// What a load at `now` reads back, in its own unit.
    func load(now: SpoolNow) -> SpoolMinerSnapshot? {
        if case .committed(let snapshot) = unit.atomically({ () -> SpoolMinerSnapshot? in SpoolMinerDisk.load(store, now: now) }) {
            return snapshot
        }
        return nil
    }

    /// A bench over `scopes` as a relaunch makes it: its clock at `now`, its miner loaded from this store.
    func relaunch(_ scopes: [UInt8], peers: [UInt8]? = nil, now: SpoolNow) throws -> MinerBench {
        var bench = MinerBench(scopes, peers: peers, loaded: false)
        bench.now = now
        bench.miner.load(try #require(load(now: now)))
        return bench
    }

    /// The rows of `share` on disk, by wall hour.
    func spend(_ share: SpoolMinerShare) -> [Int64: Int64] {
        Dictionary(
            uniqueKeysWithValues: store.spendRows().filter { $0.code == share.code && $0.key == share.key }.map { ($0.hour, $0.spent) })
    }
}

extension MinerBench {
    /// The bench's clock moved by `monotonic` and `wall` milliseconds apart, as across a relaunch.
    func later(monotonic: Int64, wall: Int64) -> SpoolNow {
        SpoolNow(monotonic: monotonic, wall: now.wall + wall)
    }

    /// The wall hour the bench's clock is in.
    var wallHour: Int64 { SpoolMinerBudget.wallHour(now.wall) }
}
