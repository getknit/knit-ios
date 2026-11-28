import Foundation
import GRDB
public import KnitStore

/// The ``GroupRootStore`` on SQLite: `group_roots` (schema `v29-group-roots`), with `GroupRootDao`'s statements (knit-next
/// `data/ratchet/GroupRootDao.kt:14-77` at `989abec66`). The group id and the minter are their UTF-8 bytes in a `BLOB`
/// (``StoredText``), so ids compare by their bytes and read back whole (ADR 2026-09.jc2x).
///
/// Every write is one statement, so none leaves a window between a read and a write, inside a unit or out: the upsert is
/// `INSERT … ON CONFLICT(groupId) DO UPDATE`, as Android's DAO spells it, and the two stamps that never move once set
/// are a conditional upsert and a conditional update with `GroupRootRepository`'s conditions (`GroupRootRepository.kt:39-58`),
/// where Kotlin reads the row first. Each runs in a transaction of its own outside a store unit, and in a savepoint
/// inside one, where any error, a read's as much as a write's, fails the unit.
///
/// What a purge or the sweep deletes is zeroed in the next write of its page (`secure_delete`, ``KnitDatabase``). The
/// write-ahead log keeps a root's earlier writes until the ratchet sweep's truncating checkpoint, which this store's sweep
/// joins when its caller runs it in that sweep's unit (``SQLRatchetStore/truncateLog(_:reporting:)``; ADR 2026-09.nyya,
/// amended 2026-10-15). Between sweeps the log or the file can hold a root a rotation retired or a purge deleted, as
/// ``SQLGroupRatchetStore``'s files can hold a chain key.
public final class SQLGroupRootStore: GroupRootStore {
    private static let columns = "groupId, root, version, minter, prevRoot, prevVersion, prevExpiresAt, firstEligibleAt, remintDueAt"

    private let database: KnitDatabase

    /// The group roots in `database`.
    public init(_ database: KnitDatabase) {
        self.database = database
    }

    public func find(_ group: String) -> GroupRootRecord? {
        database.read(or: nil) { db in
            try Row.fetchOne(
                db, sql: "SELECT \(Self.columns) FROM group_roots WHERE groupId = ?", arguments: [StoredText.bytes(group)]
            ).map(Self.record)
        }
    }

    public func all() -> [GroupRootRecord] {
        database.read(or: []) { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM group_roots ORDER BY groupId").map(Self.record)
        }
    }

    public func upsert(_ record: GroupRootRecord) {
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    INSERT INTO group_roots (\(Self.columns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(groupId) DO UPDATE SET
                        root = excluded.root, version = excluded.version, minter = excluded.minter,
                        prevRoot = excluded.prevRoot, prevVersion = excluded.prevVersion, prevExpiresAt = excluded.prevExpiresAt,
                        firstEligibleAt = excluded.firstEligibleAt, remintDueAt = excluded.remintDueAt
                    """,
                arguments: [
                    StoredText.bytes(record.groupId), record.root.map { Data($0) }, record.version, StoredText.bytes(record.minter),
                    record.prevRoot.map { Data($0) }, record.prevVersion, record.prevExpiresAt, record.firstEligibleAt,
                    record.remintDueAt,
                ]
            )
        }
    }

    public func markEligible(_ group: String, at: Int64) {
        // A new row takes every other column's default: no root, version 0, no minter, no other clock.
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    INSERT INTO group_roots (groupId, firstEligibleAt) VALUES (?, ?)
                    ON CONFLICT(groupId) DO UPDATE SET firstEligibleAt = excluded.firstEligibleAt WHERE firstEligibleAt <= 0
                    """,
                arguments: [StoredText.bytes(group), at]
            )
        }
    }

    public func markRemintDue(_ group: String, at: Int64) {
        database.write(or: ()) { db in
            try db.execute(
                sql: "UPDATE group_roots SET remintDueAt = ? WHERE groupId = ? AND root IS NOT NULL AND remintDueAt <= 0",
                arguments: [max(at, 1), StoredText.bytes(group)]
            )
        }
    }

    public func purge(_ group: String) {
        database.write(or: ()) { db in
            try db.execute(sql: "DELETE FROM group_roots WHERE groupId = ?", arguments: [StoredText.bytes(group)])
        }
    }

    public func sweep(now: Int64) {
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    UPDATE group_roots SET prevRoot = NULL, prevVersion = 0, prevExpiresAt = 0
                    WHERE prevExpiresAt != 0 AND prevExpiresAt <= ?
                    """,
                arguments: [now]
            )
        }
    }

    private static func record(_ row: Row) throws -> GroupRootRecord {
        GroupRootRecord(
            groupId: try row.text("groupId"),
            root: try row.optionalBytes("root"),
            version: try row.decode(Int.self, forColumn: "version"),
            minter: try row.text("minter"),
            prevRoot: try row.optionalBytes("prevRoot"),
            prevVersion: try row.decode(Int.self, forColumn: "prevVersion"),
            prevExpiresAt: try row.decode(Int64.self, forColumn: "prevExpiresAt"),
            firstEligibleAt: try row.decode(Int64.self, forColumn: "firstEligibleAt"),
            remintDueAt: try row.decode(Int64.self, forColumn: "remintDueAt")
        )
    }
}
