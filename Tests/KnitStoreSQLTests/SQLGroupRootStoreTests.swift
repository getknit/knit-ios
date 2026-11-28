import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import Testing

@testable import KnitStoreSQL

/// What the SQL root store adds to the contract `GroupRootStoreTests` runs over every kind: the upsert updates the row where
/// it sits (`GroupRootDaoTest`'s rowid check, knit-next `data/ratchet/GroupRootDaoTest.kt:21-31` at `989abec66`); a read the
/// database cannot answer fails the unit it ran in, and outside one answers nothing and reports; a write it refuses fails
/// its unit and undoes the rest.
@Suite struct SQLGroupRootStoreTests {
    private static let group = "group-1"

    private static let full = GroupRootRecord(
        groupId: group,
        root: [UInt8](repeating: 7, count: 32),
        version: 2,
        minter: "minter-2",
        prevRoot: [UInt8](repeating: 6, count: 32),
        prevVersion: 1,
        prevExpiresAt: 9000,
        firstEligibleAt: 60,
        remintDueAt: 70
    )

    @Test func aSecondWriteForTheSameGroupUpdatesItWhereItSits() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        let store = SQLGroupRootStore(database)
        store.upsert(GroupRootRecord(groupId: Self.group, firstEligibleAt: 50))
        let before = try rowid(in: database)
        store.upsert(Self.full)
        store.markEligible(Self.group, at: 99)
        store.markRemintDue(Self.group, at: 99)
        #expect(store.find(Self.group) == Self.full)
        #expect(try rowid(in: database) == before, "updated where it sat, not deleted and inserted again")
    }

    /// A minter that does not read back as UTF-8, which only a damaged file holds, fails the read: inside a unit it fails
    /// the unit, so no caller decides on "no row"; outside one it answers nothing and is reported.
    @Test func aReadTheDatabaseCannotAnswerFailsItsUnit() throws {
        let failures = Failures()
        let database = try KnitDatabase.inMemory(failures: failures.record)
        let store = SQLGroupRootStore(database)
        store.upsert(Self.full)
        try database.writer.write { db in
            try db.execute(sql: "UPDATE group_roots SET minter = ?", arguments: [Data([0xFF, 0xFE])])
        }
        let inUnit = database.atomically { () -> String? in
            store.find(Self.group) == nil ? "no row" : "a row"
        }
        #expect(inUnit == .failed)
        #expect(failures.count == 1)
        #expect(store.find(Self.group) == nil && store.all().isEmpty)
        #expect(failures.count == 3, "each read outside a unit reports its own error")
    }

    @Test func aWriteTheDatabaseRefusesFailsItsUnitAndUndoesTheRest() throws {
        let failures = Failures()
        let database = try KnitDatabase.inMemory(failures: failures.record)
        let store = SQLGroupRootStore(database)
        store.upsert(Self.full)
        try database.writer.writeWithoutTransaction { db in
            try db.execute(
                sql: "CREATE TEMP TRIGGER refuseRoots BEFORE UPDATE ON main.group_roots BEGIN SELECT RAISE(ABORT, 'disk full'); END"
            )
        }
        let outcome = database.atomically { () -> String? in
            store.markEligible("other", at: 5)
            store.sweep(now: 10_000)
            return "swept"
        }
        #expect(outcome == .failed)
        #expect(store.find(Self.group) == Self.full && store.find("other") == nil, "the stamp went with the refused sweep")
        #expect(failures.count == 1)
    }

    private func rowid(in database: KnitDatabase) throws -> Int64? {
        try database.writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT rowid FROM group_roots WHERE groupId = ?", arguments: [StoredText.bytes(Self.group)])
        }
    }
}
