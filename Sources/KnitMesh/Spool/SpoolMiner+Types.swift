import KnitWire

// The miner's nested types live here so `SpoolMiner.swift` stays inside the lint's lengths.

extension SpoolMiner {
    /// What the runner is told.
    enum Action: Sendable, Equatable {
        /// Hash this job and post its result.
        case start(SpoolMinerJob)
        /// Set the run's stop flag.
        case stop(run: Int64)
        /// Clear it: a request attached again before the runner looked.
        case proceed(run: Int64)
    }

    /// What the plane writes to ``SpoolMinerStore`` after the miner's turn, in order and in one unit (G6a).
    enum Persist: Sendable, Equatable {
        /// Run `run`'s `need` against the engine, `relay` and `peer`, at the wall hour: before the runner starts it.
        case reserve(run: Int64, need: Int64, relay: SpoolRelayHandle, peer: NodeId)
        /// A run ended: its reservation of `need` comes back and its `tried` is charged, to no peer once blocked.
        case settle(need: Int64, tried: Int64, relay: SpoolRelayHandle, peer: NodeId?)
        /// The cache's entry for `key` as it now stands.
        case entry(SpoolMinerCache.Key, SpoolMinerCache.Entry)
        /// The cache evicted `key`.
        case evict(SpoolMinerCache.Key)
        /// `peer` was blocked: its share's rows go.
        case forget(NodeId)
    }

    /// What the miner has done, engine-wide, for `status` and the log.
    struct Counts: Sendable, Equatable {
        /// Runs started, resumed ones included.
        var runs = 0
        /// Runs that found a stamp.
        var found = 0
        /// Runs that covered every counter and found none.
        var exhausted = 0
        /// Runs stopped before they ended.
        var stopped = 0
        /// Runs started from a counter a stopped run reached.
        var resumed = 0
        /// Values answered over budget because the engine's window could not hold the search.
        var overBudget = 0
        /// Values answered over budget because no share of a relay asking for them could.
        var overRelayShare = 0
        /// Values answered over budget because their peer's share could not.
        var overPeerShare = 0
        /// Requests the cache answered with no run.
        var fromCache = 0
        /// Asks for a scope the miner's table no longer carried, not taken (the same batch cancels them).
        var unheldScopes = 0
        /// Values answered over budget, with the shortest park, because no load had committed yet.
        var unloaded = 0
        /// Loads whose unit did not commit.
        var loadFailed = 0
        /// Stored rows a load dropped as no build writes them, or whose stamp failed its check.
        var rowsDropped = 0
        /// Write units that did not commit: the in-memory record still binds this process.
        var storeWriteFailed = 0
    }

    /// A search's value: every request for it is served by one run.
    struct Value: Hashable, Sendable {
        let scope: SpoolID
        let day: Int64
        let bits: Int

        init(_ request: SpoolMiningRequest) {
            scope = request.scope
            day = request.day
            bits = request.bits
        }

        var key: SpoolMinerCache.Key { SpoolMinerCache.Key(scope: scope, day: day) }
    }

    /// The requests a value serves, oldest serial first, and its scope's peer.
    struct Waiting: Sendable {
        var serials: [Int64]
        let peer: NodeId
    }

    /// The run in flight: its value and job, the relay and peer it is charged to, and whether its stop flag is set.
    struct Running: Sendable {
        let value: Value
        let job: SpoolMinerJob
        let relay: SpoolRelayHandle
        let peer: NodeId
        /// The counters reserved on disk for it: its whole range.
        let need: Int64
        /// Whether its end charges `peer`: not once the peer was blocked while it ran.
        var chargesPeer = true
        var stopping = false
        /// Whether a pause set the stop flag, so a stopped result resumes first even when it lands after the resume.
        var stoppedByPause = false
    }

    /// One request's answer, for the plane to hand its heal.
    struct Answer: Sendable, Equatable {
        let request: SpoolMiningRequest
        let answer: SpoolStampAnswer
    }
}
