// v33-post-quantum lives here so the schema's enum stays inside the lint's length; like every migration it is frozen once
// committed.

extension Schema {
    /// Schema `v33-post-quantum`: what this phone holds of its peers' post-quantum keys, the `pqkeys` frames it keeps to
    /// serve, its own, and the session columns phase 3 seals and opens with (the `pqxdh` contract, §4, §5, §6, §8 and §9; ADR
    /// 2026-12.w2fp). Android's twin is its v42.
    ///
    /// - `peers` gains `pqIdentityKey` and `pqPinnedAt` (the ML-DSA-87 pin, set once), `pqKemId`, `pqKemPub` and
    ///   `pqKeysVersion` (the KEM prekey of the newest `pqkeys` frame pinned and its version, the watermark), and `pqCapable`
    ///   and `pqv` (sticky `CAP_PQ` and the largest `pqv` a profile carried). `SQLPeerStore.upsert` names none of them, and
    ///   its conflict clause keeps a locked row's ratchet bits and prekey, so no whole-row write takes a pin or a lock back.
    /// - `pqkeys_frames`: per peer, the newest `pqkeys` frame kept to serve, its signed bytes and signature as they came,
    ///   its version and when it was kept, which the pool's eviction orders by.
    /// - `own_pqkeys_frame`: our own `pqkeys` frame, one row, never evicted, as `own_profile_frame` keeps our profile's (v25),
    ///   with three nullable columns for the spool's one re-wrap of it (contract §5, revision 5), and `floodPending`, set while
    ///   the frame waits for its first flood (contract §4, revision 9). Every write of a new frame replaces the row whole,
    ///   which drops a wrapper of the old one and marks the new one pending.
    /// - `own_profile.pqv`: the `pqv` our last publish carried, as `prekeyId` records its prekey.
    /// - `ratchet_sessions` gains `postQuantum`, `previousPostQuantum`, `kpkid` and `kct`, which phase 3 writes, and
    ///   `lastUnreadableResetAt`, the stamp of our own 6 h undecryptable floor, filled from `lastResetSentAt` on every row:
    ///   before v33 every reset was a real one, so a floor already running carries over (contract §9, revision 3).
    ///
    /// Columns that default and two new tables, and one backfill: an older build ignores all of it. Named, not numbered, as
    /// every migration since v25 is.
    static let v33PostQuantum = [
        "ALTER TABLE peers ADD COLUMN pqIdentityKey BLOB",
        "ALTER TABLE peers ADD COLUMN pqPinnedAt INTEGER",
        "ALTER TABLE peers ADD COLUMN pqKemId INTEGER",
        "ALTER TABLE peers ADD COLUMN pqKemPub BLOB",
        "ALTER TABLE peers ADD COLUMN pqKeysVersion INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE peers ADD COLUMN pqCapable INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE peers ADD COLUMN pqv INTEGER NOT NULL DEFAULT 0",
        """
        CREATE TABLE pqkeys_frames (
            nodeId BLOB NOT NULL PRIMARY KEY,
            version INTEGER NOT NULL,
            signed BLOB NOT NULL,
            sig BLOB NOT NULL,
            storedAt INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE own_pqkeys_frame (
            slot INTEGER NOT NULL PRIMARY KEY CHECK (slot = 0),
            version INTEGER NOT NULL,
            sig BLOB NOT NULL,
            signed BLOB NOT NULL,
            wrapperSig BLOB,
            wrapperSigned BLOB,
            wrapperSentAt INTEGER,
            floodPending INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """,
        "ALTER TABLE own_profile ADD COLUMN pqv INTEGER",
        "ALTER TABLE ratchet_sessions ADD COLUMN lastUnreadableResetAt INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE ratchet_sessions ADD COLUMN postQuantum INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE ratchet_sessions ADD COLUMN previousPostQuantum INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE ratchet_sessions ADD COLUMN kpkid INTEGER",
        "ALTER TABLE ratchet_sessions ADD COLUMN kct BLOB",
        "UPDATE ratchet_sessions SET lastUnreadableResetAt = lastResetSentAt",
    ]
}
