// The schema each migration leaves is pinned in `SchemaPins`; v33-post-quantum's pin lives here so neither file outgrows the
// lint's limits.

import Foundation

extension SchemaPins {
    /// The schema after `v33-post-quantum`: v32's, the peers' post-quantum columns, the `pqkeys` frames kept to serve and
    /// our own, our profile's `pqv`, and the sessions' five post-quantum columns (the `pqxdh` contract; ADR 2026-12.w2fp).
    /// Frozen once committed.
    static let v33PostQuantum =
        v32ContactRequests
        .replacingOccurrences(
            of: "lastSeenAt INTEGER NOT NULL DEFAULT 0) STRICT;",
            with: "lastSeenAt INTEGER NOT NULL DEFAULT 0, pqIdentityKey BLOB, pqPinnedAt INTEGER, pqKemId INTEGER, pqKemPub BLOB, "
                + "pqKeysVersion INTEGER NOT NULL DEFAULT 0, pqCapable INTEGER NOT NULL DEFAULT 0, pqv INTEGER NOT NULL DEFAULT 0) STRICT;"
        )
        .replacingOccurrences(
            of: ", avatarHash BLOB, prekeyId INTEGER, capabilities INTEGER) STRICT;",
            with: ", avatarHash BLOB, prekeyId INTEGER, capabilities INTEGER, pqv INTEGER) STRICT;"
        )
        .replacingOccurrences(
            of: ", prevRootOwnInitAt INTEGER) STRICT;",
            with: ", prevRootOwnInitAt INTEGER, lastUnreadableResetAt INTEGER NOT NULL DEFAULT 0, "
                + "postQuantum INTEGER NOT NULL DEFAULT 0, previousPostQuantum INTEGER NOT NULL DEFAULT 0, kpkid INTEGER, kct BLOB) STRICT;"
        )
        .replacingOccurrences(of: "table own_presence_keys\n", with: ownPqKeysFrame + "table own_presence_keys\n")
        .replacingOccurrences(of: "table ratchet_local_epochs\n", with: pqKeysFrames + "table ratchet_local_epochs\n")

    private static let ownPqKeysFrame = """
        table own_pqkeys_frame
        CREATE TABLE own_pqkeys_frame (
            slot INTEGER NOT NULL PRIMARY KEY CHECK (slot = 0),
            version INTEGER NOT NULL,
            sig BLOB NOT NULL,
            signed BLOB NOT NULL,
            wrapperSig BLOB,
            wrapperSigned BLOB,
            wrapperSentAt INTEGER,
            floodPending INTEGER NOT NULL DEFAULT 0
        ) STRICT;


        """

    private static let pqKeysFrames = """
        table pqkeys_frames
        CREATE TABLE pqkeys_frames (
            nodeId BLOB NOT NULL PRIMARY KEY,
            version INTEGER NOT NULL,
            signed BLOB NOT NULL,
            sig BLOB NOT NULL,
            storedAt INTEGER NOT NULL
        ) STRICT;


        """
}
