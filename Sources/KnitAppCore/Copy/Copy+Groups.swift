import Foundation

extension Copy {
    /// Groups: their names, their status lines and group info (ADR 2026-09.n393). Android's `strings.xml` is the
    /// starting point (`group_*`, `chat_group_*` and `chat_notice_*`).
    public enum Groups {
        /// The title of a group with no name and nobody else in it.
        public static var unnamed: String {
            NSLocalizedString(
                "groups.unnamed", bundle: .main, value: "Group", comment: "The title of a group with no name and no other members")
        }

        /// An unnamed group's title from its members' names: "Sam", "Sam & Priya", "Dani, Sam & Priya". `nil` for nobody.
        public static func names(_ names: [String]) -> String? {
            guard let last = names.last else {
                return nil
            }
            let leading = names.dropLast()
            guard let first = leading.first else {
                return last
            }
            let list = leading.dropFirst().reduce(first) { joined, name in
                format(
                    NSLocalizedString(
                        "groups.names.list",
                        bundle: .main,
                        value: "%1$@, %2$@",
                        comment: "Joins names in an unnamed group's title; %1$@ is the names so far, %2$@ the next"
                    ),
                    joined,
                    name
                )
            }
            return format(
                NSLocalizedString(
                    "groups.names.last",
                    bundle: .main,
                    value: "%1$@ & %2$@",
                    comment: "Joins the last name in an unnamed group's title; %1$@ is the names before it, %2$@ the last"
                ),
                list,
                last
            )
        }

        /// How many people are in a group, us included.
        public static func memberCount(_ count: Int) -> String {
            Copy.count(
                count,
                key: "groups.members",
                one: NSLocalizedString("groups.members.one", bundle: .main, value: "%lld member", comment: "A group's size: one member"),
                other: NSLocalizedString(
                    "groups.members.other",
                    bundle: .main,
                    value: "%lld members",
                    comment: "A group's size; %lld is how many people are in it, the user included"
                )
            )
        }

        /// Group info's title, and the thread's button that opens it.
        public static var info: String {
            NSLocalizedString(
                "groups.info", bundle: .main, value: "Group info", comment: "Screen title and button: a group's members and settings")
        }

        /// Group info's member list heading.
        public static var members: String {
            NSLocalizedString("groups.info.members", bundle: .main, value: "Members", comment: "Group info: the member list's heading")
        }

        /// The action that renames a group.
        public static var rename: String {
            NSLocalizedString(
                "groups.rename", bundle: .main, value: "Rename group", comment: "Group info: the action that renames the group")
        }

        /// The rename field's label.
        public static var nameLabel: String {
            NSLocalizedString("groups.rename.label", bundle: .main, value: "Group name", comment: "Group info: the rename field's label")
        }

        /// The rename sheet's confirming button.
        public static var renameAction: String {
            NSLocalizedString(
                "groups.rename.action", bundle: .main, value: "Rename", comment: "Group info: the button that saves a new name")
        }

        /// The action that leaves a group.
        public static var leave: String {
            NSLocalizedString("groups.leave", bundle: .main, value: "Leave group", comment: "Group info: the action that leaves the group")
        }

        /// The leave confirmation's title.
        public static var leaveTitle: String {
            NSLocalizedString(
                "groups.leave.title", bundle: .main, value: "Leave group?", comment: "Group info: the leave confirmation's title")
        }

        /// What leaving does.
        public static var leaveBody: String {
            NSLocalizedString(
                "groups.leave.body",
                bundle: .main,
                value: """
                    You'll stop getting its messages, and Knit will remove the chat from this iPhone. The other members will see that \
                    you left.
                    """,
                comment: "Group info: what leaving the group does"
            )
        }

        /// The leave confirmation's button.
        public static var leaveAction: String {
            NSLocalizedString("groups.leave.action", bundle: .main, value: "Leave", comment: "Group info: the button that confirms leaving")
        }

        // A group's encryption sheet: whom it covers, what travels unencrypted (the name, the members and, since ADR 2026-11.ra3t,
        // the group's own photo; ADR 2026-10.ehe6),
        // and forward secrecy, which a group with an older phone in it lacks (ADR 2026-10.5sk9). ``Chat/encryptionSealed``
        // and ``Chat/encryptionReactions`` sit between.

        /// Whom a group's encryption covers.
        public static var encryptionWho: String {
            NSLocalizedString(
                "groups.encryption.who",
                bundle: .main,
                value: "Only the group's members can read its messages or see the photos sent in it.",
                comment: "Encryption sheet: who can read a group"
            )
        }

        /// What a group shows the phones that carry it.
        public static var encryptionRoster: String {
            NSLocalizedString(
                "groups.encryption.roster",
                bundle: .main,
                value: "The group's name, photo and member list travel unencrypted, so phones that carry its messages can see them.",
                comment: "Encryption sheet: a group's name, photo and members are not encrypted"
            )
        }

        /// A group's forward secrecy, and the older phones that keep a group from it.
        public static var encryptionSecrecy: String {
            NSLocalizedString(
                "groups.encryption.secrecy",
                bundle: .main,
                value: """
                    Knit keeps replacing the group's keys and deletes the old ones. That's forward secrecy: anyone who later \
                    gets a member's keys can't open what they recorded before those keys were replaced. The group goes \
                    without it while any member's phone runs an older version of Knit.
                    """,
                comment: "Encryption sheet: groups have forward secrecy, except while a member's phone runs an older version"
            )
        }

        /// The composer's place once everyone else has left.
        public static var nobodyLeft: String {
            NSLocalizedString(
                "groups.nobody-left",
                bundle: .main,
                value: "Everyone else has left this group.",
                comment: "Chat: shown instead of the composer once nobody else is in the group"
            )
        }

        /// A group message waiting for a member's key.
        public static var waitingForKeys: String {
            NSLocalizedString(
                "groups.waiting-for-keys",
                bundle: .main,
                value: "Waiting for a member's key. It sends as soon as one arrives.",
                comment: "A group message's status: no member's encryption key has arrived yet"
            )
        }

        /// A stranger's group: who started it.
        public static func requestTitle(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "groups.request.title",
                    bundle: .main,
                    value: "%@ added you to this group",
                    comment: "Chat: a group request; %@ is who started the group"
                ),
                name
            )
        }

        /// What accepting a group request does.
        public static var requestBody: String {
            NSLocalizedString(
                "groups.request.body",
                bundle: .main,
                value: "Accept to move this group to your chats and get notified when its members write.",
                comment: "Chat: what accepting a group request does"
            )
        }

        // MARK: Status lines

        /// "Sam created this group".
        public static func created(by name: String) -> String {
            format(
                NSLocalizedString(
                    "groups.notice.created",
                    bundle: .main,
                    value: "%@ created this group",
                    comment: "A group thread's status line; %@ is who created the group"
                ),
                name
            )
        }

        /// The user created the group.
        public static var createdByYou: String {
            NSLocalizedString(
                "groups.notice.created-you",
                bundle: .main,
                value: "You created this group",
                comment: "A group thread's status line: the user created the group"
            )
        }

        /// "Sam left the group".
        public static func left(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "groups.notice.left",
                    bundle: .main,
                    value: "%@ left the group",
                    comment: "A group thread's status line; %@ is who left"
                ),
                name
            )
        }

        /// "Sam rejoined the group".
        public static func rejoined(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "groups.notice.rejoined",
                    bundle: .main,
                    value: "%@ rejoined the group",
                    comment: "A group thread's status line; %@ is who came back"
                ),
                name
            )
        }

        /// "Sam renamed the group to Hikers".
        public static func renamed(by name: String, to groupName: String) -> String {
            format(
                NSLocalizedString(
                    "groups.notice.renamed",
                    bundle: .main,
                    value: "%1$@ renamed the group to %2$@",
                    comment: "A group thread's status line; %1$@ is who renamed it, %2$@ the new name"
                ),
                name,
                groupName
            )
        }

        /// "Sam changed the group photo" (`chat_notice_group_photo`, ADR 2026-11.ra3t).
        public static func photoChanged(by name: String) -> String {
            format(
                NSLocalizedString(
                    "groups.notice.photo",
                    bundle: .main,
                    value: "%@ changed the group photo",
                    comment: "A group thread's status line; %@ is the member the change is credited to"
                ),
                name
            )
        }

        /// The button that picks a photo for a group that shows none (`chat_group_set_photo`).
        public static var setPhoto: String {
            NSLocalizedString(
                "groups.photo.set", bundle: .main, value: "Set group photo", comment: "Group info: picks a photo for the group")
        }

        /// The button that picks another photo for a group that shows one.
        public static var changePhoto: String {
            NSLocalizedString(
                "groups.photo.change",
                bundle: .main,
                value: "Change group photo",
                comment: "Group info: picks a new photo for the group in place of the one it shows"
            )
        }

        /// The cropper's button, which sets the photo for every member at once (unlike the profile's Choose).
        public static var cropSet: String {
            NSLocalizedString(
                "groups.photo.crop-set",
                bundle: .main,
                value: "Set photo",
                comment: "Photo cropper, for a group: sets the photo as placed and sends it to the group's members"
            )
        }

        /// Why Group info refused an explicit photo, under the group's face.
        public static var photoRefused: String {
            NSLocalizedString(
                "groups.photo.refused",
                bundle: .main,
                value: "Everyone in this group sees its photo, so Knit won't use a photo like this one.",
                comment: "Group info: an explicit-looking group photo is refused"
            )
        }
    }
}
