// v32-contact-requests lives here so the schema's enum stays inside the lint's length; like every migration it is frozen
// once committed.

extension Schema {
    /// Schema `v32-contact-requests`: the intros we owe the people we added, and the contact requests of the people who added
    /// us (ADR 2026-11.a25p; the `one-sided-adds` contract §3 and §5). Android keeps both in its settings store
    /// (`IntroStore`, `IntroSync.kt:24-39`); here they sit beside the block list, under the same protection. Every node id
    /// is its UTF-8 text in a `BLOB` (``StoredText``), as the peer tables keep it.
    ///
    /// - `intro_pending`: one row per peer we added whose session has not confirmed, at most 8, with when the add registered
    ///   it and when a copy last went (`NULL` before the first), both our wall clock. No pair scope's grace: this port has
    ///   no pair scope.
    /// - `contact_requests`: one row per person who added us and whom we have not added back, at most 32, with when we first
    ///   saw it, the init ephemeral it stands under, and `replaced`, 1 once a new init replaced the one that raised it,
    ///   which the cap drops first (Android's `replaced`).
    /// - `contact_request_dismissals`: per person and init ephemeral, when the user dismissed the request it raised, at most
    ///   32.
    ///
    /// Three new tables and nothing else: no row a database holds moves, and an older build ignores them. Nothing was
    /// stored before v32, so a database it migrates holds none. Named, not numbered, as every migration since v25 is.
    static let v32ContactRequests = [
        """
        CREATE TABLE intro_pending (
            peer BLOB NOT NULL PRIMARY KEY,
            registeredAt INTEGER NOT NULL,
            sentAt INTEGER
        ) STRICT
        """,
        """
        CREATE TABLE contact_requests (
            peer BLOB NOT NULL PRIMARY KEY,
            firstSeenAt INTEGER NOT NULL,
            initEph BLOB NOT NULL,
            replaced INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """,
        """
        CREATE TABLE contact_request_dismissals (
            peer BLOB NOT NULL,
            initEph BLOB NOT NULL,
            dismissedAt INTEGER NOT NULL,
            PRIMARY KEY (peer, initEph)
        ) STRICT
        """,
    ]
}
