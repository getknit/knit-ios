import KnitCrypto
import KnitStore

// The plane's side of the miner (ADR 2026-11.adrq, P4b2 and G6a): its asks, its answers, its load and its writes.

extension SpoolPlane {
    /// After every input (``Mesh/serviceSpool()``): the heals' asks go to the miner, and what it answers at once (the cache,
    /// the budget) goes back to the heals, after their turn and never inside ``run(_:engine:cause:_:)``'s serve, until an
    /// answer raises no ask. Then what the miner persists, in one unit (G6a), so a run's reservation is on disk before its
    /// start reaches the runner; a unit that did not commit withdraws that start, and its answers go back to the heals in
    /// turn. Then the runner's actions. It ends: an answer parks its scope or gives it a stamp, so a scope asks again only
    /// on a later input.
    mutating func serviceMiner(engine: MeshEngine) -> [SpoolMiner.Action] {
        repeat {
            repeat {
                mine(takeMining(), engine: engine)
            } while !mining.isEmpty
            persistMiner(engine: engine)
        } while !mining.isEmpty
        return miner.takeActions()
    }

    /// Hands `asks` to the miner and its answers at once to the heals. An ask that would start a search while the miner is
    /// unloaded tries the load first, at most once per ``SpoolSession/minParkMilliseconds``: the park every unloaded answer
    /// carries, so a scope parked by one failed load finds the next attempt due when it asks again.
    mutating func mine(_ asks: [Mining], engine: MeshEngine) {
        let now = engine.spoolNow
        let asksToMine = asks.contains { if case .mine = $0 { true } else { false } }
        if !miner.loaded, asksToMine, now.monotonic >= minerLoadAt {
            loadMiner(engine: engine, now: now)
        }
        deliver(miner.take(asks, now: now), engine: engine)
    }

    /// Loads the miner's window and cache from the store, in a unit of its own (G6a): only a unit that committed loads it,
    /// so a broken database reads as not loaded, never as an empty budget, and nothing starts until a load commits. Once
    /// loaded it never loads again.
    mutating func loadMiner(engine: MeshEngine, now: SpoolNow) {
        guard !miner.loaded else {
            return
        }
        minerLoadAt = SpoolSession.later(now.monotonic, by: SpoolSession.minParkMilliseconds)
        let store = engine.stores.spoolMiner
        let read = engine.stores.transactor.atomically { () -> SpoolMinerSnapshot? in SpoolMinerDisk.load(store, now: now) }
        if case .committed(let snapshot) = read {
            miner.load(snapshot)
        } else {
            miner.loadFailed()
        }
    }

    /// Writes what the miner persisted since the last take, in one unit, outside every heal's turn (G6a). A unit that did
    /// not commit is not retried: the in-memory record binds this process, and a reservation in it starts nothing.
    mutating func persistMiner(engine: MeshEngine) {
        let persists = miner.takePersists()
        guard !persists.isEmpty else {
            return
        }
        let now = engine.spoolNow
        let store = engine.stores.spoolMiner
        // The body answers how many intents it wrote: any value commits, and only `nil` would abandon.
        let wrote = engine.stores.transactor.atomically { () -> Int? in
            SpoolMinerDisk.write(persists, to: store, now: now)
            return persists.count
        }
        if case .committed = wrote {
            return
        }
        deliver(miner.writeFailed(persists), engine: engine)
    }

    /// The runner's result for `run` (``Mesh/spoolStampMined(_:_:)``).
    mutating func searchEnded(_ run: Int64, _ search: SpoolPow.Search, engine: MeshEngine) {
        endRunIfDue(engine: engine)
        deliver(miner.ended(run: run, search, now: engine.spoolNow), engine: engine)
    }

    mutating func deliver(_ answers: [SpoolMiner.Answer], engine: MeshEngine) {
        for answer in answers {
            stampMined(answer.request, answer.answer, engine: engine)
        }
    }
}

extension MeshEngine {
    /// Both clocks now, as the spool plane reads them.
    var spoolNow: SpoolNow {
        SpoolNow(monotonic: clock.monotonicMilliseconds(), wall: clock.wallMilliseconds())
    }
}
