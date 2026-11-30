import KnitWire

// A location shared in a message's words (ADR 2026-11.6rgb): the bubble draws a card for it, and its words without the
// token, which every offset a bubble uses is measured on.
extension ChatMessage {
    /// The words the bubble shows: ``body`` without the location's token when it carries one, which the card draws in its
    /// place (`shownBody`, `ChatScreen.kt:2879`). Its links, mentions and the link card's match are all measured on these
    /// words, so none lands on text the reader does not see. Copy takes ``body`` whole, since a pasted `geo:` line is the
    /// one form every maps app reads.
    public var shownBody: String {
        Self.shown(body, position: position)
    }

    /// `body` as a bubble shows it, `position` being the location it carries, or `nil`. A body without a location stays as
    /// it is, so words that only mention `geo:` keep their spaces.
    static func shown(_ body: String, position: GeoPoint?) -> String {
        position == nil ? body : GeoUri.strip(body)
    }
}
