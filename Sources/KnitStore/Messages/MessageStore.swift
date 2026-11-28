public import KnitWire

/// What a message carries besides its text (`MessageEntity.attachment*` in knit-next): a photo, or a file or voice
/// note this build shows only as a label.
///
/// A room post's photo is public: its blob is the photo itself. A DM's or a group message's is sealed
/// (`AttachmentCrypto`): its blob is the ciphertext, and ``key`` opens it, which only the sealed message carried.
public struct MessageAttachment: Sendable, Equatable {
    /// The blob's hash: of the photo in the room, of its ciphertext in a DM or a group.
    public var hash: BlobHash
    /// The type the sender gave it, `image/jpeg` for most photos; `nil` when it gave none.
    public var mime: String?
    /// The base64 key that opens a sealed blob, or `nil` for a room post's.
    public var key: String?
    /// A file's name, which only a file carries.
    public var name: String?
    /// The plaintext length in bytes, before sealing, that its sender declared: always for a file, and for a photo from
    /// 1,000,000 bytes (knit-next ADR 2026-10.js2p). A label, never a bound.
    public var size: Int64?
    /// A photo's size, and whether it moves, read from its bytes on this phone: `nil` until they are here and have been
    /// read, and for anything but a photo. It never crosses the wire, as knit-next's voice-note fields never do.
    public var dimensions: PhotoDimensions?
    /// The SHA-256 of a sealed blob's plaintext, which names the picture apart from any one seal: written as we seal
    /// it, as its bytes land, or as it is saved, and `nil` for a room post's, whose ``hash`` already is that (knit-next
    /// `MessageEntity.attachmentPlainHash`, ADR 2026-10.f3mv). Local only.
    public var plainHash: BlobHash?
    /// The hash of the bytes the picker handed over for one of our sends, when preparing them changed them, so the
    /// same original picked again is found (`attachmentSourceHash`). Local only.
    public var sourceHash: BlobHash?
    /// The SHA-256 of a JPEG's plaintext with its EXIF APP1 segments left out (`ExiflessJPEG`), which Save writes so a
    /// saved picture that Photos gave new EXIF is still found when it is picked again (ADR 2026-10.f3mv, #12). It answers
    /// only a pick, and is checked against the opened plaintext every time. Local only, and no frame ever fills it.
    public var exiflessHash: BlobHash?
    /// A voice note's length and waveform, read from its bytes on this phone (`MessageEntity.voiceDurationMs` and
    /// `voicePeaks`): `nil` until they are here and have been read, and for anything but a voice note. Local only.
    public var voice: VoiceDescription?

    /// An attachment.
    public init(
        hash: BlobHash, mime: String? = nil, key: String? = nil, name: String? = nil, size: Int64? = nil,
        dimensions: PhotoDimensions? = nil, plainHash: BlobHash? = nil, sourceHash: BlobHash? = nil, exiflessHash: BlobHash? = nil,
        voice: VoiceDescription? = nil
    ) {
        self.hash = hash
        self.mime = mime
        self.key = key
        self.name = name
        self.size = size
        self.dimensions = dimensions
        self.plainHash = plainHash
        self.sourceHash = sourceHash
        self.exiflessHash = exiflessHash
        self.voice = voice
    }
}

/// A message in a thread (`MessageEntity` in knit-next, the fields this port reads): ours, one delivered to us, or
/// a status line about an event (``kind``).
public struct MessageRecord: Sendable, Equatable {
    /// The frame id, which a receipt acknowledges.
    public var id: String
    /// The author.
    public var senderId: NodeId
    /// The recipient, for a DM; `nil` for a room post.
    public var recipientId: NodeId?
    /// The thread (``Conversations``).
    public var conversationId: String
    /// The text, at most 2000 UTF-16 units.
    public var body: String
    /// The author's clock, clamped to five minutes past ours on the way in, so a far-future post cannot pin
    /// itself to the top of a thread.
    public var sentAt: Int64
    /// When it reached us by our own clock, or `nil` for our own message.
    public var arrivedAt: Int64?
    /// Ours only: a receipt came back. For a DM that means its recipient has it; for a room post, that someone
    /// does.
    public var delivered: Bool
    /// Ours only: waiting for a key, sealed and sent once one pins. A DM waits for its recipient's, and a group
    /// message for any member's.
    public var pendingKey: Bool
    /// A message, or a status line. For a status line, ``senderId`` is whom the event is about.
    public var kind: MessageKind
    /// The photo or file it carries, or `nil`.
    public var attachment: MessageAttachment?
    /// What the content filter made of its words.
    public var moderation: MessageModeration
    /// The message it replies to, as its author quoted it, or `nil` (ADR 2026-10.mn29).
    public var replyTo: MessageReply?
    /// The people it mentions, in the order its author picked them, each carried in ``body``.
    public var mentions: [MessageMention]
    /// How far ``replyTo`` was checked against the original it names (`replyCheck`, knit-next ADR 2026-10.gpa3). Ours, and
    /// a row that quotes nothing, stay ``QuoteCheck/unchecked``: we quoted a row we held.
    public var replyCheck: QuoteCheck
    /// What the content filter made of ``replyTo``'s words (`replyToFlagged`), apart from ``moderation``, which is the
    /// body's: the sender's words screened while the quote is unchecked, else the original's own verdict. Android's column
    /// holds 0 or 1; ``MessageModeration/waiting`` is this port's, as it is for the body.
    public var quoteModeration: MessageModeration
    /// The plane its first evidence came by (`MessageEntity.receivedVia`, knit-next ADR 2026-10.e42d): for someone else's
    /// message, the copy first stored, since ``MessageStore/insertIfAbsent(_:)`` keeps the first crossing; for ours, the
    /// receipt that first flipped ``delivered`` (``MessageStore/markDelivered(_:via:)``), and until then whatever its
    /// first stored copy came by, which means nothing while ``delivered`` is false. No save ever changes it on a row held.
    public var receivedVia: DeliveryPlane

    /// Makes a record.
    public init(
        id: String,
        senderId: NodeId,
        recipientId: NodeId?,
        conversationId: String,
        body: String,
        sentAt: Int64,
        arrivedAt: Int64? = nil,
        delivered: Bool = false,
        pendingKey: Bool = false,
        kind: MessageKind = .message,
        attachment: MessageAttachment? = nil,
        moderation: MessageModeration = .clear,
        replyTo: MessageReply? = nil,
        mentions: [MessageMention] = [],
        replyCheck: QuoteCheck = .unchecked,
        quoteModeration: MessageModeration = .clear,
        receivedVia: DeliveryPlane = .unknown
    ) {
        self.id = id
        self.senderId = senderId
        self.recipientId = recipientId
        self.conversationId = conversationId
        self.body = body
        self.sentAt = sentAt
        self.arrivedAt = arrivedAt
        self.delivered = delivered
        self.pendingKey = pendingKey
        self.kind = kind
        self.attachment = attachment
        self.moderation = moderation
        self.replyTo = replyTo
        self.mentions = mentions
        self.replyCheck = replyCheck
        self.quoteModeration = quoteModeration
        self.receivedVia = receivedVia
    }
}

/// The message threads (`MessageRepository` in knit-next).
public protocol MessageStore: MessageRetaining {
    /// The message `id`, or `nil`.
    func message(_ id: String) -> MessageRecord?

    /// Whether `id` is held, or was deleted and is still remembered: the gate that keeps a re-served frame from
    /// notifying twice, and a deleted one from coming back (ADR 2026-10.u7cq).
    func contains(_ id: String) -> Bool

    /// Stores `message` unless its id is held or remembered as deleted, and answers whether it did. A re-served frame
    /// carries the same signed bytes, so it can never say anything new.
    @discardableResult
    func insertIfAbsent(_ message: MessageRecord) -> Bool

    /// Stores `message`, replacing any row with its id, except its ``MessageRecord/receivedVia``: a row held keeps the
    /// plane its first evidence came by, which only ``markDelivered(_:via:)`` moves.
    func save(_ message: MessageRecord)

    /// Marks our message `id` delivered by a receipt that came over `plane`, and answers whether that changed anything. Only
    /// the receipt that flips the tick records its plane, so the first evidence wins and a later copy rewrites nothing
    /// (`MessageDao.markReceived`, knit-next `MessageDao.kt:190-207`).
    @discardableResult
    func markDelivered(_ id: String, via plane: DeliveryPlane) -> Bool

    /// Our DMs to `recipient` still waiting for their key, oldest first.
    func pendingKey(to recipient: NodeId) -> [MessageRecord]

    /// Our messages in the thread `conversationId` still waiting for a key, oldest first: a group's.
    func pendingKey(in conversationId: String) -> [MessageRecord]

    /// Clears `id`'s pending-key flag once it has been sealed and sent.
    func clearPendingKey(_ id: String)

    /// The threads `author` has written in: part of what makes a thread accepted rather than a request. A status
    /// line counts, as on Android (`MessageDao.kt:294`), so the creator's own "created" line accepts a group.
    func conversations(authoredBy author: NodeId) -> Set<String>

    /// Who wrote an ordinary message in `conversationId`; status lines never count (`MessageDao.sendersIn`). A group
    /// is accepted when one of them is someone we know.
    func senders(in conversationId: String) -> Set<NodeId>

    /// A thread's messages in reading order: by `sentAt`, ties in the order they were stored.
    func messages(in conversationId: String) -> [MessageRecord]

    /// The newest message of every thread, newest thread first, never one `blocked` wrote: what a list row shows for
    /// its thread (`observeNewestPerConversation` in knit-next). A thread's newest is the last in its reading order, and
    /// a status line is never one, so a thread of nothing but status lines, or of nothing but what blocked people
    /// wrote, has no head (`observeDistinctConversations`).
    func threadHeads(excludingSenders blocked: Set<NodeId>) -> [MessageRecord]

    /// Reads every message of `conversationId`, and answers whether one was unread. A message is unread from when it is
    /// first stored, if ``MessageRecord/arrivesUnread``, until its thread is read; no save changes that (ADR 2026-10.frmj).
    @discardableResult
    func markRead(in conversationId: String) -> Bool

    /// How many unread messages each thread holds, never counting one `blocked` wrote, by the threads' ids' bytes. A
    /// thread with none has no entry.
    func unreadCounts(excludingSenders blocked: Set<NodeId>) -> [ExactKey: Int]

    /// Removes the message `id` at `now`, with its reactions, and answers what it was, or `nil` when nothing is held
    /// under that id. An ordinary message's id is remembered until ``DeletedMessages/expiry(sentAt:deletedAt:limits:)``,
    /// so a carrier that re-serves its frame cannot bring it back (ADR 2026-10.u7cq). A status line's is not: its id is
    /// our own, and a later change to the group must be able to write it again.
    @discardableResult
    func deleteMessage(_ id: String, at now: Int64) -> MessageRecord?

    /// Removes every row of `conversationId` at `now`, status lines and reactions included, remembering each ordinary
    /// message's id as ``deleteMessage(_:at:)`` does, and answers what it removed: what deleting a chat and leaving a
    /// group do to its thread.
    @discardableResult
    func deleteMessages(in conversationId: String, at now: Int64) -> [MessageRecord]

    /// Forgets every deleted id remembered only until before `now`: no carrier holds those frames any more.
    func pruneDeleted(before now: Int64)

    /// The photos the deleted messages still remembered carried, by their frames' ids' bytes.
    func deletedAttachments() -> [DeletedAttachment]

    /// Every thread with a row of any kind, status lines included. A group whose thread was deleted has none, and
    /// leaves the chat list until its next row (ADR 2026-10.u7cq).
    func conversationIds() -> Set<String>

    /// The blobs the messages carry, whatever their thread (`MessageDao.attachmentHashes`): whether a photo landing is
    /// one a message shows. What is fetched and kept reads ``allAttachmentRows()``, which says whose thread each is in
    /// (knit-ios #21).
    func attachmentHashes() -> Set<BlobHash>

    /// Every message carrying a blob, by its blob, earliest first as ``attachmentRows(among:)`` orders them: what the
    /// engine fetches and keeps, read with each row's thread so a message request's photo is neither (knit-ios #21). A read
    /// that fails answers none.
    func allAttachmentRows() -> [BlobHash: [AttachmentRow]]

    /// Every message carrying each of `hashes`, earliest first, by `sentAt` and then by id, its bytes compared
    /// (`MessageDao.attachmentFetchRows`, knit-next `385bfba0`): what a fetch of that blob is judged on, its one nameable
    /// holder and its pull-through's deadline (knit-next ADR 2026-10.2drc). A hash no message carries has no entry, and a
    /// read that fails answers none.
    func attachmentRows(among hashes: Set<BlobHash>) -> [BlobHash: [AttachmentRow]]

    /// The thread of the earliest message carrying blob `hash`, by `sentAt` and then by id, or `nil` when none does
    /// (`MessageDao.conversationOfAttachment`): whom a holder serves first (knit-next ADR 2026-10.nsr7).
    func conversation(ofAttachment hash: BlobHash) -> String?

    /// What the messages carry whose size this phone has not read, each blob once with the key that opens it, the latest
    /// stored first: all of it for a launch to read the sizes of, or only blob `hash`'s, which has just landed. Files and
    /// voice messages are among them, and never get a size.
    func unsizedAttachments(named hash: BlobHash?) -> [MessageAttachment]

    /// Records the size of the photo in blob `hash` on every message that carries it, and answers whether that changed
    /// anything.
    @discardableResult
    func setAttachmentDimensions(_ hash: BlobHash, to dimensions: PhotoDimensions) -> Bool

    /// Every message carrying a voice note this phone has not read the length of, one per message, the latest stored first,
    /// with no limit: all of them for a launch, or only blob `hash`'s. A voice note is an `audio/` type, its bytes compared
    /// as `VoiceAudio.isVoice`'s `startsWith` compares them, and a row is read until it has a duration
    /// (`MessageDao.voiceMetaWanted`). Whether its blob is held is the caller's to ask.
    func undescribedVoiceNotes(named hash: BlobHash?) -> [MessageAttachment]

    /// Records `description` as it is, both halves, on every message carrying blob `hash` (`MessageDao.setVoiceMeta`), and
    /// answers whether that changed anything. An empty one writes nothing, as Android skips it.
    @discardableResult
    func setVoiceDescription(_ description: VoiceDescription, named hash: BlobHash) -> Bool

    /// The pictures held under a name `bytesHash` could be, best first (`MessageDao.identityFor`, ADR 2026-10.f3mv): a
    /// sealed one whose plaintext it is, one of our sends whose picked bytes it is, or a room post's, which it names
    /// outright. A moving one comes first, then a room post's, since its public name is the one most phones nearby hold,
    /// then the earliest. A sealed one that has no plaintext name never answers, or its ciphertext's hash would stand for
    /// the plaintext's. At most 16 are read. Whether each blob is still held is the caller's to ask.
    func identities(matching bytesHash: BlobHash) -> [MessageAttachment]

    /// The pictures Save named by EXIF-less name `exiflessHash` (``MessageAttachment/exiflessHash``, ADR 2026-10.f3mv,
    /// #12), in ``identities(matching:)``'s order and under its guard: a picture with a type, and a sealed one only once
    /// it has a plaintext name. At most 16 are read. The name is never trusted on its own: the caller opens each blob and
    /// names its plaintext again.
    func identities(exifless exiflessHash: BlobHash) -> [MessageAttachment]

    /// The messages that carry a sealed copy of the plaintext `plainHash`, the earliest first by `sentAt` and then by
    /// id (`MessageDao.sealedHolding`, before its author's test).
    func sealedCopies(of plainHash: BlobHash) -> [MessageRecord]

    /// The key of a message carrying sealed blob `hash` that does not know its plaintext yet, or `nil` when none
    /// wants it (`MessageDao.attachmentKeyWantingPlain`).
    func keyWantingPlainHash(_ hash: BlobHash) -> String?

    /// Records `plainHash` on every sealed message carrying blob `hash` that has none, and answers whether that changed
    /// anything (`MessageDao.setAttachmentPlainHash`).
    @discardableResult
    func setAttachmentPlainHash(_ hash: BlobHash, to plainHash: BlobHash) -> Bool

    /// Records `exiflessHash` as the EXIF-less name of every message carrying blob `hash` under `key`, the pair Save
    /// opened, sealed or a room post's with no key, and answers whether that changed anything. A name already there is
    /// overwritten, so a later walk's name replaces an earlier one at the next Save (ADR 2026-10.f3mv, #12).
    @discardableResult
    func setAttachmentExiflessHash(_ hash: BlobHash, key: String?, to exiflessHash: BlobHash) -> Bool

    /// Records what the content filter made of message `id`'s words, and answers whether that changed anything. In the
    /// same write, every reply whose quote of `id` was verified takes the new verdict as its quote's
    /// (``MessageRecord/quoteModeration``): an original screened after its reply settled reaches the reply, and none is
    /// missed between the two (knit-next ADR 2026-10.gpa3; Android screens before it stores, so it never needs this).
    @discardableResult
    func setModeration(_ id: String, to moderation: MessageModeration) -> Bool

    /// Records what the content filter made of reply `id`'s quoted words, only while the quote is unchecked and its screen
    /// waits, and answers whether it did: an original that landed meanwhile settled the quote with its own verdict, which
    /// the sender's words no longer speak for (`InboundPipeline.quoteOnArrival`).
    @discardableResult
    func setQuoteModeration(_ id: String, to moderation: MessageModeration) -> Bool

    /// The messages whose words, or whose unchecked quote's words, are still ``MessageModeration/waiting`` to be
    /// screened, in the order they were stored: what a launch screens when the app stopped before it could.
    func waitingForModeration() -> [MessageRecord]

    /// Writes `settlement` into reply `id`'s quote columns, once: only while it is still ``QuoteCheck/unchecked``, and
    /// touching only the quote's words, its attachment flag, its check and its verdict, never the rest of the row
    /// (`MessageDao.applyQuoteVerdict`). A verified settlement takes its verdict from the original as held when it writes,
    /// in the same write, so a screen of the original that lands between the judging and the write is not lost. Answers
    /// whether it wrote.
    @discardableResult
    func settleQuote(_ id: String, _ settlement: QuoteSettlement) -> Bool

    /// Gives reply `id`, verified and still waiting on its original's screen, the original's verdict as held now, and
    /// answers whether that changed anything: for a reply judged before its insert, whose original's screen may have landed
    /// between that judging and the insert.
    @discardableResult
    func refreshQuoteModeration(_ id: String) -> Bool

    /// Up to `limit` unchecked replies quoting `originalId`, by anyone but `me` (`MessageDao.repliesAwaiting`): what an
    /// original settles as it lands. A settled reply leaves the set, so the caller pages by asking again.
    func repliesAwaiting(_ originalId: String, me: NodeId, limit: Int) -> [MessageRecord]

    /// Up to `limit` unchecked replies by anyone but `me` whose original is held (`MessageDao.unsettledQuotes`): the backlog
    /// a start settles. A reply whose original is not held stays out, so the set only shrinks as it is worked.
    func unsettledQuotes(me: NodeId, limit: Int) -> [MessageRecord]

    /// Stores `reaction` unless the one held for its message and reactor is as new or newer, or its message is
    /// remembered as deleted, and answers whether it did (`ReactionRepository.apply`). Strictly newer wins and a tie
    /// keeps what is held, so out-of-order adds, replacements and retractions converge, and a re-served frame changes
    /// nothing. Android reads, then writes, in one transaction; here the check and the write are one statement.
    @discardableResult
    func applyReaction(_ reaction: ReactionRecord) -> Bool

    /// The reaction `reactor` holds on message `messageId`, a retraction included, or `nil` when they never reacted.
    func reaction(on messageId: String, by reactor: NodeId) -> ReactionRecord?

    /// The reactions standing on the ordinary messages of `conversationId` held now, oldest first, ties by the
    /// message's id and then the reactor's, both by their bytes. Retractions, reactions to status lines and reactions
    /// whose message is not held are left out.
    func reactions(in conversationId: String) -> [ReactionRecord]

    /// Forgets every reaction, retractions included, updated before `cutoff` whose message is not held
    /// (`ReactionDao.deleteOrphansOlderThan`).
    func pruneOrphanReactions(updatedBefore cutoff: Int64)
}

extension MessageRecord {
    /// Whether it is stored unread: someone else's ordinary message, which reached us by our own clock. Ours has no
    /// ``arrivedAt``, and a status line is never one (ADR 2026-10.frmj).
    public var arrivesUnread: Bool {
        kind == .message && arrivedAt != nil
    }
}

extension MessageStore {
    /// Who sent the earliest message carrying each of `hashes` (``attachmentRows(among:)``, `MessageDao.attachmentsNeedingFetch`):
    /// the one holder a fetch of that blob can name (knit-next ADR 2026-10.f7gg). A hash no message carries has no entry.
    public func attachmentSenders(among hashes: Set<BlobHash>) -> [BlobHash: NodeId] {
        attachmentRows(among: hashes).compactMapValues { $0.first?.senderId }
    }

    /// The newest message of every thread, newest thread first, whoever wrote it.
    public func threadHeads() -> [MessageRecord] {
        threadHeads(excludingSenders: [])
    }
}
