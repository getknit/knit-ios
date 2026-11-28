// The schema each migration leaves is pinned in `SchemaPins`; v31-spool-miner's pin lives here so neither file outgrows the
// lint's limits.

import Foundation

extension SchemaPins {
    /// The schema after `v31-spool-miner`: v30's, and the spool stamp miner's spend window, found stamps and stopped
    /// searches' counters (ADR 2026-11.adrq, G6a). Three STRICT tables and nothing else: no index, no address, token or
    /// hash. Frozen once committed.
    static let v31SpoolMiner = v30MessageReceivedVia + "\n" + spoolMiner

    private static let spoolMiner = """
        table spool_miner_reached
        CREATE TABLE spool_miner_reached (
            scope BLOB NOT NULL,
            day INTEGER NOT NULL,
            bits INTEGER NOT NULL,
            counter INTEGER NOT NULL,
            PRIMARY KEY (scope, day, bits)
        ) STRICT;

        table spool_miner_spend
        CREATE TABLE spool_miner_spend (
            share INTEGER NOT NULL,
            key BLOB NOT NULL,
            hour INTEGER NOT NULL,
            spent INTEGER NOT NULL,
            PRIMARY KEY (share, key, hour)
        ) STRICT;

        table spool_miner_stamps
        CREATE TABLE spool_miner_stamps (
            scope BLOB NOT NULL,
            day INTEGER NOT NULL,
            counter INTEGER,
            bits INTEGER,
            exhaustedBits INTEGER,
            PRIMARY KEY (scope, day)
        ) STRICT;

        """
}
