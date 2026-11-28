import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

// v30-message-received-via, the plane a message's first evidence came by, tests here, so `SchemaTests+V29` stays small.

extension SchemaTests {
    @Test func v30AddsOneIntegerAndNothingElse() throws {
        // A code at rest and nothing beside it: no relay, scope or handle, in the row or a new table.
        let before = try SchemaPins.dump(try Self.migrated(upTo: "v29-group-roots"))
        let after = try SchemaPins.dump(try Self.migrated(upTo: "v30-message-received-via"))
        #expect(after.count - before.count == ", receivedVia INTEGER NOT NULL DEFAULT 0".count)
        #expect(after.replacingOccurrences(of: ", receivedVia INTEGER NOT NULL DEFAULT 0", with: "") == before)
    }

    @Test func v30ReadsEveryRowFromV29AsUnknownAndNeverBackfills() throws {
        // knit-next's `MIGRATION_3_4` leaves every row 0 (`KnitMigrations.kt:124-134`), ours and theirs, delivered or not.
        let queue = try Self.migrated(upTo: "v29-group-roots")
        let (me, bob) = (fixtureNodeId(1), fixtureNodeId(2))
        try queue.write { db in
            for (id, sender, recipient, arrived, delivered) in [("theirs", bob, me, 6 as Int64?, false), ("ours", me, bob, nil, true)] {
                try db.execute(
                    sql: """
                        INSERT INTO messages (id, senderId, recipientId, conversationId, body, sentAt, arrivedAt, delivered, pendingKey)
                        VALUES (?, ?, ?, ?, ?, 4, ?, ?, 0)
                        """,
                    arguments: [
                        StoredText.bytes(id), StoredText.bytes(sender.string), StoredText.bytes(recipient.string),
                        StoredText.bytes(bob.string), StoredText.bytes(id), arrived, delivered,
                    ]
                )
            }
        }
        try Schema.migrator.migrate(queue)
        let applied = try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v30-message-received-via") && !applied.contains("v30"), "registered under its name, never a bare v30")
        let codes = try queue.read { db in try Int64.fetchAll(db, sql: "SELECT receivedVia FROM messages") }
        #expect(codes == [0, 0])
        let messages = SQLMessageStore(try KnitDatabase(writer: queue, failures: recordFailure))
        #expect(messages.message("theirs")?.receivedVia == .unknown && messages.message("theirs")?.body == "theirs")
        #expect(messages.message("ours")?.receivedVia == .unknown && messages.message("ours")?.delivered == true)
        #expect(!messages.markDelivered("ours", via: .internet), "a tick flipped before v30 keeps its unknown plane")
        #expect(messages.message("ours")?.receivedVia == .unknown)
    }

    @Test func aStoredPlaneThisBuildDoesNotKnowReadsUnknown() throws {
        // Written straight into SQLite, as a newer build or a hand could: every integer reads, none fails the row or its thread.
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        let messages = SQLMessageStore(database)
        let bob = fixtureNodeId(2)
        for id in ["seven", "negative", "huge", "internet"] {
            messages.insertIfAbsent(
                MessageRecord(
                    id: id, senderId: bob, recipientId: fixtureNodeId(1), conversationId: bob.string, body: id, sentAt: 1, arrivedAt: 2))
        }
        try database.writer.write { db in
            for (id, code) in [("seven", 7), ("negative", -1), ("huge", Int64.max), ("internet", 2)] as [(String, Int64)] {
                try db.execute(sql: "UPDATE messages SET receivedVia = ? WHERE id = ?", arguments: [code, StoredText.bytes(id)])
            }
        }
        #expect(messages.message("seven")?.receivedVia == .unknown)
        #expect(messages.message("negative")?.receivedVia == .unknown)
        #expect(messages.message("huge")?.receivedVia == .unknown)
        #expect(messages.message("internet")?.receivedVia == .internet)
        #expect(messages.messages(in: bob.string).count == 4, "no row fails its thread")
    }

    @Test func aPlaneRefusesTextAndNull() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        try database.writer.write { db in
            let insert = "INSERT INTO messages (id, senderId, conversationId, body, sentAt, delivered, pendingKey, receivedVia)"
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: "\(insert) VALUES (x'01', x'02', x'03', x'', 1, 0, 0, 'internet')")
            }
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: "\(insert) VALUES (x'01', x'02', x'03', x'', 1, 0, 0, NULL)")
            }
            // The same row with a code is taken, so each refusal above is the plane's.
            try db.execute(sql: "\(insert) VALUES (x'01', x'02', x'03', x'', 1, 0, 0, 2)")
        }
    }

    /// A database in memory migrated up to `identifier`.
    private static func migrated(upTo identifier: String) throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: identifier)
        return queue
    }
}
