// v29-group-roots lives here so the schema's enum stays inside the lint's length; like every migration it is frozen once
// committed.

extension Schema {
    /// Schema `v29-group-roots`: `group_roots`, each group's shared spool root (`docs/SPOOL_PROTOCOL.md` §3.2), as knit-next's
    /// database v3 has it (`MIGRATION_2_3`, `data/KnitMigrations.kt:105-121`, and `data/ratchet/GroupRootEntity.kt:28-39` at
    /// `989abec66`): the live root and its version and minter, the retired lineage while it drains, and the two stamps, the
    /// mint's grace clock and the re-mint owed. The roots are nullable `BLOB`s, the group id and the minter UTF-8 `BLOB`s
    /// (``StoredText``), and every clock wall milliseconds, since each one persists. Android's `TEXT NOT NULL` minter with
    /// no default gets `x''` here, its entity's `""`. Nothing was stored before v29, so a database it migrates holds no
    /// root. Named, not numbered, as every migration since v25 is.
    static let v29GroupRoots = [
        """
        CREATE TABLE group_roots (
            groupId BLOB NOT NULL PRIMARY KEY,
            root BLOB,
            version INTEGER NOT NULL DEFAULT 0,
            minter BLOB NOT NULL DEFAULT x'',
            prevRoot BLOB,
            prevVersion INTEGER NOT NULL DEFAULT 0,
            prevExpiresAt INTEGER NOT NULL DEFAULT 0,
            firstEligibleAt INTEGER NOT NULL DEFAULT 0,
            remintDueAt INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
    ]
}
