import Foundation

extension Copy {
    /// A thread: the room or a DM.
    public enum Chat {
        /// The room with nothing in it yet.
        public static var roomEmpty: String {
            NSLocalizedString(
                "chat.room.empty",
                bundle: .main,
                value: "No messages yet. Say hello to people nearby.",
                comment: "Chat: the empty room"
            )
        }

        /// The bubble menu's action that copies a message's words.
        public static var copy: String {
            NSLocalizedString(
                "chat.copy", bundle: .main, value: "Copy", comment: "Chat: the bubble menu's action that copies the message's words")
        }

        /// VoiceOver's action that opens a web address in a message, named by the address as the sender wrote it, since a
        /// message can hold several (ADR 2026-11.w5ew).
        public static func openLink(_ address: String) -> String {
            format(
                NSLocalizedString(
                    "chat.link.open",
                    bundle: .main,
                    value: "Open %@",
                    comment: "Chat: VoiceOver action that opens a web address in a message; %@ is the address as written"
                ),
                address
            )
        }

        /// A DM with nothing in it yet.
        public static func directEmpty(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "chat.direct.empty",
                    bundle: .main,
                    value: "Messages and photos between you and %@ are end-to-end encrypted.",
                    comment: "Chat: an empty DM; %@ is the other person's name"
                ),
                name
            )
        }

        /// What the room is, said once at its top.
        public static var roomNotice: String {
            NSLocalizedString(
                "chat.room.notice",
                bundle: .main,
                value: """
                    Posts and photos here are public. Everyone in range can see them, and phones pass them on to newcomers for up to 6 \
                    hours.
                    """,
                comment: "Chat: the room's notice; 6 hours is how long phones carry room posts"
            )
        }

        /// The composer's placeholder.
        public static var composerPlaceholder: String {
            NSLocalizedString("chat.composer.placeholder", bundle: .main, value: "Message", comment: "Chat: the composer's placeholder")
        }

        /// The send button.
        public static var send: String {
            NSLocalizedString("chat.send", bundle: .main, value: "Send", comment: "Chat: the send button")
        }

        /// The send button while a tap on it is still being handled, for VoiceOver: the words are checked, then stored.
        public static var sending: String {
            NSLocalizedString(
                "chat.sending",
                bundle: .main,
                value: "Sending…",
                comment: "Chat: the send button while a message is on its way"
            )
        }

        /// How much room the message has left, shown as it nears the limit.
        public static func remaining(_ count: Int) -> String {
            Copy.count(
                count,
                key: "chat.remaining",
                one: NSLocalizedString(
                    "chat.remaining.one",
                    bundle: .main,
                    value: "%lld character left",
                    comment: "Chat: one character left"
                ),
                other: NSLocalizedString(
                    "chat.remaining.other",
                    bundle: .main,
                    value: "%lld characters left",
                    comment: "Chat: characters left; a count"
                )
            )
        }

        /// The DM header's button that opens the peer's profile.
        public static var profile: String {
            NSLocalizedString(
                "chat.profile",
                bundle: .main,
                value: "Profile",
                comment: "Chat: the header button that opens the other person's profile"
            )
        }

        /// A DM's peer is linked now.
        public static var inRange: String {
            NSLocalizedString(
                "chat.in-range",
                bundle: .main,
                value: "In range",
                comment: "Chat header: the other person's phone is linked now"
            )
        }

        /// A DM's peer is not linked now; messages still travel through other phones.
        public static var outOfRange: String {
            NSLocalizedString(
                "chat.out-of-range",
                bundle: .main,
                value: "Not in range. Messages travel through phones in between.",
                comment: "Chat header: the other person's phone is not linked now"
            )
        }

        /// The round button over a thread scrolled up, which jumps back to its newest message, for a screen reader.
        public static var scrollToNewest: String {
            NSLocalizedString(
                "chat.scroll-to-newest",
                bundle: .main,
                value: "Scroll to newest message",
                comment: "Chat: spoken label of the round button that jumps back to the newest message"
            )
        }

        /// The encryption badge, for a screen reader.
        public static var encrypted: String {
            NSLocalizedString(
                "chat.encrypted",
                bundle: .main,
                value: "End-to-end encrypted",
                comment: "Chat: spoken label of the lock badge"
            )
        }

        // The encryption sheet, a point at a time: whom encryption covers, what the carrying phones can't open, what
        // travels unencrypted (ADR 2026-10.ehe6), and forward secrecy, which older phones' v1 lacks (ADR 2026-10.5sk9). A
        // group's sheet shares the second and third.

        /// Whom a DM's encryption covers.
        public static func encryptionWho(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "chat.encryption.who",
                    bundle: .main,
                    value: "Only you and %@ can read this chat or see its photos.",
                    comment: "Encryption sheet: who can read a DM; %@ is the other person's name"
                ),
                name
            )
        }

        /// What the phones that carry a message can't open, and the one photo they can: a Nearby picture shared here goes
        /// under its public name (ADR 2026-10.f3mv).
        public static var encryptionSealed: String {
            NSLocalizedString(
                "chat.encryption.sealed",
                bundle: .main,
                value: """
                    Messages and photos are sealed before they leave your phone, so the phones that carry them can't open \
                    them. A photo first posted in Nearby stays public, so phones that have it can tell when it's shared \
                    here, though never what's said.
                    """,
                comment: "Encryption sheet: relaying phones cannot open messages or photos; a Nearby photo shared here stays public"
            )
        }

        /// Reactions, sealed except toward older phones, and typing indicators, which travel unencrypted (ADR 2026-10.29z9):
        /// one point, so a group's sheet still fits under the screen's top.
        public static var encryptionReactions: String {
            NSLocalizedString(
                "chat.encryption.reactions",
                bundle: .main,
                value: """
                    Reactions are usually sealed too, but not with phones running an older version of Knit. Typing \
                    indicators travel unencrypted.
                    """,
                comment: "Encryption sheet: reactions are sealed except toward older phones; typing indicators are not encrypted"
            )
        }

        /// A DM's forward secrecy, and the messages that don't have it: to older phones, and to someone added by link or
        /// code before their profile reaches this phone (ADR 2026-10.tpr5).
        public static var encryptionSecrecy: String {
            NSLocalizedString(
                "chat.encryption.secrecy",
                bundle: .main,
                value: """
                    Knit keeps replacing the keys that open this chat and deletes the old ones. That's forward secrecy: \
                    anyone who later gets either phone's keys can't open what they recorded before those keys were \
                    replaced. A phone running an older version of Knit doesn't have it. Neither do messages you send \
                    someone you added by link or code until their profile reaches your phone.
                    """,
                comment: """
                    Encryption sheet: DMs have forward secrecy, except with phones running an older version, and messages \
                    sent to someone added by link or code before their profile arrives
                    """
            )
        }

        /// A stranger's first DM.
        public static func requestTitle(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "chat.request.title",
                    bundle: .main,
                    value: "%@ wants to message you",
                    comment: "Chat: a message request; %@ is a name"
                ),
                name
            )
        }

        /// What accepting a request does.
        public static var requestBody: String {
            NSLocalizedString(
                "chat.request.body",
                bundle: .main,
                value: "Accept to move this chat to your list and get notified when they write.",
                comment: "Chat: what accepting a message request does"
            )
        }

        /// The button that accepts a request.
        public static var accept: String {
            NSLocalizedString("chat.accept", bundle: .main, value: "Accept", comment: "Chat: the button that accepts a message request")
        }

        /// The request of someone who added us, by link or by scanning our code (ADR 2026-11.a25p).
        public static func addedYouTitle(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "chat.added-you.title",
                    bundle: .main,
                    value: "%@ added you",
                    comment: "Chat: someone added the user and waits to be added back; %@ is a name"
                ),
                name
            )
        }

        /// What adding back someone who added us does.
        public static var addedYouBody: String {
            NSLocalizedString(
                "chat.added-you.body",
                bundle: .main,
                value: "Add them back to move this chat to your list and get notified when they write.",
                comment: "Chat: what adding back someone who added the user does"
            )
        }

        /// The button that adds back someone who added us.
        public static var add: String {
            NSLocalizedString("chat.add", bundle: .main, value: "Add", comment: "Chat: adds back someone who added the user")
        }
    }

    /// How far one of our messages got.
    public enum Delivery {
        /// Sent, with no receipt yet.
        public static var sent: String {
            NSLocalizedString("delivery.sent", bundle: .main, value: "Sent", comment: "A message's status: sent, no receipt yet")
        }

        /// A receipt came back.
        public static var delivered: String {
            NSLocalizedString("delivery.delivered", bundle: .main, value: "Delivered", comment: "A message's status: a receipt came back")
        }

        /// A receipt came back over an Internet relay: the receipt's last hop alone (ADR 2026-11.adrq, G4).
        public static var deliveredOverInternet: String {
            NSLocalizedString(
                "delivery.delivered-over-internet",
                bundle: .main,
                value: "Delivered over the Internet",
                comment: "A message's status: its receipt came back over an Internet relay (the last hop only)"
            )
        }

        /// Someone else's message whose copy reached this phone over an Internet relay: the last hop alone.
        public static var arrivedOverInternet: String {
            NSLocalizedString(
                "delivery.arrived-over-internet",
                bundle: .main,
                value: "Arrived over the Internet",
                comment: "A received message's mark: its copy reached this phone over an Internet relay (the last hop only)"
            )
        }

        /// A DM waiting for its recipient's key.
        public static var waitingForKey: String {
            NSLocalizedString(
                "delivery.waiting-for-key",
                bundle: .main,
                value: "Waiting for their key. It sends as soon as the key arrives.",
                comment: "A DM's status: waiting for the recipient's encryption key"
            )
        }
    }

    /// Message requests: DMs from people the user has not chatted with, and groups nobody they know has written in.
    public enum Requests {
        /// The screen's title.
        public static var title: String {
            NSLocalizedString("requests.title", bundle: .main, value: "Message requests", comment: "Requests: the screen's title")
        }

        /// What lands here.
        public static var explanation: String {
            NSLocalizedString(
                "requests.explanation",
                bundle: .main,
                value: """
                    Messages from people you haven't chatted with wait here, along with groups they add you to and people who \
                    added you. Accept or add one to move it to your chats.
                    """,
                comment: "Requests: what the screen holds"
            )
        }

        /// No requests.
        public static var empty: String {
            NSLocalizedString("requests.empty", bundle: .main, value: "No message requests", comment: "Requests: nothing waits")
        }

        /// A row's accept button.
        public static var accept: String {
            NSLocalizedString("requests.accept", bundle: .main, value: "Accept", comment: "Requests: a row's accept button")
        }

        /// The button on the row of someone who added us, which adds them back (ADR 2026-11.a25p).
        public static var add: String {
            NSLocalizedString("requests.add", bundle: .main, value: "Add", comment: "Requests: adds back someone who added the user")
        }

        /// What VoiceOver reads for the Add button on the row of someone who added us; `name` is their label.
        public static func addBack(_ name: String) -> String {
            format(
                NSLocalizedString(
                    "requests.add.label",
                    bundle: .main,
                    value: "Add %@ back",
                    comment: "Requests: VoiceOver's label for the button that adds back someone who added the user; %@ is a name"
                ),
                name
            )
        }

        /// What the row of someone who added us says under their name.
        public static var addedYou: String {
            NSLocalizedString(
                "requests.added-you",
                bundle: .main,
                value: "Added you",
                comment: "Requests: under a name, this person added the user by link or by scanning their code"
            )
        }

        /// Takes away the request of someone who added us and wrote nothing, without blocking them.
        public static var dismiss: String {
            NSLocalizedString(
                "requests.dismiss",
                bundle: .main,
                value: "Dismiss",
                comment: "Requests: removes someone's request to be added back, without blocking them"
            )
        }
    }
}
