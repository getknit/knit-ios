import Foundation
import GRDB
public import KnitStore
public import KnitWire

/// ``SQLPeerStore``'s post-quantum half (schema `v33-post-quantum`; the `pqxdh` contract, §4, §5 and §8; ADR 2026-12.w2fp):
/// the `peers` columns that hold a peer's ML-DSA pin, its KEM prekey, the watermark and sticky `CAP_PQ`, and the
/// `pqkeys_frames` table of frames kept to serve. Every column here has its own one-way write, and the upsert names none.
extension SQLPeerStore {
    private static let postQuantumColumns = "pqCapable, pqv, pqIdentityKey, pqPinnedAt, pqKemId, pqKemPub, pqKeysVersion"

    /// ``PeerStore/postQuantum(of:)``: ``PostQuantumRead/unreadable`` when the read failed.
    public func postQuantum(of nodeId: NodeId) -> PostQuantumRead {
        database.read(or: PostQuantumRead.unreadable) { db -> PostQuantumRead in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT \(Self.postQuantumColumns) FROM peers WHERE nodeId = ?",
                    arguments: [StoredText.bytes(nodeId.string)]
                )
            else {
                return .absent
            }
            return .row(try Self.postQuantum(row))
        }
    }

    /// ``PeerStore/holdsPostQuantumPin()``: `false` when the read failed, which inside a unit fails it.
    public func holdsPostQuantumPin() -> Bool {
        database.read(or: false) { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM peers WHERE pqIdentityKey IS NOT NULL)") ?? false
        }
    }

    /// ``PeerStore/notePostQuantumProfile(_:pqv:)``.
    public func notePostQuantumProfile(_ nodeId: NodeId, pqv: Int64) {
        database.write(or: ()) { db in
            try db.execute(
                sql: "UPDATE peers SET pqCapable = 1, pqv = MAX(pqv, ?) WHERE nodeId = ?",
                arguments: [pqv, StoredText.bytes(nodeId.string)]
            )
        }
    }

    /// One guarded update, read first in the same transaction or savepoint to tell the outcomes apart. The guard repeats
    /// the pre-read's checks, so the write never pins over another key or behind the watermark whatever ran between.
    public func pinPostQuantum(_ nodeId: NodeId, identityKey: [UInt8], kem: PeerKemPrekey, version: Int64, at: Int64) -> PqPinOutcome {
        let id = StoredText.bytes(nodeId.string)
        return database.write(or: PqPinOutcome.failed) { db -> PqPinOutcome in
            guard
                let held = try Row.fetchOne(
                    db, sql: "SELECT pqIdentityKey, pqKeysVersion, \(Self.noKemHeld) AS noKem FROM peers WHERE nodeId = ?", arguments: [id])
            else {
                return .absent
            }
            let pinned = try held.optionalBytes("pqIdentityKey")
            if let pinned, pinned != identityKey {
                return .keyDiffers
            }
            // Above the watermark, or at it with no KEM prekey held: a re-pin (the `pqxdh` contract, §4 step 4, revision 10).
            let watermark = try held.decode(Int64.self, forColumn: "pqKeysVersion")
            let noKem = try held.decode(Bool.self, forColumn: "noKem")
            guard watermark < version || (watermark == version && noKem) else {
                return .stale
            }
            try db.execute(
                sql: """
                    UPDATE peers SET pqIdentityKey = COALESCE(pqIdentityKey, ?), pqPinnedAt = COALESCE(pqPinnedAt, ?),
                        pqKemId = ?, pqKemPub = ?, pqKeysVersion = ?
                    WHERE nodeId = ? AND (pqKeysVersion < ? OR (pqKeysVersion = ? AND \(Self.noKemHeld)))
                        AND (pqIdentityKey IS NULL OR pqIdentityKey = ?)
                    """,
                arguments: [Data(identityKey), at, kem.id, Data(kem.pub), version, id, version, version, Data(identityKey)]
            )
            guard db.changesCount > 0 else {
                return .stale
            }
            return pinned == nil ? .firstPin : .renewed
        }
    }

    /// Whether a row holds no KEM prekey, as ``postQuantum(of:)`` reads one: both its columns, or none.
    private static let noKemHeld = "(pqKemId IS NULL OR pqKemPub IS NULL)"

    /// ``PeerStore/pqKeysFrame(of:)``.
    public func pqKeysFrame(of nodeId: NodeId) -> StoredPqKeysFrame? {
        database.read(or: nil) { db in
            try Row.fetchOne(
                db,
                sql: "SELECT version, signed, sig FROM pqkeys_frames WHERE nodeId = ?",
                arguments: [StoredText.bytes(nodeId.string)]
            ).map { row in
                StoredPqKeysFrame(
                    frame: WireEnvelope(relay: false, sig: try row.bytes("sig"), signed: try row.bytes("signed")),
                    version: try row.decode(Int64.self, forColumn: "version")
                )
            }
        }
    }

    /// An upsert that only ever moves forward: a frame at the version held or below changes nothing.
    @discardableResult
    public func keepPqKeysFrame(_ frame: WireEnvelope, of nodeId: NodeId, version: Int64, storedAt: Int64) -> Bool {
        guard frame.signed.count <= PqKeysContent.maxSignedBytes else {
            return false
        }
        return database.write(or: false) { db in
            try db.execute(
                sql: """
                    INSERT INTO pqkeys_frames (nodeId, version, signed, sig, storedAt) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT (nodeId) DO UPDATE SET version = excluded.version, signed = excluded.signed, sig = excluded.sig,
                        storedAt = excluded.storedAt
                    WHERE excluded.version > pqkeys_frames.version
                    """,
                arguments: [StoredText.bytes(nodeId.string), version, Data(frame.signed), Data(frame.sig), storedAt]
            )
            return db.changesCount > 0
        }
    }

    /// ``PeerStore/pqKeysFrameEntries()``.
    public func pqKeysFrameEntries() -> [PqKeysFrameEntry] {
        // Both columns are BLOBs in a STRICT table, so `length` counts their bytes.
        database.read(or: []) { db in
            try Row.fetchAll(db, sql: "SELECT nodeId, length(signed) + length(sig) AS bytes, storedAt FROM pqkeys_frames").map { row in
                PqKeysFrameEntry(
                    nodeId: try row.nodeId("nodeId"),
                    byteCount: try row.decode(Int.self, forColumn: "bytes"),
                    storedAt: try row.decode(Int64.self, forColumn: "storedAt")
                )
            }
        }
    }

    /// ``PeerStore/deletePqKeysFrames(of:)``.
    public func deletePqKeysFrames(of nodeIds: [NodeId]) {
        database.write(or: ()) { db in
            for nodeId in nodeIds {
                try db.execute(sql: "DELETE FROM pqkeys_frames WHERE nodeId = ?", arguments: [StoredText.bytes(nodeId.string)])
            }
        }
    }

    /// The post-quantum columns of a row of ``postQuantumColumns``. A KEM prekey is read only when both its columns hold one.
    private static func postQuantum(_ row: Row) throws -> PeerPostQuantum {
        let kemId = try row.decode(Int?.self, forColumn: "pqKemId")
        let kemPub = try row.optionalBytes("pqKemPub")
        return PeerPostQuantum(
            capable: try row.decode(Bool.self, forColumn: "pqCapable"),
            pqv: try row.decode(Int64.self, forColumn: "pqv"),
            identityKey: try row.optionalBytes("pqIdentityKey"),
            pinnedAt: try row.decode(Int64?.self, forColumn: "pqPinnedAt"),
            kem: kemId.flatMap { id in kemPub.map { PeerKemPrekey(id: id, pub: $0) } },
            version: try row.decode(Int64.self, forColumn: "pqKeysVersion")
        )
    }
}
