import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Shared locations through the engine (ADR 2026-11.6rgb): `geo:` tokens a modified peer can craft, in the room, a DM and
/// a group, and in a reply's quote. The engine keeps the words as they were sent, and stays up, and a quote it rebuilds
/// names the location and holds none of the token. What each screen shows of them is `ChatLocationTests`'.
@Suite struct MeshEngineLocationTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let start = EngineFixture.start
    private static let label = "📍 Ort"

    /// A radius past Kotlin's `Int`, a combining mark after `?`, a token after U+001C, a link in the query, a token
    /// mid-line, and two tokens: each with words in its query.
    static let bodies = [
        "geo:1,2;u=\(String(repeating: "9", count: 70))?q=unread",
        "geo:1,2?\u{301}unread",
        "hello\u{1C}geo:1,2?q=unread",
        "see https://a.example geo:1,2?q=https://unread.example/x",
        "before geo:1,2?q=unread after",
        "geo:1,2?q=unread and geo:3,4;u=5?q=unread",
    ]

    private func fixture() throws -> EngineFixture {
        let fixture = EngineFixture(alice, configuration: MeshConfiguration(positionLabel: Self.label))
        fixture.link(bob, carol)
        try fixture.pin(bob)
        try fixture.pin(carol)
        fixture.transport.clear()
        _ = fixture.engine.drainEvents()
        return fixture
    }

    private func stored(_ label: String, in fixture: EngineFixture) throws -> MessageRecord {
        try #require(fixture.stores.messages.message(frameIdOf(label)))
    }

    /// The room, a DM and a group each keep a crafted token's words byte for byte, and each still reads as a location.
    @Test(arguments: bodies)
    func aCraftedTokenIsKeptAsSentInEveryThread(body: String) throws {
        let fixture = try fixture()
        fixture.deliver(try bob.roomPost(body, id: frameIdOf("room"), sentAt: start), from: bob)
        fixture.deliver(try bob.directMessage(body, to: alice, id: frameIdOf("dm"), sentAt: start + 1), from: bob)
        let info = roster([bob, carol, alice], createdBy: bob)
        fixture.deliver(try bob.groupMessage(body, in: info, to: [alice, carol], id: frameIdOf("group"), sentAt: start + 2), from: bob)
        for thread in ["room", "dm", "group"] {
            let record = try stored(thread, in: fixture)
            #expect(record.body == body, "\(thread)")
            #expect(GeoUri.find(record.body) != nil, "\(thread)")
        }
    }

    /// A reply quoting one of them, whatever its replier claims, is rebuilt from the original under the reader's label:
    /// no query, no coordinates, no half a token.
    @Test(arguments: bodies)
    func aRebuiltQuoteNamesACraftedTokenAndHoldsNoneOfIt(body: String) throws {
        let fixture = try fixture()
        fixture.deliver(try carol.roomPost(body, id: frameIdOf("o1"), sentAt: start), from: carol)
        let ref = ReplyRef(messageId: frameIdOf("o1"), authorId: carol.nodeId.string, author: "Carol", snippet: body)
        fixture.deliver(
            try bob.roomPost("", id: frameIdOf("q1"), sentAt: start + 1, content: ChatContent(body: "yes", replyTo: ref)), from: bob)
        let reply = try stored("q1", in: fixture)
        let snippet = try #require(reply.replyTo?.snippet)
        #expect(reply.replyCheck == .verified)
        #expect(snippet.contains(Self.label))
        #expect(!snippet.contains("unread") && !snippet.contains("geo:"))
    }
}
