import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

// v33-post-quantum, the peers' post-quantum columns, the kept `pqkeys` frames and the sessions' five columns, tests here, so
// `SchemaTests+V32` stays small.

extension SchemaTests {
    @Test func v33AddsTwoTablesAndColumnsToThreeAndMovesNothingElse() throws {
        let before = try SchemaPins.dump(try Self.migratedV33(upTo: "v32-contact-requests")).components(separatedBy: "\n\n")
        let after = try SchemaPins.dump(try Self.migratedV33(upTo: "v33-post-quantum")).components(separatedBy: "\n\n")
        let added = Set(after).subtracting(before)
        let changed = Set(before).subtracting(after)
        #expect(added.count == 5 && changed.count == 3, "two new tables, and three tables' columns")
        for old in changed {
            // A table that gained columns keeps every one it had, in place: its old statement, less its close, starts the new.
            let kept = try #require(old.components(separatedBy: ") STRICT;").first)
            #expect(added.contains { $0.hasPrefix(kept) }, "\(old.prefix(40))")
            #expect(["table peers\n", "table own_profile\n", "table ratchet_sessions\n"].contains { old.hasPrefix($0) })
        }
        for word in ["INDEX", "TRIGGER"] {
            #expect(!added.joined().localizedCaseInsensitiveContains(word), "\(word)")
        }
    }

    /// Rows written under v21, v28 and v32 come through v33 whole, with no post-quantum pin, no frame kept, and the
    /// undecryptable floor's stamp filled from `lastResetSentAt`: every reset before v33 was a real one (the `pqxdh`
    /// contract, §9, revision 3).
    @Test(arguments: ["v21", "v28-group-photo-shown", "v32-contact-requests"])
    func v33KeepsEveryPeerProfileAndSessionAndFillsTheFloorsStamp(from identifier: String) throws {
        let queue = try Self.migratedV33(upTo: identifier)
        let bob = fixtureNodeId(2)
        try queue.write { db in try Self.writeV33Rows(of: bob, in: db) }
        try Schema.migrator.migrate(queue)
        let applied = try queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v33-post-quantum") && !applied.contains("v33"), "registered under its name, never a bare v33")
        let database = try KnitDatabase(writer: queue, failures: recordFailure)
        let peers = SQLPeerStore(database)
        let row = try #require(peers.peer(bob))
        #expect(row.name == "Bob" && row.capabilities == 351 && row.prekey?.id == 3)
        #expect(peers.postQuantum(of: bob) == .row(.nothingHeld) && !peers.holdsPostQuantumPin())
        #expect(peers.pqKeysFrame(of: bob) == nil && peers.pqKeysFrameEntries().isEmpty)
        let profiles = SQLOwnProfileStore(database)
        let own = try #require(profiles.loadIfReadable())
        #expect(own.name == "Alice" && own.prekeyId == 2 && own.pqv == nil)
        #expect(profiles.keptPqKeys() == .absent)
        let ratchet = SQLRatchetStore(database)
        let session = try #require(ratchet.session(bob))
        #expect(session.lastResetSentAt == 5000 && session.lastUnreadableResetAt == 5000, "the floor already running carries over")
        #expect(!session.postQuantum && !session.previousPostQuantum && session.kpkid == nil && session.kct == nil)
        // The row's next write, a seal's, names every column, so the stamp survives it (the crypto design pass, B1).
        var sealed = session
        sealed.sendCount += 1
        ratchet.commitSend(sealed, newLocalEpoch: nil)
        #expect(ratchet.session(bob) == sealed && ratchet.session(bob)?.lastUnreadableResetAt == 5000)
    }

    @Test func thePostQuantumTablesAndColumnsRefuseTheWrongTypes() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        try database.writer.write { db in
            for statement in [
                "INSERT INTO pqkeys_frames (nodeId, version, signed, sig, storedAt) VALUES ('bob', 1, x'01', x'02', 3)",
                "INSERT INTO pqkeys_frames (nodeId, version, signed, sig, storedAt) VALUES (x'01', 1.5, x'01', x'02', 3)",
                "INSERT INTO pqkeys_frames (nodeId, version, signed, sig, storedAt) VALUES (x'01', 1, 'signed', x'02', 3)",
                "INSERT INTO pqkeys_frames (nodeId, version, signed, sig, storedAt) VALUES (x'01', 1, x'01', NULL, 3)",
                "INSERT INTO own_pqkeys_frame (slot, version, sig, signed) VALUES (1, 1, x'01', x'02')",
                "INSERT INTO own_pqkeys_frame (slot, version, sig, signed) VALUES (0, 'v', x'01', x'02')",
                "INSERT INTO own_pqkeys_frame (slot, version, sig, signed, wrapperSentAt) VALUES (0, 1, x'01', x'02', 'now')",
                "INSERT INTO own_pqkeys_frame (slot, version, sig, signed, floodPending) VALUES (0, 1, x'01', x'02', NULL)",
                "INSERT INTO peers (nodeId, name, status, publicKey, updatedAt, verified, openToChat, pqIdentityKey) "
                    + "VALUES (x'01', x'', x'', x'', 1, 0, 0, 'key')",
                "INSERT INTO peers (nodeId, name, status, publicKey, updatedAt, verified, openToChat, pqKeysVersion) "
                    + "VALUES (x'01', x'', x'', x'', 1, 0, 0, NULL)",
            ] {
                #expect(throws: DatabaseError.self, "\(statement)") {
                    try db.execute(sql: statement)
                }
            }
            // The same rows with the right types are taken, so each refusal above is the type's.
            try db.execute(sql: "INSERT INTO pqkeys_frames (nodeId, version, signed, sig, storedAt) VALUES (x'01', 1, x'01', x'02', 3)")
            try db.execute(sql: "INSERT INTO own_pqkeys_frame (slot, version, sig, signed) VALUES (0, 1, x'01', x'02')")
            try db.execute(
                sql: "INSERT INTO peers (nodeId, name, status, publicKey, updatedAt, verified, openToChat, pqIdentityKey) "
                    + "VALUES (x'01', x'', x'', x'', 1, 0, 0, x'02')")
        }
    }

    /// A peer with a prekey and capabilities, our profile, and a session whose reset went at 5000, in the columns every
    /// schema from v21 to v32 has.
    private static func writeV33Rows(of bob: NodeId, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO peers (nodeId, name, status, publicKey, capabilities, updatedAt, verified, openToChat, prekeyId,
                    prekeyPub, prekeySig) VALUES (?, ?, ?, ?, 351, 5, 0, 1, 3, ?, ?)
                """,
            arguments: [
                StoredText.bytes(bob.string), StoredText.bytes("Bob"), StoredText.bytes(""), StoredText.bytes("key"),
                Data(fixtureBytes(32, seed: 1)), Data(fixtureBytes(64, seed: 2)),
            ]
        )
        try db.execute(
            sql: """
                INSERT INTO own_profile (slot, name, status, openToChat, version, publishedAt, prekeyId, capabilities)
                VALUES (0, ?, ?, 0, 4, 6, 2, 351)
                """,
            arguments: [StoredText.bytes("Alice"), StoredText.bytes("")]
        )
        try db.execute(
            sql: """
                INSERT INTO ratchet_sessions (peerId, confirmed, weAreInitiator, root, prevRoot, prevRootWeAreInitiator,
                    prevRootExpiresAt, establishedAt, initEphPub, initPkid, peerInitEphPub, peerBasePub, peerBaseEpoch, sendEpoch,
                    sendEpochPub, sendChainKey, sendCount, sendEpochStartedAt, sendEpochBaseEpoch, highestPeAcked, lastResetSentAt)
                VALUES (?, 1, 1, ?, NULL, 0, 0, 7, NULL, 1, NULL, NULL, 0, 2, ?, ?, 3, 8, 0, 1, 5000)
                """,
            arguments: [
                StoredText.bytes(bob.string), Data(fixtureBytes(32, seed: 3)), Data(fixtureBytes(32, seed: 4)),
                Data(fixtureBytes(32, seed: 5)),
            ]
        )
    }

    /// A pinned row that holds no KEM prekey re-pins at its watermark (the `pqxdh` contract, §4 step 4, revision 10), and one
    /// that holds one does not.
    @Test func aRowWithNoKemPrekeyRepinsAtItsWatermark() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        let peers = SQLPeerStore(database)
        let bob = fixtureNodeId(2)
        let key = fixtureBytes(2592, seed: 1)
        peers.upsert(PeerRecord(nodeId: bob, name: "", status: "", publicKey: "key", updatedAt: 1))
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE peers SET pqIdentityKey = ?, pqKeysVersion = 5 WHERE nodeId = ?",
                arguments: [Data(key), StoredText.bytes(bob.string)])
        }
        let kem = PeerKemPrekey(id: 1, pub: fixtureBytes(1568, seed: 2))
        #expect(peers.pinPostQuantum(bob, identityKey: key, kem: kem, version: 4, at: 1) == .stale)
        #expect(peers.pinPostQuantum(bob, identityKey: key, kem: kem, version: 5, at: 1) == .renewed)
        #expect(peers.pinPostQuantum(bob, identityKey: key, kem: kem, version: 5, at: 1) == .stale, "a prekey is held now")
    }

    /// A database in memory migrated up to `identifier`.
    private static func migratedV33(upTo identifier: String) throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: identifier)
        return queue
    }
}
