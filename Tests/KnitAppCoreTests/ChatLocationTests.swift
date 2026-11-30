import KnitMesh
import KnitStore
import KnitWire
import Testing

@testable import KnitAppCore

/// A location shared in a message's words (ADR 2026-11.6rgb): the thread draws a card in its token's place and measures
/// every offset on the words it shows, and every line that names the message names the location rather than print it.
@MainActor
@Suite struct ChatLocationTests {
    private let sam = AppRig.sam
    private let priya = AppRig.priya
    private static let token = "geo:37.421998,-122.084000;u=12"

    /// The room's last message once Sam posts `body`, with the filter off.
    private func posted(_ body: String, mentions: [MessageMention] = [], in rig: AppRig) async throws -> ChatMessage {
        rig.session.filtersContent = false
        await rig.receive(body, from: sam.nodeId, mentions: mentions)
        return try #require(ChatModel(conversationId: Conversations.nearby, session: rig.session).state.messages.last)
    }

    /// The words `span` covers in `text`, counted in UTF-16 units.
    private func words(_ span: Range<Int>, in text: String) -> String {
        String(decoding: Array(text.utf16)[span], as: UTF16.self)
    }

    // MARK: The thread

    /// The location draws as a card in the token's place; the bubble shows the rest, and Copy takes the body whole.
    @Test func aLocationDrawsInItsTokensPlace() async throws {
        let message = try await posted("meet here\n" + Self.token, in: AppRig())
        #expect(message.position == GeoPoint(latitude: 37.421998, longitude: -122.084, accuracyMetres: 12))
        #expect(message.shownBody == "meet here")
        #expect(message.body == "meet here\n" + Self.token)
    }

    /// A location alone shows no words, and words that only mention `geo:` stay as written, spaces and all.
    @Test func aLocationAloneShowsNoWordsAndNoLocationChangesNone() async throws {
        let rig = AppRig()
        let alone = try await posted(Self.token, in: rig)
        #expect(alone.position != nil && alone.shownBody.isEmpty)
        let mentioned = try await posted("  geo:north  is a word ", in: rig)
        #expect(mentioned.position == nil && mentioned.shownBody == "  geo:north  is a word ")
    }

    /// A web address inside the token's query is no link, and a card for it is not drawn: the reader never sees it.
    @Test func aLinkInsideTheQueryIsNoLink() async throws {
        let rig = AppRig()
        let hidden = try await posted("geo:1,2?q=https://evil.example/x", in: rig)
        #expect(hidden.links.isEmpty)
        let beside = try await posted("see https://a.example geo:1,2?q=https://b.example/x", in: rig)
        #expect(beside.links.map(\.url) == ["https://a.example"])
        let link = try #require(beside.links.first)
        #expect(words(link.range, in: beside.shownBody) == "https://a.example")
    }

    /// A mention is lit where the bubble shows it: before the token, after it, and after a token the line starts with.
    @Test(arguments: [
        "@Priya geo:1,2;u=5 you there?",
        "here geo:1,2 @Priya",
        "geo:1,2\n@Priya look",
        "@Priya\ngeo:1,2;u=5",
    ])
    func aMentionIsLitWhereTheBubbleShowsIt(body: String) async throws {
        let rig = AppRig()
        await rig.pin(sam, name: "Sam")
        await rig.pin(priya, name: "Priya")
        let message = try await posted(body, mentions: [MessageMention(nodeId: priya.nodeId.string, name: "Priya")], in: rig)
        #expect(message.position != nil)
        #expect(!message.mentionSpans.isEmpty)
        #expect(message.mentionSpans.allSatisfy { words($0, in: message.shownBody) == "@Priya" })
    }

    /// Words the filter has yet to read hide, and the location with them: the row carries none until the filter has read
    /// them. A flagged message keeps its location behind the words' tap.
    @Test func aLocationWaitsForTheFilterWithTheWords() throws {
        let rig = AppRig()
        let waiting = MessageRecord(
            id: "unread",
            senderId: sam.nodeId,
            recipientId: nil,
            conversationId: Conversations.nearby,
            body: Self.token,
            sentAt: 1,
            arrivedAt: 1,
            moderation: .waiting
        )
        rig.stores.messages.save(waiting)
        let message = try #require(ChatModel(conversationId: Conversations.nearby, session: rig.session).state.messages.last)
        #expect(message.hiddenWords == .unscreened && message.position == nil)
        var flagged = waiting
        flagged.moderation = .flagged
        rig.stores.messages.save(flagged)
        let hidden = try #require(ChatModel(conversationId: Conversations.nearby, session: rig.session).state.messages.last)
        #expect(hidden.hiddenWords == .flagged && hidden.position != nil)
    }

    // MARK: The lines

    /// The chat list and a notification name the location, beside the words or alone.
    @Test func theListAndANotificationNameTheLocation() async throws {
        let rig = AppRig()
        await rig.pin(sam, name: "Sam")
        rig.stores.conversations.accept(sam.nodeId.string)
        await rig.receive("on my way\n" + Self.token, from: sam.nodeId, to: rig.me, sentAt: 1)
        #expect(ChatListModel(session: rig.session).state.rows.first { $0.title == "Sam" }?.preview == "on my way 📍 Location")
        #expect(try #require(rig.notifier.posted.last).body == "on my way 📍 Location")
        await rig.receive(Self.token, from: sam.nodeId, to: rig.me, sentAt: 2)
        #expect(ChatListModel(session: rig.session).state.rows.first { $0.title == "Sam" }?.preview == "📍 Location")
    }

    /// A quote whose snippet carries a token shows the label in its place.
    @Test func aQuotedTokenIsNamed() async throws {
        let rig = AppRig()
        rig.session.filtersContent = false
        let claimed = MessageReply(messageId: "unheld", authorId: priya.nodeId.string, author: "Priya", snippet: "at\n" + Self.token)
        await rig.receive("coming", from: sam.nodeId, replyTo: claimed)
        let message = try #require(ChatModel(conversationId: Conversations.nearby, session: rig.session).state.messages.last)
        #expect(message.quote?.line == "at 📍 Location")
    }

    /// Words in a token's query show on no surface, in a DM or the room: the bubble, its links, the list, a notification,
    /// a quote of it, or a quote a stranger claims. Each body is a shape a modified client can send: a radius past
    /// Kotlin's `Int`, a combining mark after `?`, a token after U+001C, a link in the query, a token mid-line, and two
    /// tokens.
    @Test(
        arguments: [
            "hello geo:1,2?q=unread+words",
            "geo:1,2;u=\(String(repeating: "9", count: 70))?q=unread",
            "geo:1,2?\u{301}unread",
            "hello\u{1C}geo:1,2?q=unread",
            "see https://a.example geo:1,2?q=https://unread.example/x",
            "before geo:1,2?q=unread after",
            "geo:1,2?q=unread and geo:3,4;u=5?q=unread",
        ], [false, true])
    func wordsInATokensQueryShowNowhere(body: String, inRoom: Bool) async throws {
        let rig = AppRig()
        await rig.pin(sam, name: "Sam")
        rig.stores.conversations.accept(sam.nodeId.string)
        rig.session.filtersContent = false
        let recipient = inRoom ? nil : rig.me
        await rig.receive(body, from: sam.nodeId, to: recipient, id: "with-query", sentAt: 1)
        let claimed = MessageReply(messageId: "unheld", authorId: sam.nodeId.string, author: "Sam", snippet: body)
        await rig.receive("again", from: sam.nodeId, to: recipient, sentAt: 2, replyTo: claimed)
        let conversation = inRoom ? Conversations.nearby : sam.nodeId.string
        let thread = ChatModel(conversationId: conversation, session: rig.session).state.messages
        #expect(thread.first?.position != nil, "the token parses")
        let lines =
            thread.map(\.shownBody) + thread.flatMap { $0.links.map(\.url) } + thread.compactMap { $0.quote?.line }
            + ChatListModel(session: rig.session).state.rows.compactMap(\.preview) + rig.notifier.posted.map(\.body)
            + [try #require(rig.session.quote(of: "with-query")).snippet]
        #expect(!lines.isEmpty && lines.allSatisfy { !$0.contains("unread") })
    }

    // MARK: The card

    /// The card prints the coordinates and how accurate they are, in metres under a kilometre and kilometres from one,
    /// and VoiceOver reads both; a token with no radius has no accuracy line.
    @Test func theCardSaysHowAccurateTheLocationIs() {
        let near = GeoPoint(latitude: 37.421998, longitude: -122.084, accuracyMetres: 12)
        #expect(LocationLines.coordinates(near) == "37.421998, -122.084000")
        #expect(LocationLines.accuracy(near) == "Accurate to 12 m")
        #expect(LocationLines.description(near) == "Location: 37.421998, -122.084000, Accurate to 12 m")
        #expect(LocationLines.accuracy(GeoPoint(latitude: 0, longitude: 0, accuracyMetres: 999)) == "Accurate to 999 m")
        #expect(LocationLines.accuracy(GeoPoint(latitude: 0, longitude: 0, accuracyMetres: 1000)) == "Accurate to 1.0 km")
        #expect(LocationLines.accuracy(GeoPoint(latitude: 0, longitude: 0, accuracyMetres: 1260)) == "Accurate to 1.3 km")
        let unsure = GeoPoint(latitude: 1, longitude: 2)
        #expect(LocationLines.accuracy(unsure) == nil)
        #expect(LocationLines.description(unsure) == "Location: 1.000000, 2.000000")
    }
}
