import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

// v29-group-roots, each group's shared spool root, tests here, so `SchemaTests+V28` stays small.

extension SchemaTests {
    @Test func v29KeepsTheGroupRatchetsRowsAndStartsWithNoRoots() throws {
        // knit-next's `migrate 2 to 3 preserves existing rows and adds the group-roots schema` (`KnitDatabaseMigrationTest.kt:142`):
        // a database that already holds group state keeps it, holds no root, and takes a row that holds only the grace clock.
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: "v28-group-photo-shown")
        let member = fixtureNodeId(1)
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO group_key_sends (groupId, memberId, sentEpoch, sentAt, ackedEpoch, ackedAt) VALUES (?, ?, 3, 10, 3, 11)",
                arguments: [StoredText.bytes("g-1"), StoredText.bytes(member.string)]
            )
        }
        try Schema.migrator.migrate(queue)
        let applied = try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v29-group-roots") && !applied.contains("v29"), "registered under its name, never a bare v29")
        let database = try KnitDatabase(writer: queue, failures: recordFailure)
        #expect(SQLGroupRatchetStore(database).keySend("g-1", member: member)?.sentEpoch == 3)
        let roots = SQLGroupRootStore(database)
        #expect(roots.all().isEmpty)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO group_roots (groupId, firstEligibleAt) VALUES (?, 42)", arguments: [StoredText.bytes("g-1")])
        }
        #expect(roots.find("g-1") == GroupRootRecord(groupId: "g-1", firstEligibleAt: 42), "every other column takes its default")
    }

    @Test func aRootRowRefusesATextGroupIdAndANullOne() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        try database.writer.write { db in
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: "INSERT INTO group_roots (groupId) VALUES ('g-1')")
            }
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: "INSERT INTO group_roots (groupId) VALUES (NULL)")
            }
        }
    }
}
