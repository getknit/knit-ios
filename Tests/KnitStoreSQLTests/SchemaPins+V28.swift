// The schema each migration leaves is pinned in `SchemaPins`; v28-group-photo-shown's pin lives here so neither file
// outgrows the lint's limits.

import Foundation

extension SchemaPins {
    /// The schema after `v28-group-photo-shown`: v27's, and the group photo that is drawn (ADR 2026-11.ra3t). Frozen once
    /// committed.
    static let v28GroupPhotoShown =
        v27PeerLastSeen
        .replacingOccurrences(
            of: "photoUpdatedAt INTEGER\n) STRICT;",
            with: "photoUpdatedAt INTEGER\n, photoShownHash BLOB) STRICT;"
        )
}
