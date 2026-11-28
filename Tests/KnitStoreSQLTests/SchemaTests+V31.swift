import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

// v31-spool-miner, the stamp miner's spend window and cache, tests here, so `SchemaTests+V30` stays small.

extension SchemaTests {
    @Test func v31AddsThreeTablesAndNothingElse() throws {
        let before = try SchemaPins.dump(try Self.migratedV31(upTo: "v30-message-received-via"))
        let after = try SchemaPins.dump(try Self.migratedV31(upTo: "v31-spool-miner"))
        #expect(after.hasPrefix(before), "no table, index or column before it moved")
        let added = after.dropFirst(before.count)
        #expect(added.components(separatedBy: "CREATE ").count - 1 == 3)
        for word in ["url", "token", "hash", "INDEX", "TRIGGER"] {
            #expect(!added.localizedCaseInsensitiveContains(word), "\(word)")
        }
    }

    @Test func v31KeepsEveryRowFromV30AndStartsWithNoSpendOrStamp() throws {
        let queue = try Self.migratedV31(upTo: "v30-message-received-via")
        let (me, bob) = (fixtureNodeId(1), fixtureNodeId(2))
        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO messages
                        (id, senderId, recipientId, conversationId, body, sentAt, arrivedAt, delivered, pendingKey, receivedVia)
                    VALUES (?, ?, ?, ?, ?, 4, 6, 0, 0, 2)
                    """,
                arguments: [
                    StoredText.bytes("theirs"), StoredText.bytes(bob.string), StoredText.bytes(me.string), StoredText.bytes(bob.string),
                    StoredText.bytes("hi"),
                ]
            )
        }
        try Schema.migrator.migrate(queue)
        let applied = try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v31-spool-miner") && !applied.contains("v31"), "registered under its name, never a bare v31")
        let database = try KnitDatabase(writer: queue, failures: recordFailure)
        #expect(SQLMessageStore(database).message("theirs")?.receivedVia == .internet)
        let miner = SQLSpoolMinerStore(database)
        #expect(miner.spendRows().isEmpty && miner.stampRows().isEmpty)
        miner.charge(.peer(bob), 9, wallHour: 100)
        #expect(miner.spendRows() == [SpoolMinerSpendRow(code: 2, key: bob.bytes, hour: 100, spent: 9)])
    }

    @Test func theMinersTablesRefuseTextKeysNullsAndRealSpend() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        try database.writer.write { db in
            for statement in [
                "INSERT INTO spool_miner_spend (share, key, hour, spent) VALUES (0, 'engine', 1, 1)",
                "INSERT INTO spool_miner_spend (share, key, hour, spent) VALUES (0, NULL, 1, 1)",
                "INSERT INTO spool_miner_spend (share, key, hour, spent) VALUES (0, x'', 1, 1.5)",
                "INSERT INTO spool_miner_stamps (scope, day) VALUES ('scope', 1)",
                "INSERT INTO spool_miner_stamps (scope, day, bits) VALUES (x'01', 1, 'twelve')",
                "INSERT INTO spool_miner_reached (scope, day, bits, counter) VALUES (x'01', 1, 3, NULL)",
            ] {
                #expect(throws: DatabaseError.self, "\(statement)") {
                    try db.execute(sql: statement)
                }
            }
            // The same rows with the right types are taken, so each refusal above is the type's.
            try db.execute(sql: "INSERT INTO spool_miner_spend (share, key, hour, spent) VALUES (0, x'', 1, 1)")
            try db.execute(sql: "INSERT INTO spool_miner_stamps (scope, day) VALUES (x'01', 1)")
            try db.execute(sql: "INSERT INTO spool_miner_reached (scope, day, bits, counter) VALUES (x'01', 1, 3, 4)")
        }
    }

    /// A database in memory migrated up to `identifier`.
    private static func migratedV31(upTo identifier: String) throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: identifier)
        return queue
    }
}
