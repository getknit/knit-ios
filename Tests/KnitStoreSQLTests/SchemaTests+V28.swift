import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

// v28-group-photo-shown, the group photo that is drawn, tests here, so `SchemaTests+V27` stays small.

extension SchemaTests {
    @Test func v28AddsTheShownPhotoNullOnEveryRowAndNeverCopiesTheDecidedOne() throws {
        // Android's `MIGRATION_17_18` backfilled `photoShownHash = photoHash`; this phone never held a group photo's bytes,
        // so every decided photo reads "decided, not shown" and is fetched once (ADR 2026-11.ra3t, item 1).
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: "v27-peer-last-seen")
        let decided = String(repeating: "a", count: BlobHash.length)
        try queue.write { db in
            for (id, photo, clock) in [("g-photo", decided as String?, 40 as Int64?), ("g-bare", nil, nil)] {
                try db.execute(
                    sql: """
                        INSERT INTO groups (groupId, name, createdBy, createdAt, nameUpdatedAt, hasLeft, photoHash, photoUpdatedAt)
                        VALUES (?, ?, ?, 1, 2, 0, ?, ?)
                        """,
                    arguments: [StoredText.bytes(id), StoredText.bytes("Hikers"), StoredText.bytes("c"), StoredText.bytes(photo), clock]
                )
                try db.execute(
                    sql: "INSERT INTO group_members (groupId, nodeId, position, departed) VALUES (?, ?, 0, 0)",
                    arguments: [StoredText.bytes(id), StoredText.bytes("c")]
                )
            }
        }
        try Schema.migrator.migrate(queue)
        let applied = try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v28-group-photo-shown") && !applied.contains("v28"), "registered under its name, never a bare v28")
        let groups = SQLGroupStore(try KnitDatabase(writer: queue, failures: recordFailure))
        let photo = try #require(groups.group("g-photo"))
        #expect(photo.photoHash == decided && photo.photoUpdatedAt == 40 && photo.photoShownHash == nil)
        #expect(photo.name == "Hikers" && photo.members == ["c"])
        #expect(groups.group("g-bare")?.photoShownHash == nil && groups.group("g-bare")?.photoHash == nil)
    }

    @Test func aStoredShownPhotoThatIsNotABlobHashReadsAsNothingShown() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        let groups = SQLGroupStore(database)
        groups.save(GroupRecord(id: "g-1", createdBy: "c", createdAt: 1, roster: [GroupMember(nodeId: "c")]))
        try database.writer.write { db in
            try db.execute(sql: "UPDATE groups SET photoShownHash = ?", arguments: [StoredText.bytes("NOT-A-HASH")])
        }
        #expect(groups.group("g-1") != nil && groups.group("g-1")?.photoShownHash == nil)
    }
}
