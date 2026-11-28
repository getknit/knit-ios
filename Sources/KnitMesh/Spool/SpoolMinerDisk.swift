import KnitCrypto
import KnitStore
import KnitWire

/// What a load rebuilt from ``SpoolMinerStore``: the spend window in the monotonic frame, the cache's entries, and how many
/// stored rows it dropped. It mirrors nothing, since it holds peer ids and scope ids.
internal struct SpoolMinerSnapshot: Sendable, CustomReflectable {
    var budget = SpoolMinerBudget()
    var entries: [SpoolMinerCache.Key: SpoolMinerCache.Entry] = [:]
    var dropped = 0

    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The miner's rows at rest (ADR 2026-11.adrq, G6a; this port's own guard, which Kotlin has no counterpart for): how a
/// load reads and checks them, and how the miner's ``SpoolMiner/Persist`` intents become writes. Both run inside a store
/// unit the plane opens (``SpoolPlane/loadMiner(engine:now:)``, ``SpoolPlane/persistMiner(engine:)``), so a load either
/// commits whole, its clamp and its drops included, or reads as not loaded.
internal enum SpoolMinerDisk {
    /// The UTC days a stamp row may hold at `wall`: the ones ``SpoolPow/reusable(stampDay:nowMs:)`` still keeps.
    static func days(wall: Int64) -> ClosedRange<Int64> {
        let today = SpoolPow.utcDay(nowMs: wall)
        let first = SpoolPow.reusable(stampDay: today - 1, nowMs: wall) ? today - 1 : today
        return first...(today + 1)
    }

    /// Reads the store back at `now`, inside the caller's unit. First, in the same unit: every spend row dated past the wall
    /// clock (the clock went back) is folded into the current hour's, so it binds once rather than at every launch; every
    /// row 25 h old or more goes, and so does every stamp row past reuse or past the cache's bound. Then each row is
    /// checked one by one; a row no build writes, or a stamp that fails its hash, is deleted and counted, and never fails
    /// the load. A spend is held to `1...engineCap`.
    static func load(_ store: any SpoolMinerStore, now: SpoolNow) -> SpoolMinerSnapshot {
        let wallHour = SpoolMinerBudget.wallHour(now.wall)
        let days = days(wall: now.wall)
        store.fold(intoHour: wallHour, maxSpent: SpoolMinerBudget.engineCap)
        store.prune(wallHour: wallHour, days: days, maxStamps: SpoolMinerCache.maxEntries)
        var snapshot = SpoolMinerSnapshot()
        var engine: [SpoolMinerBudget.Bucket] = []
        var relays: [SpoolRelayHandle: [SpoolMinerBudget.Bucket]] = [:]
        var peers: [NodeId: [SpoolMinerBudget.Bucket]] = [:]
        for row in store.spendRows() {
            let (expires, overflow) = row.hour.addingReportingOverflow(SpoolMinerBudget.windowHours)
            guard let share = SpoolMinerShare(code: row.code, key: row.key), !overflow, expires > wallHour, row.hour <= wallHour,
                let hour = SpoolMinerBudget.monotonicHour(wallHour: row.hour, now: now)
            else {
                store.dropSpend(code: row.code, key: row.key, hour: row.hour)
                snapshot.dropped += 1
                continue
            }
            let bucket = SpoolMinerBudget.Bucket(hour: hour, spent: min(max(row.spent, 1), SpoolMinerBudget.engineCap))
            switch share {
            case .engine:
                engine.append(bucket)
            case .relay(let number):
                relays[SpoolRelayHandle(number: number), default: []].append(bucket)
            case .peer(let peer):
                peers[peer, default: []].append(bucket)
            }
        }
        snapshot.budget = SpoolMinerBudget(
            engine: SpoolMinerBudget.Record(buckets: engine),
            relays: relays.mapValues(SpoolMinerBudget.Record.init(buckets:)),
            peers: peers.mapValues(SpoolMinerBudget.Record.init(buckets:))
        )
        for row in store.stampRows() {
            guard snapshot.entries.count < SpoolMinerCache.maxEntries, let (key, entry) = entry(row, days: days, wall: now.wall) else {
                store.dropStamps(scope: row.scope, day: row.day)
                snapshot.dropped += 1
                continue
            }
            snapshot.entries[key] = entry
        }
        return snapshot
    }

    /// Writes `persists` in order, inside the caller's unit, at `now`'s wall hour, then prunes both tables, so every write
    /// keeps their bounds.
    static func write(_ persists: [SpoolMiner.Persist], to store: any SpoolMinerStore, now: SpoolNow) {
        let wallHour = SpoolMinerBudget.wallHour(now.wall)
        for persist in persists {
            switch persist {
            case .reserve(_, let need, let relay, let peer):
                for share in shares(relay: relay, peer: peer) where need > 0 {
                    store.charge(share, need, wallHour: wallHour)
                }
            case .settle(let need, let tried, let relay, let peer):
                // The reservation sits in each share's newest row, since nothing charges a share between a run's start and
                // its end; the run's `tried` lands at the hour it ended, as the budget charges it in memory.
                for share in shares(relay: relay, peer: peer) {
                    if need > 0 {
                        store.refund(share, need)
                    }
                    if tried > 0 {
                        store.charge(share, tried, wallHour: wallHour)
                    }
                }
            case .entry(let key, let entry):
                store.record(row(key, entry))
            case .evict(let key):
                store.evict(scope: key.scope.bytes, day: key.day)
            case .forget(let peer):
                store.forget(.peer(peer))
            }
        }
        store.prune(wallHour: wallHour, days: days(wall: now.wall), maxStamps: SpoolMinerCache.maxEntries)
    }

    private static func shares(relay: SpoolRelayHandle, peer: NodeId?) -> [SpoolMinerShare] {
        [.engine, .relay(relay.number)] + (peer.map { [SpoolMinerShare.peer($0)] } ?? [])
    }

    private static func row(_ key: SpoolMinerCache.Key, _ entry: SpoolMinerCache.Entry) -> SpoolMinerStampRow {
        SpoolMinerStampRow(
            scope: key.scope.bytes,
            day: key.day,
            counter: entry.found?.counter,
            bits: entry.found.map { Int64($0.bits) },
            exhaustedBits: entry.exhaustedBits.map(Int64.init),
            reached: Dictionary(uniqueKeysWithValues: entry.reached.map { (Int64($0.key), $0.value) })
        )
    }

    /// The cache entry `row` holds, or `nil` for one no build writes: a scope id that is not 32 bytes, a day past reuse, a
    /// found counter without its bits or outside the search's range, a stamp whose digest lacks the bits it claims (one
    /// hash), exhausted or reached bits above ``SpoolPow/maxBits``, a reached counter outside `1...maxTries`, or nothing.
    private static func entry(
        _ row: SpoolMinerStampRow, days: ClosedRange<Int64>, wall: Int64
    ) -> (SpoolMinerCache.Key, SpoolMinerCache.Entry)? {
        guard let scope = SpoolID(row.scope), days.contains(row.day), SpoolPow.reusable(stampDay: row.day, nowMs: wall) else {
            return nil
        }
        let searchable = Int64(0)...Int64(SpoolPow.maxBits)
        var entry = SpoolMinerCache.Entry()
        switch (row.counter, row.bits) {
        case (nil, nil):
            break
        case (let counter?, let bits?):
            guard (0..<SpoolPow.maxTries).contains(counter), let held = Int(exactly: bits), held >= 0,
                SpoolPow.leadingZeroBits(SpoolPow.digest(scopeId: row.scope, day: row.day, n: counter)) >= held
            else {
                return nil
            }
            entry.found = SpoolMinerCache.Found(counter: counter, bits: held)
        default:
            return nil
        }
        if let exhausted = row.exhaustedBits {
            guard searchable.contains(exhausted) else {
                return nil
            }
            entry.exhaustedBits = Int(exhausted)
        }
        for (bits, counter) in row.reached {
            guard searchable.contains(bits), (1...SpoolPow.maxTries).contains(counter) else {
                return nil
            }
            entry.reached[Int(bits)] = counter
        }
        guard entry.found != nil || entry.exhaustedBits != nil || !entry.reached.isEmpty else {
            return nil
        }
        return (SpoolMinerCache.Key(scope: scope, day: row.day), entry)
    }
}
