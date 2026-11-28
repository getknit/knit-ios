// v31-spool-miner lives here so the schema's enum stays inside the lint's length; like every migration it is frozen once
// committed.

extension Schema {
    /// Schema `v31-spool-miner`: the spool stamp miner's spend window and its cache (ADR 2026-11.adrq, G6a), this port's own
    /// guard, which knit-next persists nothing of (`ScopeSync.kt:1084`, `:3706-3723`, `:3878-3879`).
    ///
    /// - `spool_miner_spend`: one row per share, key and wall-clock UTC hour since the epoch. `share` is 0 for the engine,
    ///   1 for a relay, 2 for a peer; `key` is `x''` for the engine, the relay book's handle number as 8 bytes big-endian,
    ///   the peer's 16 raw node id bytes. No address, token or hash is kept. At most one row per share and key per hour, for
    ///   the 25 hours a charge counts in.
    /// - `spool_miner_stamps`: per 32-byte scope id and UTC day, the best stamp found and its bits (both or neither), and
    ///   the fewest bits a whole search came up empty at. At most the cache's 512 rows, for days still reusable.
    /// - `spool_miner_reached`: per scope, day and bits (at most 24), the counter a stopped search reached.
    ///
    /// Nothing was stored before v31, so a database it migrates starts with an empty window and an empty cache. Named, not
    /// numbered, as every migration since v25 is.
    static let v31SpoolMiner = [
        """
        CREATE TABLE spool_miner_spend (
            share INTEGER NOT NULL,
            key BLOB NOT NULL,
            hour INTEGER NOT NULL,
            spent INTEGER NOT NULL,
            PRIMARY KEY (share, key, hour)
        ) STRICT
        """,
        """
        CREATE TABLE spool_miner_stamps (
            scope BLOB NOT NULL,
            day INTEGER NOT NULL,
            counter INTEGER,
            bits INTEGER,
            exhaustedBits INTEGER,
            PRIMARY KEY (scope, day)
        ) STRICT
        """,
        """
        CREATE TABLE spool_miner_reached (
            scope BLOB NOT NULL,
            day INTEGER NOT NULL,
            bits INTEGER NOT NULL,
            counter INTEGER NOT NULL,
            PRIMARY KEY (scope, day, bits)
        ) STRICT
        """,
    ]
}
