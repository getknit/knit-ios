// The schema each migration leaves is pinned in `SchemaPins`; v30-message-received-via's pin lives here so neither file
// outgrows the lint's limits.

import Foundation

extension SchemaPins {
    /// The schema after `v30-message-received-via`: v29's, and one integer on each message, the plane its first evidence
    /// came by (knit-next's `MIGRATION_3_4`). Nothing else: no table, index, relay or scope. Frozen once committed.
    static let v30MessageReceivedVia =
        v29GroupRoots
        .replacingOccurrences(
            of: "voiceDurationMs INTEGER, voicePeaks BLOB) STRICT;",
            with: "voiceDurationMs INTEGER, voicePeaks BLOB, receivedVia INTEGER NOT NULL DEFAULT 0) STRICT;"
        )
}
