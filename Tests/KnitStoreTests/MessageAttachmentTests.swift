import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// What a message carries, kept by every message store (schema v5 for the SQL one, ADR 2026-10.nh55).
@Suite struct MessageAttachmentTests {
    private static let kinds = RepositoryKind.allCases

    private let alice = fixtureNodeId(1)
    private let bob = fixtureNodeId(2)

    private func message(_ id: String, in conversation: String, carrying attachment: MessageAttachment?) -> MessageRecord {
        MessageRecord(
            id: id, senderId: bob, recipientId: nil, conversationId: conversation, body: "", sentAt: 1, attachment: attachment)
    }

    /// A hash of one digit, `seed`, repeated.
    private func hash(_ seed: Int) -> BlobHash {
        BlobHash(String(repeating: String(seed % 10), count: 64)) ?? .empty
    }

    @Test(arguments: kinds)
    func aMessageKeepsWhatItCarries(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        let room = message("room", in: Conversations.nearby, carrying: MessageAttachment(hash: hash(1), mime: "image/jpeg"))
        let sealed = message(
            "dm", in: bob.string, carrying: MessageAttachment(hash: hash(2), mime: "image/png", key: "a2V5IGJ5dGVz\u{0}"))
        let file = message(
            "file",
            in: bob.string,
            carrying: MessageAttachment(hash: hash(3), mime: "application/pdf", key: "aw==", name: "plan.pdf", size: 4096)
        )
        let plain = message("plain", in: bob.string, carrying: nil)
        for record in [room, sealed, file, plain] {
            store.save(record)
        }
        #expect(store.message("room") == room)
        #expect(store.message("dm") == sealed)
        #expect(store.message("file") == file)
        #expect(store.message("plain")?.attachment == nil)
        #expect(store.messages(in: bob.string).compactMap(\.attachment) == [sealed.attachment, file.attachment].compactMap(\.self))
    }

    /// Every write keeps the attachment: a column left out of a write would blank it the next time the row moves.
    @Test(arguments: kinds)
    func everyWriteKeepsTheAttachment(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        var ours = message("ours", in: bob.string, carrying: MessageAttachment(hash: hash(4), mime: "image/jpeg", key: "aw=="))
        ours.senderId = alice
        ours.recipientId = bob
        ours.pendingKey = true
        store.save(ours)
        store.clearPendingKey("ours")
        store.markDelivered("ours", via: .unknown)
        #expect(store.message("ours")?.attachment == ours.attachment)
        ours.body = "a caption added"
        store.save(ours)
        #expect(store.message("ours")?.attachment == ours.attachment)
        #expect(!store.insertIfAbsent(message("ours", in: bob.string, carrying: nil)))
        #expect(store.message("ours")?.attachment == ours.attachment, "a re-served frame changes nothing")
    }

    @Test(arguments: kinds)
    func theStoreNamesTheBlobsItsMessagesCarry(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        #expect(store.attachmentHashes().isEmpty)
        store.save(message("a", in: Conversations.nearby, carrying: MessageAttachment(hash: hash(5))))
        store.save(message("b", in: "g-group", carrying: MessageAttachment(hash: hash(6))))
        store.save(message("c", in: "g-group", carrying: MessageAttachment(hash: hash(5))))
        store.save(message("d", in: "g-group", carrying: nil))
        #expect(store.attachmentHashes() == [hash(5), hash(6)])
        store.deleteMessages(in: "g-group", at: 0)
        #expect(store.attachmentHashes() == [hash(5)], "a thread that goes takes its photos' names with it")
    }

    /// Android's `attachmentsNeedingFetch`: the sender of the earliest message carrying each blob, by `sentAt` and then
    /// by id, so a re-armed fetch asks that author first (knit-next ADR 2026-10.f7gg).
    @Test(arguments: kinds)
    func theEarliestMessageCarryingABlobNamesItsSender(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        let carol = fixtureNodeId(3)
        var late = message("a-late", in: Conversations.nearby, carrying: MessageAttachment(hash: hash(7)))
        late.sentAt = 9
        var early = message("z-early", in: "g-group", carrying: MessageAttachment(hash: hash(7)))
        early.senderId = alice
        early.sentAt = 2
        var tied = message("b-tied", in: Conversations.nearby, carrying: MessageAttachment(hash: hash(8)))
        tied.senderId = carol
        tied.sentAt = 4
        var tiedFirst = message("a-tied", in: Conversations.nearby, carrying: MessageAttachment(hash: hash(8)))
        tiedFirst.sentAt = 4
        for record in [late, early, tied, tiedFirst, message("plain", in: bob.string, carrying: nil)] {
            store.save(record)
        }
        #expect(store.attachmentSenders(among: [hash(7), hash(8), hash(9)]) == [hash(7): alice, hash(8): bob])
        #expect(store.attachmentSenders(among: [hash(8)]) == [hash(8): bob])
        #expect(store.attachmentSenders(among: []).isEmpty)
        // Its thread too: whom a holder serves first (`MessageDao.conversationOfAttachment`, knit-next ADR 2026-10.nsr7).
        #expect(store.conversation(ofAttachment: hash(7)) == "g-group")
        #expect(store.conversation(ofAttachment: hash(8)) == Conversations.nearby)
        #expect(store.conversation(ofAttachment: hash(9)) == nil)
    }

    /// `MessageDao.attachmentFetchRows` (knit-next `385bfba0`): every row naming each blob, earliest first, with when it
    /// was sent and whether it is a DM's, for `PullThroughGate` (knit-next ADR 2026-10.2drc).
    @Test(arguments: kinds)
    func everyRowNamingABlobIsReadEarliestFirstWithWhetherItIsADms(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        var dm = message("b-dm", in: alice.string, carrying: MessageAttachment(hash: hash(7)))
        dm.recipientId = alice
        dm.sentAt = 4
        var tied = message("a-post", in: "g-group", carrying: MessageAttachment(hash: hash(7)))
        tied.senderId = alice
        tied.sentAt = 4
        var late = message("c-room", in: Conversations.nearby, carrying: MessageAttachment(hash: hash(8), mime: "image/png"))
        late.sentAt = 9
        for record in [dm, tied, late, message("plain", in: bob.string, carrying: nil)] {
            store.save(record)
        }
        let rows = store.attachmentRows(among: [hash(7), hash(8), hash(9)])
        #expect(
            rows[hash(7)] == [
                AttachmentRow(id: "a-post", senderId: alice, sentAt: 4, isDM: false, conversationId: "g-group"),
                AttachmentRow(id: "b-dm", senderId: bob, sentAt: 4, isDM: true, conversationId: alice.string),
            ], "a tie broken by the id's bytes")
        let room = AttachmentRow(
            id: "c-room", senderId: bob, sentAt: 9, isDM: false, conversationId: Conversations.nearby, mime: "image/png")
        #expect(rows[hash(8)] == [room], "with its thread and its type")
        #expect(rows[hash(9)] == nil && store.attachmentRows(among: []).isEmpty)
        #expect(store.attachmentSenders(among: [hash(7), hash(8)]) == [hash(7): alice, hash(8): bob], "the earliest row's sender")
        #expect(store.allAttachmentRows() == [hash(7): rows[hash(7)] ?? [], hash(8): [room]], "every row naming a blob, in the same order")
    }

    /// More hashes than one `IN (…)` list binds are read in batches, every one answered.
    @Test(arguments: kinds)
    func manyHashesAreReadInBatches(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        let hashes = (0..<1200).compactMap { index in
            let hex = String(index, radix: 16)
            return BlobHash(String(repeating: "0", count: 64 - hex.count) + hex)
        }
        for (index, named) in hashes.enumerated() {
            store.save(message("m-\(index)", in: Conversations.nearby, carrying: MessageAttachment(hash: named)))
        }
        let rows = store.attachmentRows(among: Set(hashes))
        #expect(rows.count == hashes.count && rows.values.allSatisfy { $0.count == 1 })
    }
}
