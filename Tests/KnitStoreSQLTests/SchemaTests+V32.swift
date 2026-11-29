import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

// v32-contact-requests, the pending intros and the contact requests, tests here, so `SchemaTests+V31` stays small.

extension SchemaTests {
    @Test func v32AddsThreeTablesAndNothingElse() throws {
        let before = try SchemaPins.dump(try Self.migratedV32(upTo: "v31-spool-miner"))
        let after = try SchemaPins.dump(try Self.migratedV32(upTo: "v32-contact-requests"))
        let added = Set(after.components(separatedBy: "\n\n")).subtracting(before.components(separatedBy: "\n\n"))
        #expect(added.count == 3, "three statements, and none before it moved")
        #expect(Set(before.components(separatedBy: "\n\n")).isSubset(of: after.components(separatedBy: "\n\n")))
        for word in ["INDEX", "TRIGGER", "ALTER"] {
            #expect(!added.joined().localizedCaseInsensitiveContains(word), "\(word)")
        }
    }

    @Test func v32KeepsEveryRowFromV31AndStartsWithNoIntroOrRequest() throws {
        let queue = try Self.migratedV32(upTo: "v31-spool-miner")
        let bob = fixtureNodeId(2)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO blocked_nodes (nodeId) VALUES (?)", arguments: [StoredText.bytes(bob.string)])
            try db.execute(
                sql: "INSERT INTO spool_miner_spend (share, key, hour, spent) VALUES (2, ?, 100, 9)", arguments: [Data(bob.bytes)])
        }
        try Schema.migrator.migrate(queue)
        let applied = try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v32-contact-requests") && !applied.contains("v32"), "registered under its name, never a bare v32")
        let database = try KnitDatabase(writer: queue, failures: recordFailure)
        #expect(SQLBlockStore(database).blockedNodeIds() == [bob])
        #expect(SQLSpoolMinerStore(database).spendRows().count == 1)
        let requests = SQLContactRequestStore(database)
        let intros = SQLIntroStore(database)
        #expect(requests.requests().isEmpty && intros.pending().isEmpty)
        requests.record(ContactRequest(peer: bob, firstSeenAt: 5, initEph: [1, 2]))
        #expect(intros.register(bob, at: 6))
        #expect(requests.request(of: bob) == ContactRequest(peer: bob, firstSeenAt: 5, initEph: [1, 2]))
        #expect(intros.pending() == [PendingIntro(peer: bob, registeredAt: 6, sentAt: nil)])
    }

    @Test func theContactTablesRefuseTextKeysNullsAndRealStamps() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        try database.writer.write { db in
            for statement in [
                "INSERT INTO intro_pending (peer, registeredAt) VALUES ('bob', 1)",
                "INSERT INTO intro_pending (peer, registeredAt) VALUES (x'01', NULL)",
                "INSERT INTO intro_pending (peer, registeredAt, sentAt) VALUES (x'01', 1, 1.5)",
                "INSERT INTO contact_requests (peer, firstSeenAt, initEph) VALUES (x'01', 1, NULL)",
                "INSERT INTO contact_requests (peer, firstSeenAt, initEph) VALUES (x'01', 1, 'eph')",
                "INSERT INTO contact_request_dismissals (peer, initEph, dismissedAt) VALUES (x'01', x'02', 'now')",
            ] {
                #expect(throws: DatabaseError.self, "\(statement)") {
                    try db.execute(sql: statement)
                }
            }
            // The same rows with the right types are taken, so each refusal above is the type's.
            try db.execute(sql: "INSERT INTO intro_pending (peer, registeredAt, sentAt) VALUES (x'01', 1, NULL)")
            try db.execute(sql: "INSERT INTO contact_requests (peer, firstSeenAt, initEph) VALUES (x'01', 1, x'02')")
            try db.execute(sql: "INSERT INTO contact_request_dismissals (peer, initEph, dismissedAt) VALUES (x'01', x'02', 3)")
        }
    }

    /// A database in memory migrated up to `identifier`.
    private static func migratedV32(upTo identifier: String) throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: identifier)
        return queue
    }
}
