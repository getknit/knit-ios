import GRDB
public import KnitStore
public import KnitWire

/// The ``IntroStore`` on SQLite: `intro_pending` (schema `v32-contact-requests`, ADR 2026-11.a25p), beside the block list
/// under the same protection. Each node id is its UTF-8 text in a `BLOB` (``StoredText``).
///
/// Every method is a few statements in one transaction outside a store unit, and in a savepoint inside one. The bound is
/// kept in the registration that could pass it, oldest registered first, a tie by the node id's bytes, never the row just
/// registered, as ``MemoryIntroStore`` keeps it.
public final class SQLIntroStore: IntroStore {
    private let database: KnitDatabase

    /// The pending intros in `database`.
    public init(_ database: KnitDatabase) {
        self.database = database
    }

    public func pending() -> [PendingIntro] {
        database.read(or: []) { db in
            try Row.fetchAll(db, sql: "SELECT peer, registeredAt, sentAt FROM intro_pending ORDER BY registeredAt, peer").map(Self.intro)
        }
    }

    public func intro(to peer: NodeId) -> PendingIntro? {
        database.read(or: nil) { db in
            let sql = "SELECT peer, registeredAt, sentAt FROM intro_pending WHERE peer = ?"
            return try Row.fetchOne(db, sql: sql, arguments: [StoredText.bytes(peer.string)]).map(Self.intro)
        }
    }

    @discardableResult
    public func register(_ peer: NodeId, at now: Int64) -> Bool {
        let key = StoredText.bytes(peer.string)
        return database.write(or: false) { db in
            try db.execute(
                sql: "INSERT INTO intro_pending (peer, registeredAt, sentAt) VALUES (?, ?, NULL) ON CONFLICT(peer) DO NOTHING",
                arguments: [key, now]
            )
            guard db.changesCount > 0 else {
                return false
            }
            try db.execute(
                sql: """
                    DELETE FROM intro_pending WHERE peer IN (
                        SELECT peer FROM intro_pending WHERE peer != ? ORDER BY registeredAt, peer
                        LIMIT max((SELECT count(*) FROM intro_pending) - ?, 0)
                    )
                    """,
                arguments: [key, IntroBounds.maxPending]
            )
            return true
        }
    }

    public func markSent(_ peer: NodeId, at now: Int64) {
        database.write(or: ()) { db in
            try db.execute(sql: "UPDATE intro_pending SET sentAt = ? WHERE peer = ?", arguments: [now, StoredText.bytes(peer.string)])
        }
    }

    public func remove(_ peer: NodeId) {
        database.write(or: ()) { db in
            try db.execute(sql: "DELETE FROM intro_pending WHERE peer = ?", arguments: [StoredText.bytes(peer.string)])
        }
    }

    private static func intro(_ row: Row) throws -> PendingIntro {
        PendingIntro(
            peer: try row.nodeId("peer"),
            registeredAt: try row.decode(Int64.self, forColumn: "registeredAt"),
            sentAt: try row.decode(Int64?.self, forColumn: "sentAt")
        )
    }
}
