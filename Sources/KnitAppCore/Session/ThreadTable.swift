public import KnitMesh
public import KnitStore
public import KnitWire

/// Every thread at once, as the list screens read it: each thread's newest message, the groups we are in, and which
/// threads are a stranger's message requests (`ConversationTable` in knit-next). One read per change, never a whole
/// thread. What blocked people wrote is left out, and so is a DM with one of them (ADR 2026-10.5wgg).
public struct ThreadTable: Sendable {
    /// A thread waiting as a request: a stranger's DM, or a group nobody we know has written in.
    public struct Request: Sendable, Equatable {
        /// The thread's conversation id.
        public var id: String
        /// Its newest message, or `nil` for a group of nothing but status lines.
        public var head: MessageRecord?
        /// The group it is, if it is one.
        public var group: GroupRecord?
        /// When the sender's request to be added back was first seen, if one stands: they added us, by link or by scan
        /// (``KnitStore/ContactRequest``, ADR 2026-11.a25p). A DM's alone.
        public var addedUsAt: Int64?

        /// When it last moved: its newest message, a group's creation, or when the sender added us.
        public var lastActivity: Int64 { head?.sentAt ?? group?.createdAt ?? addedUsAt ?? 0 }

        /// Whether the sender added us, by link or by scan, and waits to be added back.
        public var addedUs: Bool { addedUsAt != nil }
    }

    /// Each thread's newest message that nobody blocked wrote, newest thread first, without the DMs of blocked people
    /// (`ConversationTitles.kt:118-131`).
    public let heads: [MessageRecord]
    /// The groups we are in, never one we left, by the bytes of their ids.
    public let groups: [GroupRecord]
    /// The groups we are in whose thread holds a row of any kind, status lines included: the ones the lists show. Every
    /// group has its "created" line from the start, so only one whose chat was deleted is missing, and its next row
    /// brings it back (ADR 2026-10.u7cq).
    public let listedGroups: [GroupRecord]
    private let me: NodeId
    private let accepted: Set<String>
    private let authored: Set<String>
    private let verified: Set<NodeId>
    private let senders: [ExactKey: Set<NodeId>]
    private let unread: [ExactKey: Int]
    /// When each sender whose request to be added back still stands first asked, blocked people left out
    /// (``KnitStore/ContactRequestStore``). An accepted sender's request is cleared by the engine; one left over reads as
    /// nothing here.
    private let addedUs: [NodeId: Int64]

    /// The table over what `stores` hold, from `me`'s side, without what `blocked` people wrote.
    public init(stores: MeshStores, me: NodeId, verified: Set<NodeId>, blocked: Set<NodeId>) {
        heads = stores.messages.threadHeads(excludingSenders: blocked).filter { head in
            NodeId(head.conversationId).map { !blocked.contains($0) } ?? true
        }
        groups = stores.groups.groups().filter { !$0.hasLeft }
        let threads = Set(stores.messages.conversationIds().map(ExactKey.init))
        listedGroups = groups.filter { threads.contains(ExactKey($0.id)) }
        self.me = me
        accepted = stores.conversations.acceptedConversations()
        authored = stores.messages.conversations(authoredBy: me)
        self.verified = verified
        unread = stores.messages.unreadCounts(excludingSenders: blocked)
        // A blocked member's messages never make a group known (`MessageDao.observeGroupSenders`).
        senders = Dictionary(groups.map { (ExactKey($0.id), stores.messages.senders(in: $0.id).subtracting(blocked)) }) { first, _ in
            first
        }
        var standing: [NodeId: Int64] = [:]
        for request in stores.contactRequests.requests() where request.peer != me && !blocked.contains(request.peer) {
            standing[request.peer] = request.firstSeenAt
        }
        addedUs = standing
    }

    /// The group `id`, if we are in it.
    public func group(_ id: String) -> GroupRecord? {
        let key = ExactKey(id)
        return groups.first { ExactKey($0.id) == key }
    }

    /// Whether `conversationId` is a stranger's message request: the same predicate that keeps a request from
    /// notifying (``Conversations/isAccepted(_:accepted:verified:authored:groupSenders:)``). The room never is.
    public func isRequest(_ conversationId: String) -> Bool {
        let groupSenders = senders[ExactKey(conversationId)] ?? []
        return !Conversations.isAccepted(
            conversationId, accepted: accepted, verified: verified, authored: authored, groupSenders: groupSenders)
    }

    /// When `peer` added us, by link or by scan, if their request to be added back still stands and their DM is not
    /// accepted: what turns their thread, or their empty DM, into a request that says so.
    public func addedUsAt(_ peer: NodeId) -> Int64? {
        guard let at = addedUs[peer], isRequest(peer.string) else {
            return nil
        }
        return at
    }

    /// Whether `sender` is someone the user knows, as the engine reads it for the bound on strangers' room photos
    /// (Android's `knownSenders`): us, a peer whose DM thread is accepted or written in, or a verified peer.
    public func knows(_ sender: NodeId) -> Bool {
        sender == me || accepted.contains(sender.string) || verified.contains(sender) || authored.contains(sender.string)
    }

    /// How many of `conversationId`'s messages nobody has read, never counting what blocked people wrote (ADR
    /// 2026-10.frmj).
    public func unreadCount(_ conversationId: String) -> Int {
        unread[ExactKey(conversationId)] ?? 0
    }

    /// The requests, newest first: a stranger's DMs, the people who added us with no DM yet, one row each, and every
    /// listed group that waits, even one of nothing but status lines, as Android lists it (`ConversationTable.kt:23`). A
    /// stranger's DM row says they added us when their request stands too, so a sender is never listed twice.
    public var requests: [Request] {
        let directs = heads.compactMap { head -> Request? in
            guard let peer = NodeId(head.conversationId), isRequest(head.conversationId) else {
                return nil
            }
            return Request(id: head.conversationId, head: head, group: nil, addedUsAt: addedUsAt(peer))
        }
        let listed = Set(directs.map { ExactKey($0.id) })
        let added = addedUs.keys.compactMap { peer -> Request? in
            guard !listed.contains(ExactKey(peer.string)), let at = addedUsAt(peer) else {
                return nil
            }
            return Request(id: peer.string, head: nil, group: nil, addedUsAt: at)
        }
        // By node id, so a tie in time keeps one order however the store answered.
        .sorted { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }
        let waiting = listedGroups.filter { isRequest($0.id) }.map { group in
            Request(id: group.id, head: heads.first { ExactKey($0.conversationId) == ExactKey(group.id) }, group: group)
        }
        // Newest first, a tie keeping the order the table read them in.
        return (directs + added + waiting).enumerated()
            .sorted { ($1.element.lastActivity, $0.offset) < ($0.element.lastActivity, $1.offset) }
            .map(\.element)
    }
}
