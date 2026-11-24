public import KnitMesh
public import KnitWire

/// A control command about groups (ADR 2026-09.n393).
public enum GroupCommand: Equatable, Sendable {
    /// `{"cmd":"group-create","members":["<node id>",…]}`: a group of those people and us, or the one they already
    /// share. Nothing is sent until its first message.
    case create([NodeId])
    // swiftlint:disable enum_case_associated_values_count - each value is one key of the command line, as `room`'s are
    /// `{"cmd":"group-send","conv":"<group id>","text":"…"}`: a message to a group.
    case send(String, text: String, photo: OutgoingPhoto?, replyTo: String?, mentions: [NodeId] = [])
    // swiftlint:enable enum_case_associated_values_count
    /// `{"cmd":"group-rename","conv":"<group id>","name":"…"}`: rename a group, and tell its members.
    case rename(String, name: String)
    /// `{"cmd":"group-photo","conv":"<group id>","jpeg":"<base64>"}` or `{…,"path":"<file>"}`: set a group's photo, a
    /// JPEG, and tell its members (ADR 2026-11.ra3t). A group's photo can be replaced but never cleared, as on Android.
    case photo(String, source: AvatarSource)
    /// `{"cmd":"group-leave","conv":"<group id>"}`: leave a group, and tell its members.
    case leave(String)
    /// `{"cmd":"groups"}`: every group held, left ones included.
    case list

    /// The name a reply carries back.
    public var name: String {
        switch self {
        case .create:
            "group-create"
        case .send:
            "group-send"
        case .rename:
            "group-rename"
        case .photo:
            "group-photo"
        case .leave:
            "group-leave"
        case .list:
            "groups"
        }
    }
}
