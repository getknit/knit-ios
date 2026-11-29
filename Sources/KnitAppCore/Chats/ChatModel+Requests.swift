import KnitStore
import KnitWire

// A thread's request bar, a DM's (ADR 2026-11.a25p) and a group's, apart so `ChatModel` stays under the lint's length.
extension ChatModel {
    /// What a DM's thread shows while its peer is a stranger: whether it waits as a request, what its bar says, and the
    /// face it shows.
    struct DirectRequest {
        /// Whether the thread waits as a request: a stranger who wrote to us, or who added us even before they write.
        let isRequest: Bool
        /// Whether the stranger added us, by link or by scan, and waits to be added back: the bar's button is Add.
        let addedUs: Bool
        /// What the bar says.
        let title: String
        /// What accepting, or adding back, does.
        let body: String
        /// The peer's face: their name's tint alone while they wait as a request, since their photo waits for Accept as on
        /// their request's row; `nil` outside a DM.
        let face: Face?

        /// The request a DM with `peer` is, from the thread table and the directory read for this build.
        init(peer: NodeId?, hasMessages: Bool, isBlocked: Bool, threads: ThreadTable, directory: Directory) {
            let added = !isBlocked && peer.flatMap(threads.addedUsAt) != nil
            let waits = peer.map { !isBlocked && (hasMessages || added) && threads.isRequest($0.string) } ?? false
            let label = peer.map { directory.label(for: $0).text } ?? ""
            addedUs = added
            isRequest = waits
            title = added ? Copy.Chat.addedYouTitle(label) : Copy.Chat.requestTitle(label)
            body = added ? Copy.Chat.addedYouBody : Copy.Chat.requestBody
            face = peer.map { waits ? directory.face(ofStranger: $0.string) : directory.face(for: $0) }
        }
    }
}

extension ChatState {
    /// Makes this the state of `group`, from `me`'s side: its face, title, members and request bar, waiting as a request
    /// when `isRequest` says so.
    mutating func adopt(_ group: GroupRecord, isRequest: Bool, me: NodeId, directory: Directory) {
        face = directory.face(of: group)
        title = GroupNaming.title(of: group, me: me, directory: directory)
        self.isRequest = isRequest
        requestTitle = Copy.Groups.requestTitle(GroupNaming.starter(of: group, me: me, directory: directory))
        requestBody = Copy.Groups.requestBody
        memberCount = group.members.count
        nobodyElse = !group.members.contains { ExactKey($0) != ExactKey(me.string) }
    }
}
