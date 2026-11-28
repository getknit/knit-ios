// The schema each migration leaves is pinned in `SchemaPins`; v29-group-roots' pin lives here so neither file outgrows the
// lint's limits.

import Foundation

extension SchemaPins {
    /// The schema after `v29-group-roots`: v28's, and each group's shared spool root (knit-next's `MIGRATION_2_3`). Frozen
    /// once committed.
    static let v29GroupRoots =
        v28GroupPhotoShown
        .replacingOccurrences(of: "table group_send_chains\n", with: groupRoots + "table group_send_chains\n")

    private static let groupRoots = """
        table group_roots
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
        ) STRICT;


        """
}
