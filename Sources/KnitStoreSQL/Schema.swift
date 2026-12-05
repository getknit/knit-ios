import GRDB

/// The database's schema, as an append-only list of migrations (`KnitMigrations.kt` in knit-next).
///
/// **v1 is the frozen baseline.** A migration, once committed, is never edited, reordered or removed: a phone
/// that already ran it would keep the old shape while a fresh install got the new one. Every change is a new
/// migration at the end, with a test that migrates rows written under the old shape. `SchemaTests` pins the
/// identifiers and the schema each one leaves behind (ADR 2026-09.nyya).
///
/// Every table is `STRICT`, and every string is stored as its UTF-8 bytes in a `BLOB` column, never as `TEXT`:
/// GRDB binds a Swift `String` NUL-terminated, which would cut an id at its first NUL and make it collide with
/// its own prefix. A `STRICT` table refuses a `TEXT` value in a `BLOB` column, so a string bound by mistake
/// fails loudly instead of keying a row by the wrong bytes (``StoredText``).
///
/// The statements are written out rather than built with GRDB's table builder, so a GRDB upgrade cannot change
/// the text a fresh install gets.
internal enum Schema {
    /// Each migration's identifier and statements, oldest first.
    static let migrations: [(identifier: String, statements: [String])] = [
        ("v1", v1),
        ("v2", v2),
        ("v3", v3),
        ("v4", v4),
        ("v5", v5),
        ("v6", v6),
        ("v7", v7),
        ("v8", v8),
        ("v9", v9),
        ("v10", v10),
        ("v11", v11),
        ("v12", v12),
        ("v13", v13),
        ("v14", v14),
        ("v15", v15),
        ("v16", v16),
        ("v17", v17),
        ("v18", v18),
        ("v19", v19),
        ("v20", v20),
        ("v21", v21),
        ("v22", v22),
        ("v23", v23),
        ("v24", v24),
        ("v25-own-profile-frame", v25OwnProfileFrame),
        ("v26-prev-root-own-init", v26PrevRootOwnInit),
        ("v27-peer-last-seen", v27PeerLastSeen),
        ("v28-group-photo-shown", v28GroupPhotoShown),
        ("v29-group-roots", v29GroupRoots),
        ("v30-message-received-via", v30MessageReceivedVia),
        ("v31-spool-miner", v31SpoolMiner),
        ("v32-contact-requests", v32ContactRequests),
        ("v33-post-quantum", v33PostQuantum),
    ]

    /// Schema v1: custody, peers, messages, accepted conversations and our own profile.
    private static let v1 = [
        // Custody (`forward_store` in knit-next). `seq` orders rows by arrival: SQLite hands a new row a rowid above
        // every row it holds, and an INTEGER PRIMARY KEY survives a VACUUM, which renumbers a hidden rowid.
        """
        CREATE TABLE forward_store (
            seq INTEGER PRIMARY KEY,
            id BLOB NOT NULL UNIQUE,
            senderId BLOB NOT NULL,
            recipientId BLOB,
            groupId BLOB,
            type BLOB NOT NULL,
            isRoomChat INTEGER NOT NULL,
            origin INTEGER NOT NULL,
            signed BLOB NOT NULL,
            sig BLOB NOT NULL,
            sentAt INTEGER NOT NULL,
            receivedAt INTEGER NOT NULL,
            expiresAt INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX forward_store_expiresAt ON forward_store (expiresAt)",
        // The pinned peers (`peers`).
        """
        CREATE TABLE peers (
            nodeId BLOB NOT NULL PRIMARY KEY,
            name BLOB NOT NULL,
            status BLOB NOT NULL,
            publicKey BLOB NOT NULL,
            deviceTag BLOB,
            protocolVersion INTEGER,
            capabilities INTEGER,
            updatedAt INTEGER NOT NULL,
            verified INTEGER NOT NULL,
            openToChat INTEGER NOT NULL
        ) STRICT
        """,
        // The message threads (`messages`). `seq` breaks ties in `sentAt` by the order rows were first stored, and an
        // upsert keeps it.
        """
        CREATE TABLE messages (
            seq INTEGER PRIMARY KEY,
            id BLOB NOT NULL UNIQUE,
            senderId BLOB NOT NULL,
            recipientId BLOB,
            conversationId BLOB NOT NULL,
            body BLOB NOT NULL,
            sentAt INTEGER NOT NULL,
            arrivedAt INTEGER,
            delivered INTEGER NOT NULL,
            pendingKey INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX messages_conversationId_sentAt_seq ON messages (conversationId, sentAt, seq)",
        "CREATE INDEX messages_senderId_conversationId ON messages (senderId, conversationId)",
        "CREATE INDEX messages_pendingKey ON messages (recipientId, sentAt, seq) WHERE pendingKey = 1",
        // The threads the user accepted (`SettingsStore.acceptedConversations`).
        "CREATE TABLE accepted_conversations (conversationId BLOB NOT NULL PRIMARY KEY) STRICT",
        // Our own profile and its two clocks (`SettingsStore.profileVersion` and `profilePublishedAt`): one row.
        """
        CREATE TABLE own_profile (
            slot INTEGER PRIMARY KEY CHECK (slot = 0),
            name BLOB NOT NULL,
            status BLOB NOT NULL,
            openToChat INTEGER NOT NULL,
            version INTEGER NOT NULL,
            publishedAt INTEGER NOT NULL
        ) STRICT
        """,
    ]

    /// Schema v2: the signed profile each pin came from (`peer_profiles`, knit-next's database v16, its ADR
    /// 2026-09.g64k). It starts empty: a pin made before it gets its proof when that peer's profile next arrives.
    private static let v2 = [
        """
        CREATE TABLE peer_profiles (
            nodeId BLOB NOT NULL PRIMARY KEY,
            signed BLOB NOT NULL,
            sig BLOB NOT NULL,
            sentAt INTEGER NOT NULL
        ) STRICT
        """
    ]

    /// Schema v3: groups (ADR 2026-09.n393). A message row gains its kind, so a group thread can hold status lines;
    /// every row already stored is an ordinary message. A group's members are rows of their own, in roster order, each
    /// with the leave and rejoin clocks that guard it (`groups` in knit-next's database, which keeps the clocks in
    /// status lines instead).
    private static let v3 = [
        "ALTER TABLE messages ADD COLUMN kind INTEGER NOT NULL DEFAULT 0",
        """
        CREATE TABLE groups (
            groupId BLOB NOT NULL PRIMARY KEY,
            name BLOB NOT NULL,
            createdBy BLOB NOT NULL,
            createdAt INTEGER NOT NULL,
            nameUpdatedAt INTEGER NOT NULL,
            hasLeft INTEGER NOT NULL,
            photoHash BLOB,
            photoUpdatedAt INTEGER
        ) STRICT
        """,
        """
        CREATE TABLE group_members (
            groupId BLOB NOT NULL,
            nodeId BLOB NOT NULL,
            position INTEGER NOT NULL,
            departed INTEGER NOT NULL,
            leftAt INTEGER,
            rejoinedAt INTEGER,
            PRIMARY KEY (groupId, nodeId)
        ) STRICT
        """,
    ]

    /// Schema v4: photos (ADR 2026-10.nh55). `blobs` indexes the blobs held, whose bytes live in files beside the
    /// database (``SQLBlobStore``). A peer gains the photo shown and the one its newest profile names, and our own
    /// profile gains its photo. Every row already stored has none.
    private static let v4 = [
        """
        CREATE TABLE blobs (
            hash BLOB NOT NULL PRIMARY KEY,
            mime BLOB NOT NULL,
            size INTEGER NOT NULL,
            storedAt INTEGER NOT NULL
        ) STRICT
        """,
        "ALTER TABLE peers ADD COLUMN avatarHash BLOB",
        "ALTER TABLE peers ADD COLUMN advertisedAvatarHash BLOB",
        "ALTER TABLE own_profile ADD COLUMN avatarHash BLOB",
    ]

    /// Schema v5: photos in chats (ADR 2026-10.nh55). A message gains what it carries: the blob's hash, its type, the
    /// key that opens a sealed one, and a file's name and size (`MessageEntity.attachment*`). Every row already stored
    /// carries nothing.
    private static let v5 = [
        "ALTER TABLE messages ADD COLUMN attachmentHash BLOB",
        "ALTER TABLE messages ADD COLUMN attachmentMime BLOB",
        "ALTER TABLE messages ADD COLUMN attachmentKey BLOB",
        "ALTER TABLE messages ADD COLUMN attachmentName BLOB",
        "ALTER TABLE messages ADD COLUMN attachmentSize INTEGER",
        "CREATE INDEX messages_attachmentHash ON messages (attachmentHash) WHERE attachmentHash IS NOT NULL",
    ]

    /// Schema v6: the people the user blocked (ADR 2026-10.5wgg), by node id, and the device tags their profiles carried
    /// (`SettingsStore.blockedNodeIds` and `blockedDeviceTags`). A database that predates it blocks nobody.
    private static let v6 = [
        "CREATE TABLE blocked_nodes (nodeId BLOB NOT NULL PRIMARY KEY) STRICT",
        "CREATE TABLE blocked_device_tags (deviceTag BLOB NOT NULL PRIMARY KEY) STRICT",
    ]

    /// Schema v7: what the content filter made of a message's words (ADR 2026-10.e4kz), knit-next's
    /// `MessageEntity.moderation` with one code of this port's own, 2 for a message not yet screened. Every row already
    /// stored reads 0, shown as it always was. The partial index keeps a launch's look for unscreened rows to those rows.
    private static let v7 = [
        "ALTER TABLE messages ADD COLUMN moderation INTEGER NOT NULL DEFAULT 0",
        "CREATE INDEX messages_waiting ON messages (seq) WHERE moderation = 2",
    ]

    /// Schema v8: the ids of deleted messages (ADR 2026-10.u7cq), each with when it may be forgotten, so a carrier that
    /// re-serves a deleted message's frame cannot bring it back, and the photo it carried, whose bytes stay while custody
    /// carries the frame. Android keeps no ids. A database that predates it has deleted nothing.
    private static let v8 = [
        "CREATE TABLE deleted_messages (id BLOB NOT NULL PRIMARY KEY, expiresAt INTEGER NOT NULL, attachmentHash BLOB) STRICT",
        "CREATE INDEX deleted_messages_expiresAt ON deleted_messages (expiresAt)",
    ]

    /// Schema v9: reactions (`reactions` in knit-next), one row per message and reactor, a retraction kept as a row with no
    /// emoji so it can beat an older add that arrives after it. There is no foreign key: a reaction may land before its
    /// message, and the message store clears a deleted message's reactions itself. The primary key leads with
    /// `messageId`, so it serves the join from a thread's messages. A database that predates it holds none.
    private static let v9 = [
        """
        CREATE TABLE reactions (
            messageId BLOB NOT NULL,
            reactor BLOB NOT NULL,
            emoji BLOB,
            updatedAt INTEGER NOT NULL,
            PRIMARY KEY (messageId, reactor)
        ) STRICT
        """
    ]

    /// Schema v10: a photo's upright size in pixels, read from its bytes on this phone (ADR 2026-10.6cas), so a thread
    /// holds its place at its shape before it decodes. Local only, as knit-next's `voiceDurationMs` and `voicePeaks` are:
    /// nothing on the wire carries it. Every row already stored reads no size until a launch reads it.
    private static let v10 = [
        "ALTER TABLE messages ADD COLUMN attachmentWidth INTEGER",
        "ALTER TABLE messages ADD COLUMN attachmentHeight INTEGER",
    ]

    /// Schema v11: whether a photo has more than one frame, read beside its size (ADR 2026-10.6cas), so a line about a
    /// message names a GIF from its frames, as knit-next's database v17 does. Local only, like the size. A row sized
    /// before it reads no answer, which a launch reads again with the size.
    private static let v11 = [
        "ALTER TABLE messages ADD COLUMN attachmentAnimated INTEGER"
    ]

    /// Schema v12: the names a photo goes by on this phone, so a picture is sealed once (ADR 2026-10.f3mv, knit-next
    /// ADR 2026-10.mptm and its database v20). `attachmentPlainHash` is the SHA-256 of a sealed photo's plaintext, and
    /// `attachmentSourceHash` the picker's own bytes for one of our sends whose preparing changed them. Local only, like
    /// the size. Every row already stored names neither: a sealed one learns its plaintext when it is saved.
    private static let v12 = [
        "ALTER TABLE messages ADD COLUMN attachmentPlainHash BLOB",
        "ALTER TABLE messages ADD COLUMN attachmentSourceHash BLOB",
        "CREATE INDEX messages_attachmentPlainHash ON messages (attachmentPlainHash) WHERE attachmentPlainHash IS NOT NULL",
    ]

    /// Schema v13: replies (ADR 2026-10.mn29). A message gains the quote it carries, as its author took it: the quoted
    /// message's id, its author's node id and name, a snippet of its words, and whether it carried an attachment
    /// (`MessageEntity.replyTo*`, Android's names). A row is a reply when `replyToId` is set. Every row already stored
    /// quotes nothing.
    private static let v13 = [
        "ALTER TABLE messages ADD COLUMN replyToId BLOB",
        "ALTER TABLE messages ADD COLUMN replyToAuthorId BLOB",
        "ALTER TABLE messages ADD COLUMN replyToAuthor BLOB",
        "ALTER TABLE messages ADD COLUMN replyToSnippet BLOB",
        "ALTER TABLE messages ADD COLUMN replyToHasAttachment INTEGER NOT NULL DEFAULT 0",
    ]

    /// Schema v14: mentions. A message gains the people it mentions (`MessageEntity.mentions`, Android's name), as one
    /// value: the CBOR array its frame carries them in, each a `Mention` as KnitWire writes it, or `NULL` for none.
    /// Every row already stored mentions nobody.
    private static let v14 = [
        "ALTER TABLE messages ADD COLUMN mentions BLOB"
    ]

    /// Schema v15: unread (ADR 2026-10.frmj). A message gains whether nobody has read it: set when someone else's ordinary
    /// message is first stored, and cleared when its thread is read. Android keeps a per-thread watermark of the sender's
    /// clock in its settings instead. Every row already stored reads as read, so an update brings no flood of counts. The
    /// partial index holds only unread rows, which reading keeps few.
    private static let v15 = [
        "ALTER TABLE messages ADD COLUMN unread INTEGER NOT NULL DEFAULT 0",
        "CREATE INDEX messages_unread ON messages (conversationId) WHERE unread = 1",
    ]

    /// Schema v16: prekeys (ADR 2026-10.5sk9). A peer gains its verified ratchet prekey and that prekey's own watermark,
    /// the version of the profile that last set or cleared it (`PeerEntity.prekeyId`, `prekeyPub`, `prekeySig` and
    /// `prekeyProfileAt`, which Android keeps null where this keeps 0). Our own profile gains the id of the prekey it
    /// carries. Every row already stored has none, and every peer's first profile after the update sets the watermark.
    private static let v16 = [
        "ALTER TABLE peers ADD COLUMN prekeyId INTEGER",
        "ALTER TABLE peers ADD COLUMN prekeyPub BLOB",
        "ALTER TABLE peers ADD COLUMN prekeySig BLOB",
        "ALTER TABLE peers ADD COLUMN prekeyProfileAt INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE own_profile ADD COLUMN prekeyId INTEGER",
    ]

    /// The migrator that brings any database this build knows up to date.
    ///
    /// A database a newer build migrated further opens as it is: every migration only adds, so this build reads
    /// the columns it knows and leaves the rest alone.
    static var migrator: DatabaseMigrator {
        var registered = DatabaseMigrator()
        for migration in migrations {
            registered.registerMigration(migration.identifier) { db in
                for statement in migration.statements {
                    try db.execute(sql: statement)
                }
            }
        }
        return registered
    }
}
