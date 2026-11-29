import Foundation
import GRDB
public import KnitStore
public import KnitWire

/// The ``ContactRequestStore`` on SQLite: `contact_requests` and `contact_request_dismissals` (schema
/// `v32-contact-requests`, ADR 2026-11.a25p), beside the block list under the same protection. Each node id is its UTF-8
/// text in a `BLOB` (``StoredText``), and each ephemeral its bytes, so both compare as bytes.
///
/// Every method is a few statements in one transaction outside a store unit, and in a savepoint inside one, where any
/// error, a read's as much as a write's, fails the unit. Each bound is kept in the write that could pass it, oldest by its
/// stamp first, a tie by the node id's bytes, never the row just written, as ``MemoryContactRequestStore`` keeps it.
public final class SQLContactRequestStore: ContactRequestStore {
    private let database: KnitDatabase

    /// The contact requests in `database`.
    public init(_ database: KnitDatabase) {
        self.database = database
    }

    public func requests() -> [ContactRequest] {
        database.read(or: []) { db in
            try Row.fetchAll(db, sql: "SELECT peer, firstSeenAt, initEph, replaced FROM contact_requests ORDER BY firstSeenAt, peer").map(
                Self.request)
        }
    }

    public func request(of peer: NodeId) -> ContactRequest? {
        database.read(or: nil) { db in
            let sql = "SELECT peer, firstSeenAt, initEph, replaced FROM contact_requests WHERE peer = ?"
            return try Row.fetchOne(db, sql: sql, arguments: [StoredText.bytes(peer.string)]).map(Self.request)
        }
    }

    public func record(_ request: ContactRequest) {
        let peer = StoredText.bytes(request.peer.string)
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    INSERT INTO contact_requests (peer, firstSeenAt, initEph, replaced) VALUES (?, ?, ?, ?)
                    ON CONFLICT(peer) DO UPDATE SET
                        firstSeenAt = excluded.firstSeenAt, initEph = excluded.initEph, replaced = excluded.replaced
                    """,
                arguments: [peer, request.firstSeenAt, Data(request.initEph), request.replaced ? 1 : 0]
            )
            try db.execute(
                sql: """
                    DELETE FROM contact_requests WHERE peer IN (
                        SELECT peer FROM contact_requests WHERE peer != ? ORDER BY replaced DESC, firstSeenAt, peer
                        LIMIT max((SELECT count(*) FROM contact_requests) - ?, 0)
                    )
                    """,
                arguments: [peer, ContactRequestBounds.maxRequests]
            )
        }
    }

    public func clear(_ peer: NodeId) {
        database.write(or: ()) { db in
            try db.execute(sql: "DELETE FROM contact_requests WHERE peer = ?", arguments: [StoredText.bytes(peer.string)])
        }
    }

    @discardableResult
    public func dismiss(_ peer: NodeId, at now: Int64) -> Bool {
        let key = StoredText.bytes(peer.string)
        return database.write(or: false) { db in
            guard
                let initEph = try Data.fetchOne(db, sql: "SELECT initEph FROM contact_requests WHERE peer = ?", arguments: [key])
            else {
                return false
            }
            try db.execute(sql: "DELETE FROM contact_requests WHERE peer = ?", arguments: [key])
            try db.execute(
                sql: """
                    INSERT INTO contact_request_dismissals (peer, initEph, dismissedAt) VALUES (?, ?, ?)
                    ON CONFLICT(peer, initEph) DO UPDATE SET dismissedAt = excluded.dismissedAt
                    """,
                arguments: [key, initEph, now]
            )
            try db.execute(
                sql: """
                    DELETE FROM contact_request_dismissals WHERE rowid IN (
                        SELECT rowid FROM contact_request_dismissals WHERE NOT (peer = ? AND initEph = ?)
                        ORDER BY dismissedAt, peer, initEph
                        LIMIT max((SELECT count(*) FROM contact_request_dismissals) - ?, 0)
                    )
                    """,
                arguments: [key, initEph, ContactRequestBounds.maxDismissals]
            )
            return true
        }
    }

    public func isDismissed(_ peer: NodeId, initEph: [UInt8]) -> Bool {
        database.read(or: false) { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM contact_request_dismissals WHERE peer = ? AND initEph = ?)",
                arguments: [StoredText.bytes(peer.string), Data(initEph)]
            ) ?? false
        }
    }

    private static func request(_ row: Row) throws -> ContactRequest {
        ContactRequest(
            peer: try row.nodeId("peer"),
            firstSeenAt: try row.decode(Int64.self, forColumn: "firstSeenAt"),
            initEph: try row.bytes("initEph"),
            replaced: try row.decode(Int64.self, forColumn: "replaced") != 0
        )
    }
}
