import KnitCrypto
import KnitStore
import KnitWire

/// What stamp searches may spend (ADR 2026-11.adrq, P4b2, this port's own rule): counters hashed over a rolling 24 h on the
/// monotonic clock, charged with each run's `tried`, for the engine and for each relay and each peer (``SpoolScope/peer``).
/// The engine holds at most 2^29 counters, one relay 2^28 and one peer 2^27, so one relay or one peer can spend at most half
/// or a quarter of what the engine allows, and a peer's charge outlives its scopes leaving the table.
///
/// Each record keeps one bucket per hour. A charge counts in its hour's bucket and the 24 after it, so it leaves no sooner
/// than 24 h after it was made: the record never drops charge early. Expired buckets go before each charge, which keeps at
/// most 25, since a charge never lands before the newest bucket. A record or a relay or peer whose window holds nothing is
/// dropped, so the maps hold only who spent in the window; every peer here was in the scope table when its run started.
///
/// **At rest (G6a).** The buckets here are monotonic hours, and the monotonic clock starts at 0 with the process, so the
/// rows on disk (``SpoolMinerStore``) are wall-clock UTC hours, and a load maps each into this frame conservatively
/// (``monotonicHour(wallHour:now:)``): a stored charge never leaves earlier than it would have in the process that made it.
/// A clock set forward frees the window early; the budget guards this phone's own CPU, not against a peer. A blocked peer's
/// share is forgotten here and on disk (``forget(peer:)``).
internal struct SpoolMinerBudget: Sendable, Equatable {
    /// The engine's counters in the window: eight full searches.
    static let engineCap: Int64 = 1 << 29
    /// One relay's: four full searches.
    static let relayCap: Int64 = 1 << 28
    /// One peer's: two full searches.
    static let peerCap: Int64 = 1 << 27
    /// A bucket's span.
    static let hourMilliseconds: Int64 = 3_600_000
    /// The hours a charge counts in: its own and the 24 after it, as the rows at rest count them.
    static let windowHours: Int64 = SpoolMinerSpendRow.windowHours

    /// Which share a search did not fit, the first in this order.
    enum Share: Sendable, Equatable {
        case engine
        case relay
        case peer
    }

    /// One hour's charge.
    struct Bucket: Sendable, Equatable {
        let hour: Int64
        var spent: Int64
    }

    /// One share's buckets, oldest first.
    struct Record: Sendable, Equatable {
        private(set) var buckets: [Bucket] = []

        init() {
            // No charge yet.
        }

        /// A record holding `buckets`, sorted oldest first: what a load builds from one key's rows. No two share an hour:
        /// the rows' wall hours are distinct (the table's key), the mapping adds one offset to each, and after the load's
        /// fold every row is at or before the wall clock's hour, whose mapping is at most the hour after `now`'s, so the
        /// hold in ``monotonicHour(wallHour:now:)`` never folds two together.
        init(buckets: [Bucket]) {
            self.buckets = buckets.sorted { $0.hour < $1.hour }
        }

        /// The counters spent in the window that holds `hour`.
        func spent(at hour: Int64) -> Int64 {
            buckets.filter { hour < $0.hour + SpoolMinerBudget.windowHours }.reduce(0) { $0 + $1.spent }
        }

        /// Charges `amount` to `hour`, or to the newest bucket when that is no older, after dropping what expired.
        mutating func charge(_ amount: Int64, at hour: Int64) {
            buckets.removeAll { hour >= $0.hour + SpoolMinerBudget.windowHours }
            if let last = buckets.indices.last, buckets[last].hour >= hour {
                buckets[last].spent += amount
            } else {
                buckets.append(Bucket(hour: hour, spent: amount))
            }
        }

        /// The hour at whose start this record, under `cap`, holds `need` more counters, or `nil` when it holds them now:
        /// the hour the oldest buckets that free enough leave the window.
        func freesAt(need: Int64, cap: Int64, hour: Int64) -> Int64? {
            let live = buckets.filter { hour < $0.hour + SpoolMinerBudget.windowHours }
            let deficit = live.reduce(0) { $0 + $1.spent } + need - cap
            guard deficit > 0 else {
                return nil
            }
            // `need` is at most a full search, which every cap holds, so the live buckets always free enough.
            var freed: Int64 = 0
            var at = hour
            for bucket in live where freed < deficit {
                freed += bucket.spent
                at = bucket.hour + SpoolMinerBudget.windowHours
            }
            return at
        }
    }

    private(set) var engine = Record()
    private(set) var relays: [SpoolRelayHandle: Record] = [:]
    private(set) var peers: [NodeId: Record] = [:]

    init() {
        // Nothing spent.
    }

    /// The window a load rebuilt from the rows on disk, each already in the monotonic frame.
    init(engine: Record, relays: [SpoolRelayHandle: Record], peers: [NodeId: Record]) {
        self.engine = engine
        self.relays = relays
        self.peers = peers
    }

    /// The wall-clock UTC hour since the epoch `wall` falls in, by floor division, as the rows on disk count.
    static func wallHour(_ wall: Int64) -> Int64 {
        let (quotient, remainder) = wall.quotientAndRemainder(dividingBy: hourMilliseconds)
        return remainder < 0 ? quotient - 1 : quotient
    }

    /// The monotonic hour a row stored at `wallHour` charges at `now`, or `nil` when the arithmetic overflows (a row no
    /// build writes). Mapped conservatively, in hours: with `offset` the monotonic clock's lead on the wall clock, the row
    /// leaves the window at wall hour `wallHour + 25`, which is monotonic `(wallHour + 25) * H + offset`, so its bucket is
    /// `wallHour + ceil(offset / H)`, which leaves no earlier, whatever the two clocks' hour boundaries. Held to the hour
    /// after `now`'s, so no row charges further ahead than a charge made now could. A millisecond instant is never passed
    /// through ``hour(_:)``, which truncates toward zero.
    static func monotonicHour(wallHour: Int64, now: SpoolNow) -> Int64? {
        let (offset, offsetOverflow) = now.monotonic.subtractingReportingOverflow(now.wall)
        guard !offsetOverflow else {
            return nil
        }
        let (quotient, remainder) = offset.quotientAndRemainder(dividingBy: hourMilliseconds)
        let lead = remainder > 0 ? quotient + 1 : quotient
        let (mapped, mappedOverflow) = wallHour.addingReportingOverflow(lead)
        guard !mappedOverflow else {
            return nil
        }
        return min(mapped, hour(now.monotonic) + 1)
    }

    /// The hour a monotonic instant falls in. The monotonic clock counts up from 0.
    static func hour(_ monotonic: Int64) -> Int64 {
        monotonic / hourMilliseconds
    }

    /// The engine's counters in the window at `now`.
    func spent(now: Int64) -> Int64 {
        engine.spent(at: Self.hour(now))
    }

    /// `relay`'s counters in the window at `now`.
    func spent(relay: SpoolRelayHandle, now: Int64) -> Int64 {
        relays[relay]?.spent(at: Self.hour(now)) ?? 0
    }

    /// `peer`'s counters in the window at `now`.
    func spent(peer: NodeId, now: Int64) -> Int64 {
        peers[peer]?.spent(at: Self.hour(now)) ?? 0
    }

    /// The hour `relay`'s share holds `need` more counters at `now`, or `nil` when it holds them now.
    func relayFreesAt(_ relay: SpoolRelayHandle, need: Int64, now: Int64) -> Int64? {
        relays[relay]?.freesAt(need: need, cap: Self.relayCap, hour: Self.hour(now))
    }

    /// Charges one run's `tried` to the engine, `relay` and `peer` at `now`; to no peer when the run's peer was blocked
    /// while it ran (``forget(peer:)``).
    mutating func charge(_ tried: Int64, relay: SpoolRelayHandle, peer: NodeId?, now: Int64) {
        let hour = Self.hour(now)
        engine.charge(tried, at: hour)
        relays[relay, default: Record()].charge(tried, at: hour)
        if let peer {
            peers[peer, default: Record()].charge(tried, at: hour)
        }
        relays = relays.filter { $0.value.spent(at: hour) > 0 }
        peers = peers.filter { $0.value.spent(at: hour) > 0 }
    }

    /// Drops `peer`'s share: the peer was blocked, so its scopes left the table and nothing mines for it, and its share
    /// frees at no cost. The engine's window and the relays' shares keep what its runs spent.
    mutating func forget(peer: NodeId) {
        peers[peer] = nil
    }

    /// Whether a search of `need` counters for `relay` and `peer` fits at `now`: `nil` when the engine and both shares hold
    /// it, otherwise the first share that does not and how long until every short one does, held to the shortest park and
    /// a day. A relay or peer with no record has spent nothing, and `need` is at most a full search, which every cap holds.
    func shortfall(need: Int64, relay: SpoolRelayHandle, peer: NodeId, now: Int64) -> (share: Share, parkMilliseconds: Int64)? {
        let hour = Self.hour(now)
        let frees: [(Share, Int64?)] = [
            (.engine, engine.freesAt(need: need, cap: Self.engineCap, hour: hour)),
            (.relay, relays[relay]?.freesAt(need: need, cap: Self.relayCap, hour: hour)),
            (.peer, peers[peer]?.freesAt(need: need, cap: Self.peerCap, hour: hour)),
        ]
        let short = frees.compactMap { share, at in at.map { (share, $0) } }
        guard let first = short.first, let latest = short.map(\.1).max() else {
            return nil
        }
        // Counted from the hour's start and held to a window, so no clock value overflows it, a clock that ran back included.
        let wait = min(latest - hour, Self.windowHours) * Self.hourMilliseconds - now % Self.hourMilliseconds
        return (first.0, min(max(wait, SpoolSession.minParkMilliseconds), SpoolPow.dayMilliseconds))
    }
}
