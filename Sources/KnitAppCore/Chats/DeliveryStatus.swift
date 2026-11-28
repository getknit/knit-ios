public import KnitStore

/// How far one of our messages got (`DeliveryStatus.kt` in knit-next): a message we received has none.
public enum DeliveryStatus: Sendable, Equatable {
    /// A DM waiting for its recipient's key: stored, not yet sealed or sent.
    case waitingForKey
    /// A group message waiting for any member's key, the group's form of ``waitingForKey``.
    case waitingForMembersKeys
    /// Sent, with no receipt back yet.
    case sent
    /// A receipt came back: for a DM its recipient has it, for a room post or a group message someone does (✓✓).
    case delivered
    /// A receipt came back, and the first one reached this phone over an Internet relay (`receivedVia` Internet; ADR
    /// 2026-11.adrq, G4). It says the receipt's last hop alone: a ✓✓ without it may still have crossed a relay.
    case deliveredOverInternet

    /// The status a stored message of ours implies. A waiting key outranks the tick, which cannot be set yet.
    public init(_ message: MessageRecord) {
        if message.pendingKey {
            self = Conversations.isGroup(message.conversationId) ? .waitingForMembersKeys : .waitingForKey
        } else if message.delivered {
            // Our own row's plane means nothing until the receipt that flips it writes one.
            self = message.receivedVia == .internet ? .deliveredOverInternet : .delivered
        } else {
            self = .sent
        }
    }

    /// The words for the status, which the tick glyph never carries alone.
    public var label: String {
        switch self {
        case .waitingForKey:
            Copy.Delivery.waitingForKey
        case .waitingForMembersKeys:
            Copy.Groups.waitingForKeys
        case .sent:
            Copy.Delivery.sent
        case .delivered:
            Copy.Delivery.delivered
        case .deliveredOverInternet:
            Copy.Delivery.deliveredOverInternet
        }
    }

    /// Whether a receipt came back, over any plane.
    public var isDelivered: Bool {
        self == .delivered || self == .deliveredOverInternet
    }
}
