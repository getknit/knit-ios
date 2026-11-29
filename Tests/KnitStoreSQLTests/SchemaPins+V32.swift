// The schema each migration leaves is pinned in `SchemaPins`; v32-contact-requests' pin lives here so neither file outgrows
// the lint's limits.

import Foundation

extension SchemaPins {
    /// The schema after `v32-contact-requests`: v31's, and the pending intros, the contact requests and their dismissals
    /// (ADR 2026-11.a25p). Three STRICT tables and nothing else. Frozen once committed.
    static let v32ContactRequests =
        v31SpoolMiner
        .replacingOccurrences(of: "table deleted_messages\n", with: contactRequests + "table deleted_messages\n")
        .replacingOccurrences(of: "table messages\n", with: introPending + "table messages\n")

    private static let contactRequests = """
        table contact_request_dismissals
        CREATE TABLE contact_request_dismissals (
            peer BLOB NOT NULL,
            initEph BLOB NOT NULL,
            dismissedAt INTEGER NOT NULL,
            PRIMARY KEY (peer, initEph)
        ) STRICT;

        table contact_requests
        CREATE TABLE contact_requests (
            peer BLOB NOT NULL PRIMARY KEY,
            firstSeenAt INTEGER NOT NULL,
            initEph BLOB NOT NULL,
            replaced INTEGER NOT NULL DEFAULT 0
        ) STRICT;


        """

    private static let introPending = """
        table intro_pending
        CREATE TABLE intro_pending (
            peer BLOB NOT NULL PRIMARY KEY,
            registeredAt INTEGER NOT NULL,
            sentAt INTEGER
        ) STRICT;


        """
}
