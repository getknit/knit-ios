// v28-group-photo-shown lives here so the schema's enum stays inside the lint's length; like every migration it is frozen
// once committed.

extension Schema {
    /// Schema `v28-group-photo-shown`: `groups.photoShownHash`, the group photo that is drawn, beside `photoHash`, the one
    /// the group decided on (knit-next ADR 2026-09.nxcq, its `MIGRATION_17_18`). Android backfilled it from `photoHash`;
    /// this port leaves it NULL on every row, since this phone has never held a group photo's bytes, so every decided photo
    /// reads "decided, not shown" and is fetched once (ADR 2026-11.ra3t, item 1). Named, not numbered: GRDB keys a
    /// migration by its identifier, and a phone that ran this one under a bare `v28` would skip another branch's `v28`.
    static let v28GroupPhotoShown = [
        "ALTER TABLE groups ADD COLUMN photoShownHash BLOB"
    ]
}
