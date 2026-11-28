// v30-message-received-via lives here so the schema's enum stays inside the lint's length; like every migration it is frozen
// once committed.

extension Schema {
    /// Schema `v30-message-received-via`: `messages.receivedVia`, the ``DeliveryPlane`` code of the plane a message's first
    /// evidence came by, as knit-next's database v4 has it (`MIGRATION_3_4`, `data/KnitMigrations.kt:124-134`, and
    /// `data/message/MessageEntity.kt:21-26`, `:153` at `989abec66`), with Android's frozen codes. One integer and nothing
    /// else: no relay, scope or handle is kept beside it. Every row already held reads 0, unknown, and is never backfilled,
    /// as Android leaves its own. Named, not numbered, as every migration since v25 is.
    static let v30MessageReceivedVia = [
        "ALTER TABLE messages ADD COLUMN receivedVia INTEGER NOT NULL DEFAULT 0"
    ]
}
