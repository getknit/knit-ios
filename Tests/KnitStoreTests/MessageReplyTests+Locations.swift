import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// A quote of a message that shared a location (ADR 2026-11.6rgb, `quoteSnippet` in knit-next's `QuoteCheck.kt`): the
/// position reads as its label before the cut, so a quote never carries coordinates, a token's query or half a token.
extension MessageReplyTests {
    private static let ann = fixtureNodeId(3)
    private static let bob = fixtureNodeId(2)

    private static func message(_ body: String, id: String = "orig", from sender: NodeId = ann) -> MessageRecord {
        MessageRecord(id: id, senderId: sender, recipientId: nil, conversationId: Conversations.nearby, body: body, sentAt: 1, arrivedAt: 1)
    }

    /// A location alone reads as the label; beside words, in their place; with no label given, as Android's English one.
    @Test(arguments: [
        ("geo:37.421998,-122.084000;u=12", "📍 Ort", "📍 Ort"),
        ("on my way\ngeo:37.421998,-122.084000;u=12", "📍 Ort", "on my way 📍 Ort"),
        ("(geo:1,2?q=other+words) is where", "📍 Ort", "(📍 Ort) is where"),
        ("geo:north is no location", "📍 Ort", "geo:north is no location"),
    ])
    func aQuotedLocationReadsAsItsLabel(body: String, label: String, snippet: String) {
        let quote = MessageReply.quoting(
            Self.message(body), authorName: "Ann", hidesWords: false, attachmentLabel: nil, positionLabel: label)
        #expect(quote.snippet == snippet)
        let english = MessageReply.quoting(Self.message(body), authorName: "Ann", hidesWords: false, attachmentLabel: nil)
        #expect(english.snippet == snippet.replacing(label, with: GeoUri.label))
    }

    /// The label stands in before the cut at ``MessageReply/snippetLimit``: a token at the end of long words never leaves
    /// its coordinates in the quote.
    @Test func theCutNeverLeavesHalfAToken() {
        let words = String(repeating: "a", count: MessageReply.snippetLimit - 4)
        let quote = MessageReply.quoting(
            Self.message(words + " geo:37.421998,-122.084000;u=12"), authorName: "Ann", hidesWords: false, attachmentLabel: nil)
        #expect(quote.snippet.utf16.count <= MessageReply.snippetLimit)
        #expect(!quote.snippet.contains("geo:") && !quote.snippet.contains("37"))
    }

    /// Words the replier could not see stay out, a location with them; and a location is words, so no attachment label
    /// stands in for it.
    @Test func aHiddenLocationIsLeftOutAndALocationIsWords() {
        let hidden = MessageReply.quoting(Self.message("geo:1,2"), authorName: "Ann", hidesWords: true, attachmentLabel: nil)
        #expect(hidden.snippet.isEmpty)
        let labelled = MessageReply.quoting(
            Self.message("geo:1,2"), authorName: "Ann", hidesWords: false, attachmentLabel: "🎤 Voice message")
        #expect(labelled.snippet == GeoUri.label)
    }

    /// A verified quote is rebuilt with the reader's label, whatever words the replier claimed.
    @Test func aSettlementNamesTheLocationByTheReadersLabel() {
        let original = Self.message("see you\ngeo:1,2;u=5?q=elsewhere")
        let claimed = MessageReply(messageId: original.id, authorId: Self.ann.string, author: "Ann", snippet: "geo:3,4")
        var reply = Self.message("ok", id: "reply", from: Self.bob)
        reply.replyTo = claimed
        let settlement = MessageReply.settlement(of: reply, against: original, positionLabel: "📍 Ort") { _ in nil }
        #expect(settlement.check == .verified && settlement.snippet == "see you 📍 Ort")
    }
}
