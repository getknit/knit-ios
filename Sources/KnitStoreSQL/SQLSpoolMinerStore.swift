import Foundation
import GRDB
public import KnitStore

/// The ``SpoolMinerStore`` on SQLite: `spool_miner_spend`, `spool_miner_stamps` and `spool_miner_reached` (schema
/// `v31-spool-miner`), in the main Knit database alone, under its Data Protection class and backup exclusion (ADR
/// 2026-09.nyya). Keys are bytes in `BLOB`s and compare as bytes.
///
/// Every method is a few statements in one transaction outside a store unit, and in a savepoint inside one, where any
/// error, a read's as much as a write's, fails the unit. The miner calls it only inside units. A charge reads its key's
/// newest hour in the same statement it writes, so no charge lands before the newest row, and each merge is one
/// `INSERT … ON CONFLICT DO UPDATE` whose conditions keep what the stored row already knew.
///
/// What a prune, a drop, a forget or an eviction deletes is zeroed in the next write of its page (`secure_delete`,
/// ``KnitDatabase``); the write-ahead log keeps the earlier writes until its next truncating checkpoint, the ratchet sweep's.
public final class SQLSpoolMinerStore: SpoolMinerStore {
    private let database: KnitDatabase

    /// The miner's rows in `database`.
    public init(_ database: KnitDatabase) {
        self.database = database
    }

    public func fold(intoHour wallHour: Int64, maxSpent: Int64) {
        database.write(or: ()) { db in
            try db.execute(
                sql: "UPDATE spool_miner_spend SET spent = min(max(spent, 1), ?) WHERE spent < 1 OR spent > ?",
                arguments: [max(maxSpent, 1), max(maxSpent, 1)]
            )
            // `WHERE` before `ON CONFLICT` keeps the upsert's SELECT unambiguous, as SQLite asks.
            try db.execute(
                sql: """
                    INSERT INTO spool_miner_spend (share, key, hour, spent)
                    SELECT share, key, ?, sum(spent) FROM spool_miner_spend WHERE hour > ? GROUP BY share, key
                    ON CONFLICT(share, key, hour) DO UPDATE SET spent = spent + excluded.spent
                    """,
                arguments: [wallHour, wallHour]
            )
            try db.execute(sql: "DELETE FROM spool_miner_spend WHERE hour > ?", arguments: [wallHour])
        }
    }

    public func prune(wallHour: Int64, days: ClosedRange<Int64>, maxStamps: Int) {
        let (oldest, overflow) = wallHour.subtractingReportingOverflow(SpoolMinerSpendRow.windowHours)
        database.write(or: ()) { db in
            if !overflow {
                try db.execute(sql: "DELETE FROM spool_miner_spend WHERE hour <= ?", arguments: [oldest])
            }
            try db.execute(
                sql: "DELETE FROM spool_miner_stamps WHERE day < ? OR day > ?", arguments: [days.lowerBound, days.upperBound])
            try db.execute(
                sql: """
                    DELETE FROM spool_miner_stamps WHERE rowid NOT IN
                        (SELECT rowid FROM spool_miner_stamps ORDER BY day DESC, scope LIMIT ?)
                    """,
                arguments: [max(maxStamps, 0)]
            )
            try db.execute(
                sql: """
                    DELETE FROM spool_miner_reached WHERE NOT EXISTS
                        (SELECT 1 FROM spool_miner_stamps s WHERE s.scope = spool_miner_reached.scope AND s.day = spool_miner_reached.day)
                    """
            )
        }
    }

    public func spendRows() -> [SpoolMinerSpendRow] {
        database.read(or: []) { db in
            try Row.fetchAll(db, sql: "SELECT share, key, hour, spent FROM spool_miner_spend ORDER BY share, key, hour").map { row in
                SpoolMinerSpendRow(
                    code: try row.decode(Int64.self, forColumn: "share"),
                    key: try row.bytes("key"),
                    hour: try row.decode(Int64.self, forColumn: "hour"),
                    spent: try row.decode(Int64.self, forColumn: "spent")
                )
            }
        }
    }

    public func stampRows() -> [SpoolMinerStampRow] {
        database.read(or: []) { db in
            var reached: [[UInt8]: [Int64: [Int64: Int64]]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT scope, day, bits, counter FROM spool_miner_reached") {
                let scope = try row.bytes("scope")
                let day = try row.decode(Int64.self, forColumn: "day")
                let bits = try row.decode(Int64.self, forColumn: "bits")
                reached[scope, default: [:]][day, default: [:]][bits] = try row.decode(Int64.self, forColumn: "counter")
            }
            return try Row.fetchAll(
                db, sql: "SELECT scope, day, counter, bits, exhaustedBits FROM spool_miner_stamps ORDER BY day DESC, scope"
            ).map { row in
                let scope = try row.bytes("scope")
                let day = try row.decode(Int64.self, forColumn: "day")
                return SpoolMinerStampRow(
                    scope: scope,
                    day: day,
                    counter: try row.decode(Int64?.self, forColumn: "counter"),
                    bits: try row.decode(Int64?.self, forColumn: "bits"),
                    exhaustedBits: try row.decode(Int64?.self, forColumn: "exhaustedBits"),
                    reached: reached[scope]?[day] ?? [:]
                )
            }
        }
    }

    public func dropSpend(code: Int64, key: [UInt8], hour: Int64) {
        database.write(or: ()) { db in
            try db.execute(
                sql: "DELETE FROM spool_miner_spend WHERE share = ? AND key = ? AND hour = ?", arguments: [code, Data(key), hour])
        }
    }

    public func dropStamps(scope: [UInt8], day: Int64) {
        database.write(or: ()) { db in
            try db.execute(sql: "DELETE FROM spool_miner_stamps WHERE scope = ? AND day = ?", arguments: [Data(scope), day])
            try db.execute(sql: "DELETE FROM spool_miner_reached WHERE scope = ? AND day = ?", arguments: [Data(scope), day])
        }
    }

    public func charge(_ share: SpoolMinerShare, _ amount: Int64, wallHour: Int64) {
        let key = Data(share.key)
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    INSERT INTO spool_miner_spend (share, key, hour, spent)
                    VALUES (?, ?, max(?, coalesce((SELECT max(hour) FROM spool_miner_spend WHERE share = ? AND key = ?), ?)), ?)
                    ON CONFLICT(share, key, hour) DO UPDATE SET spent = spent + excluded.spent
                    """,
                arguments: [share.code, key, wallHour, share.code, key, wallHour, amount]
            )
        }
    }

    public func refund(_ share: SpoolMinerShare, _ amount: Int64) {
        let key = Data(share.key)
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    UPDATE spool_miner_spend SET spent = spent - ?
                    WHERE share = ? AND key = ? AND hour = (SELECT max(hour) FROM spool_miner_spend WHERE share = ? AND key = ?)
                    """,
                arguments: [amount, share.code, key, share.code, key]
            )
            try db.execute(
                sql: "DELETE FROM spool_miner_spend WHERE share = ? AND key = ? AND spent <= 0", arguments: [share.code, key])
        }
    }

    public func forget(_ share: SpoolMinerShare) {
        database.write(or: ()) { db in
            try db.execute(sql: "DELETE FROM spool_miner_spend WHERE share = ? AND key = ?", arguments: [share.code, Data(share.key)])
        }
    }

    public func record(_ row: SpoolMinerStampRow) {
        let scope = Data(row.scope)
        database.write(or: ()) { db in
            // Every right-hand side reads the stored row as it was, so `counter` and `bits` move together.
            try db.execute(
                sql: """
                    INSERT INTO spool_miner_stamps (scope, day, counter, bits, exhaustedBits) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(scope, day) DO UPDATE SET
                        counter = CASE WHEN excluded.bits IS NOT NULL AND (bits IS NULL OR excluded.bits > bits)
                            THEN excluded.counter ELSE counter END,
                        bits = CASE WHEN excluded.bits IS NOT NULL AND (bits IS NULL OR excluded.bits > bits)
                            THEN excluded.bits ELSE bits END,
                        exhaustedBits = CASE WHEN excluded.exhaustedBits IS NULL THEN exhaustedBits
                            WHEN exhaustedBits IS NULL THEN excluded.exhaustedBits
                            ELSE min(exhaustedBits, excluded.exhaustedBits) END
                    """,
                arguments: [scope, row.day, row.counter, row.bits, row.exhaustedBits]
            )
            for (bits, counter) in row.reached.sorted(by: { $0.key < $1.key }) {
                try db.execute(
                    sql: """
                        INSERT INTO spool_miner_reached (scope, day, bits, counter) VALUES (?, ?, ?, ?)
                        ON CONFLICT(scope, day, bits) DO UPDATE SET counter = max(counter, excluded.counter)
                        """,
                    arguments: [scope, row.day, bits, counter]
                )
            }
        }
    }

    public func evict(scope: [UInt8], day: Int64) {
        dropStamps(scope: scope, day: day)
    }
}
