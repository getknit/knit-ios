public import Foundation
import KnitMesh
import KnitStore
public import KnitWire
public import Observation

/// One member as group info lists them.
public struct GroupMemberRow: Sendable, Equatable, Identifiable {
    /// The member's node id, as the roster spells it.
    public var id: String
    /// Their label, or "You".
    public var label: String
    /// Whether this is us.
    public var isMe: Bool
    /// The profile a tap opens: `nil` for us, and for an id that is no node id.
    public var peer: NodeId?
    /// Whether they are linked now.
    public var isLinked: Bool
    /// Whether the user verified them.
    public var isVerified: Bool
    /// Their face, ours included.
    public var face: Face
}

/// Group info, as one value.
public struct GroupInfoState: Sendable, Equatable {
    /// The group's title.
    public var title: String
    /// How many people are in it, us included.
    public var memberCount: Int
    /// The members: us first, then those linked now, then the rest by name (`GroupDetailsViewModel.kt:125-131`).
    public var members: [GroupMemberRow]
    /// Whether the group is still ours: `false` once we left it, when its screens close.
    public var exists: Bool
    /// The group's face.
    public var face: Face
    /// Whether Set group photo is offered: the group is ours and accepted, as the engine requires (ADR 2026-11.ra3t).
    public var canSetPhoto: Bool
}

/// Group info's view model: the members, the group's photo, renaming and leaving (`GroupDetailsViewModel` in knit-next).
@preconcurrency
@MainActor
@Observable
public final class GroupInfoModel {
    /// The group's id.
    public let groupId: String
    @ObservationIgnored private let session: AppSession
    @ObservationIgnored private let codec: (any ImageCodec)?
    @ObservationIgnored private let screening: PhotoScreening?
    @ObservationIgnored private var cache = Cached<InfoKey, GroupInfoState>()
    private var name = ""
    /// Whether the cropper is up, over the photo just picked.
    public var isCropping = false
    /// The photo just picked, decoded for the cropper.
    public private(set) var cropSource: (any PreparedImage)?
    /// Whether the last pick could not be read.
    public var photoFailed = false
    /// Whether the last photo was refused because it looks explicit; the screen says so until the next pick.
    public private(set) var photoRefused = false

    private struct InfoKey: Equatable {
        var revision: Int
        var linked: Set<NodeId>
    }

    /// Group `groupId`'s info over `session`, reading and cropping photos through `codec` and checking them with
    /// `screening`.
    public init(groupId: String, session: AppSession, codec: (any ImageCodec)? = nil, screening: PhotoScreening? = nil) {
        self.groupId = groupId
        self.session = session
        self.codec = codec
        self.screening = screening
    }

    /// The group, rebuilt only when something changed.
    public var state: GroupInfoState {
        let linked = Set(session.neighbors.map(\.nodeId))
        return cache.value(for: InfoKey(revision: session.revision, linked: linked)) { build(linked: linked) }
    }

    /// What the rename field holds, cut at the name limit as it is typed.
    public var draftName: String {
        get { name }
        set { name = TextLimits.truncated(newValue, toUTF16: TextLimits.groupName) }
    }

    /// Whether Rename would rename: a name that is blank once normalized is no name.
    public var canRename: Bool {
        TextLimits.outgoingGroupName(name) != nil
    }

    /// Starts a rename from the group's title, as Android's dialog does.
    public func beginRename() {
        draftName = state.title
    }

    /// Renames the group, and tells its members. Answers whether it did.
    @discardableResult
    public func rename() async -> Bool {
        await session.renameGroup(groupId, to: name) != nil
    }

    /// Leaves the group: its members hear of it, and its thread goes.
    public func leave() async {
        await session.leaveGroup(groupId)
    }

    /// Decodes a picked photo for the cropper (`GroupDetailsViewModel.pickGroupPhoto`). One the picker could not hand
    /// over, or the codec cannot read, says so.
    public func choosePhoto(_ data: Data?) async {
        guard let data, let codec, let source = await codec.prepare(data) else {
            photoFailed = true
            return
        }
        photoRefused = false
        cropSource = source
        isCropping = true
    }

    /// Closes the cropper and keeps the photo as it was.
    public func cancelCrop() {
        isCropping = false
    }

    /// Crops the picked photo as `framing` places it and sets it as the group's photo at once, as Android's cropper does
    /// (`GroupDetailsViewModel.confirmGroupPhoto`). Answers whether the group took it.
    ///
    /// Every member sees a group's photo, and so can every phone that carries the group's frames (ADR 2026-11.ra3t), so
    /// the cropped photo is checked whatever the content filter says, and one that looks explicit is refused before
    /// anything is stored or sent (knit-next ADR 2026-10.9rh6). One the model cannot score goes, as on Android. The
    /// codec's JPEG keeps none of the picked photo's metadata (ADR 2026-10.sepc).
    @discardableResult
    public func cropPhoto(_ framing: AvatarFraming) async -> Bool {
        guard isCropping, let source = cropSource else {
            return false
        }
        isCropping = false
        guard let jpeg = await codec?.profilePhoto(from: source, crop: framing.crop) else {
            photoFailed = true
            return false
        }
        if await screening?.isExplicit(outgoing: jpeg) == true {
            photoRefused = true
            return false
        }
        return await session.setGroupPhoto(groupId, jpeg: jpeg) != nil
    }

    private func build(linked: Set<NodeId>) -> GroupInfoState {
        let me = session.identity.nodeId
        let directory = session.directory
        guard let group = session.threads().group(groupId) else {
            return GroupInfoState(
                title: Copy.Groups.unnamed,
                memberCount: 0,
                members: [],
                exists: false,
                face: .group(groupId, photo: nil, members: []),
                canSetPhoto: false
            )
        }
        let rows = group.members.map { id in
            let isMe = ExactKey(id) == ExactKey(me.string)
            let peer = isMe ? nil : NodeId(id)
            return GroupMemberRow(
                id: id,
                label: isMe ? Copy.Common.you : directory.labels.label(for: id).text,
                isMe: isMe,
                peer: peer,
                isLinked: peer.map(linked.contains) ?? false,
                isVerified: peer.map(directory.verified.contains) ?? false,
                face: directory.face(forMember: id)
            )
        }
        let ordered = rows.sorted { first, second in
            if first.isMe != second.isMe {
                return first.isMe
            }
            if first.isLinked != second.isLinked {
                return first.isLinked
            }
            let order = first.label.localizedCaseInsensitiveCompare(second.label)
            return order == .orderedSame ? first.id.utf8.lexicographicallyPrecedes(second.id.utf8) : order == .orderedAscending
        }
        return GroupInfoState(
            title: GroupNaming.title(of: group, me: me, directory: directory),
            memberCount: rows.count,
            members: ordered,
            exists: true,
            face: directory.face(of: group),
            canSetPhoto: !session.threads().isRequest(groupId)
        )
    }
}
