import Foundation
import GRDB
public import KnitStore
public import KnitWire

/// The ``OwnProfileStore`` on SQLite: the one row of `own_profile`, and the one rows of `own_profile_frame` and
/// `own_pqkeys_frame` beside it.
///
/// If the row cannot be read, ``load()`` answers a fresh profile. Its version is 0, so no peer takes its empty
/// name over the one it holds: presentation follows the newest version (`.agents/context/custody.md`).
/// ``loadIfReadable()`` answers `nil` then, for a caller that must not take a failed read for a fresh profile, and
/// ``keptFrame()`` answers ``KeptProfileFrame/unreadable``, never "none kept".
public final class SQLOwnProfileStore: OwnProfileStore {
    private let database: KnitDatabase

    /// Our own profile in `database`.
    public init(_ database: KnitDatabase) {
        self.database = database
    }

    public func load() -> OwnProfile {
        loadIfReadable() ?? OwnProfile()
    }

    /// The row, a fresh profile when there is none yet, or `nil` when the read failed, which ``KnitDatabase`` has
    /// reported.
    public func loadIfReadable() -> OwnProfile? {
        database.read(or: OwnProfile?.none) { db -> OwnProfile? in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT name, status, openToChat, version, publishedAt, avatarHash, prekeyId, capabilities, pqv
                        FROM own_profile WHERE slot = 0
                        """
                )
            else {
                return OwnProfile()
            }
            return OwnProfile(
                name: try row.text("name"),
                status: try row.text("status"),
                openToChat: try row.decode(Bool.self, forColumn: "openToChat"),
                version: try row.decode(Int64.self, forColumn: "version"),
                publishedAt: try row.decode(Int64.self, forColumn: "publishedAt"),
                avatarHash: try row.optionalBlobHash("avatarHash"),
                prekeyId: try row.decode(Int?.self, forColumn: "prekeyId"),
                capabilities: try row.decode(Int64?.self, forColumn: "capabilities").map(Capabilities.init(rawValue:)),
                pqv: try row.decode(Int64?.self, forColumn: "pqv")
            )
        }
    }

    /// Writes the whole row. `INSERT OR REPLACE` nulls any column it does not name, so every column is named here,
    /// the photo's, the prekey's, the capabilities' and `pqv` included: a republish that left one out would drop it.
    public func save(_ profile: OwnProfile) {
        database.write(or: ()) { db in
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO own_profile
                        (slot, name, status, openToChat, version, publishedAt, avatarHash, prekeyId, capabilities, pqv)
                    VALUES (0, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    StoredText.bytes(profile.name), StoredText.bytes(profile.status), profile.openToChat, profile.version,
                    profile.publishedAt, StoredText.bytes(profile.avatarHash?.string), profile.prekeyId, profile.capabilities?.rawValue,
                    profile.pqv,
                ]
            )
        }
    }

    /// The kept frame's row, none, or ``KeptProfileFrame/unreadable`` when the read failed, which ``KnitDatabase`` has
    /// reported. Inside a store unit the failure fails the unit too.
    public func keptFrame() -> KeptProfileFrame {
        database.read(or: KeptProfileFrame.unreadable) { db -> KeptProfileFrame in
            guard let row = try Row.fetchOne(db, sql: "SELECT sig, signed FROM own_profile_frame WHERE slot = 0") else {
                return .absent
            }
            return .kept(WireEnvelope(sig: try row.bytes("sig"), signed: try row.bytes("signed")))
        }
    }

    /// Writes the kept frame's row, or deletes it for `nil`. Both columns are bound as `Data`, so every byte, a NUL
    /// included, is stored as it came, and a `STRICT` table refuses anything bound as text.
    @discardableResult
    public func keep(_ frame: WireEnvelope?) -> Bool {
        database.write(or: false) { db in
            if let frame {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO own_profile_frame (slot, sig, signed) VALUES (0, ?, ?)",
                    arguments: [Data(frame.sig), Data(frame.signed)]
                )
            } else {
                try db.execute(sql: "DELETE FROM own_profile_frame WHERE slot = 0")
            }
            return true
        }
    }

    /// Our `pqkeys` frame's row, none, or ``KeptPqKeys/unreadable`` when the read failed, which ``KnitDatabase`` has
    /// reported. Inside a store unit the failure fails the unit too.
    public func keptPqKeys() -> KeptPqKeys {
        database.read(or: KeptPqKeys.unreadable) { db -> KeptPqKeys in
            guard let row = try Row.fetchOne(db, sql: "SELECT version, sig, signed FROM own_pqkeys_frame WHERE slot = 0") else {
                return .absent
            }
            let frame = WireEnvelope(sig: try row.bytes("sig"), signed: try row.bytes("signed"))
            return .kept(frame, version: try row.decode(Int64.self, forColumn: "version"))
        }
    }

    /// Writes our `pqkeys` frame's row whole, pending its flood, so a spool wrapper of the frame it replaces goes with it
    /// (schema `v33-post-quantum`).
    @discardableResult
    public func keepPqKeys(_ frame: WireEnvelope, version: Int64) -> Bool {
        database.write(or: false) { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO own_pqkeys_frame (slot, version, sig, signed, floodPending) VALUES (0, ?, ?, ?, 1)",
                arguments: [version, Data(frame.sig), Data(frame.signed)]
            )
            return true
        }
    }

    /// The row's `floodPending`, `false` with no row or when the read failed, which ``KnitDatabase`` has reported.
    public func pqKeysFloodPending() -> Bool {
        database.read(or: false) { db in
            try Bool.fetchOne(db, sql: "SELECT floodPending FROM own_pqkeys_frame WHERE slot = 0") ?? false
        }
    }

    /// Clears `floodPending`, only while the row is at `version`.
    @discardableResult
    public func clearPqKeysFloodPending(ofVersion version: Int64) -> Bool {
        database.write(or: false) { db in
            try db.execute(sql: "UPDATE own_pqkeys_frame SET floodPending = 0 WHERE slot = 0 AND version = ?", arguments: [version])
            return db.changesCount > 0
        }
    }

    /// The spool's wrapper of our `pqkeys` frame, none, or ``KeptPqKeysWrapper/unreadable`` when the read failed, which
    /// ``KnitDatabase`` has reported. Inside a store unit the failure fails the unit too.
    public func keptPqKeysWrapper() -> KeptPqKeysWrapper {
        database.read(or: KeptPqKeysWrapper.unreadable) { db -> KeptPqKeysWrapper in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT wrapperSig, wrapperSigned, wrapperSentAt FROM own_pqkeys_frame
                        WHERE slot = 0 AND wrapperSig IS NOT NULL AND wrapperSigned IS NOT NULL AND wrapperSentAt IS NOT NULL
                        """)
            else {
                return .absent
            }
            let wrapper = WireEnvelope(sig: try row.bytes("wrapperSig"), signed: try row.bytes("wrapperSigned"))
            return .kept(wrapper, sentAt: try row.decode(Int64.self, forColumn: "wrapperSentAt"))
        }
    }

    /// Writes the wrapper's three columns onto our `pqkeys` frame's row, only while that row is at `version`.
    @discardableResult
    public func keepPqKeysWrapper(_ wrapper: WireEnvelope, sentAt: Int64, ofVersion version: Int64) -> Bool {
        database.write(or: false) { db in
            try db.execute(
                sql: """
                    UPDATE own_pqkeys_frame SET wrapperSig = ?, wrapperSigned = ?, wrapperSentAt = ?
                    WHERE slot = 0 AND version = ?
                    """,
                arguments: [Data(wrapper.sig), Data(wrapper.signed), sentAt, version]
            )
            return db.changesCount > 0
        }
    }
}
