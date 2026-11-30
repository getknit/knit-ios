import KnitWire
import Testing

/// The body a message carrying a location sends (`ChatViewModel.bodyWithLocation`, ADR 2026-11.6rgb, P3): the words, then
/// the token on a line of its own, the words cut so the token always fits under the limit.
@Suite struct GeoUriBodyTests {
    private let point = GeoPoint(latitude: 37.421998, longitude: -122.084, accuracyMetres: 12)
    private static let token = "geo:37.421998,-122.084000;u=12"

    @Test func theWordsGoFirstAndTheTokenOnItsOwnLine() {
        #expect(GeoUri.body("See you at the gate", with: point) == "See you at the gate\n" + Self.token)
        #expect(GeoUri.find(GeoUri.body("See you", with: point) ?? "") == point)
    }

    @Test func noWordsSendTheTokenAlone() {
        #expect(GeoUri.body("", with: point) == Self.token)
    }

    /// The words are cut first, never the token, and a cut never splits a surrogate pair.
    @Test func theWordsAreCutSoTheTokenFits() throws {
        let room = TextLimits.message - Self.token.utf16.count - 1
        let long = try #require(GeoUri.body(String(repeating: "a", count: TextLimits.message), with: point))
        #expect(long.utf16.count == TextLimits.message)
        #expect(long == String(repeating: "a", count: room) + "\n" + Self.token)
        let emoji = try #require(GeoUri.body(String(repeating: "a", count: room - 1) + "😀", with: point))
        #expect(emoji == String(repeating: "a", count: room - 1) + "\n" + Self.token, "half an emoji is dropped whole")
    }

    @Test func aPointTheTokenCannotWriteSendsNothing() {
        #expect(GeoUri.body("hi", with: GeoPoint(latitude: .nan, longitude: 0)) == nil)
    }
}
