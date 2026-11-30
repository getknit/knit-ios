import Foundation
import KnitWire
import Testing

/// A shared location's text form (knit-next `GeoUriTest.kt`, every case ported), and where this port must read a peer's
/// token as ART does rather than as Swift would (ADR 2026-10.7uyt).
@Suite struct GeoUriTests {
    private let point = GeoPoint(latitude: 37.421998, longitude: -122.084, accuracyMetres: 12)

    private func at(_ latitude: Double, _ longitude: Double, _ accuracy: Int? = nil) -> GeoPoint {
        GeoPoint(latitude: latitude, longitude: longitude, accuracyMetres: accuracy)
    }

    // MARK: Writing

    @Test func formatWritesSixDecimalsAndTheAccuracy() {
        #expect(GeoUri.format(point) == "geo:37.421998,-122.084000;u=12")
        #expect(GeoUri.format(at(37.421998, -122.084)) == "geo:37.421998,-122.084000")
        #expect(GeoUri.format(at(37.421998, -122.084, 0)) == "geo:37.421998,-122.084000", "a zero radius is no radius")
        #expect(GeoUri.coordinates(point) == "37.421998, -122.084000")
    }

    @Test func formatClampsIntoRange() {
        #expect(GeoUri.format(at(91, -181)) == "geo:90.000000,-180.000000")
    }

    @Test func formatRefusesWhatIsNoNumber() {
        #expect(GeoUri.format(at(.nan, 0)) == nil, "Android would write NaN")
        #expect(GeoUri.format(at(0, .infinity)) == nil)
        #expect(GeoUri.coordinates(at(.nan, 1)) == "NaN, 1.000000", "what is no number prints as Java prints it")
        #expect(GeoUri.coordinates(at(.infinity, -.infinity)) == "Infinity, -Infinity")
    }

    /// Java's `Formatter` rounds the shortest decimal half-up, where `printf` rounds the binary value: 5e-7 is just
    /// under a half in binary, so `printf` writes 0.000000.
    @Test func formatRoundsAsJavaDoes() {
        #expect(GeoUri.format(at(0.0000005, 0)) == "geo:0.000001,0.000000")
        #expect(GeoUri.format(at(37.4219985, 0)) == "geo:37.421999,0.000000")
        #expect(GeoUri.format(at(-0.0000005, 0.9999995)) == "geo:-0.000001,1.000000", "a carry into the whole number")
        #expect(GeoUri.format(at(-0.0, 0)) == "geo:-0.000000,0.000000", "negative zero keeps its sign, as in Java")
        #expect(GeoUri.format(at(-1e-9, 1e-300)) == "geo:-0.000000,0.000000")
        #expect(GeoUri.format(at(89.9999999, 179.99999949)) == "geo:90.000000,179.999999")
        #expect(GeoUri.format(at(9.9999995, -99.9999996)) == "geo:10.000000,-100.000000", "a carry past every kept digit")
        #expect(GeoUri.format(at(1e-5, 123.456)) == "geo:0.000010,123.456000", "a shortest form written with an exponent")
    }

    @Test func everyTokenFormatWritesIsASCII() throws {
        let longest = try #require(GeoUri.format(at(-90, -180, 9_999_999)))
        let ascii = longest.unicodeScalars.allSatisfy(\.isASCII)
        #expect(ascii)
        #expect(longest.utf16.count <= 40, "Android's LoRa reserve, RESERVE_BYTES")
    }

    // MARK: Reading

    @Test func parseRoundTripsWhatFormatWrote() throws {
        let written = try #require(GeoUri.format(point))
        #expect(GeoUri.parse(written) == point)
        let plain = at(37.421998, -122.084)
        let plainWritten = try #require(GeoUri.format(plain))
        #expect(GeoUri.parse(plainWritten) == plain)
    }

    @Test func parseAcceptsTheGrammarsOptionalParts() {
        #expect(GeoUri.parse("GEO:48.2,16.37") == at(48.2, 16.37))
        #expect(GeoUri.parse("geo:48.2,16.37,183") == at(48.2, 16.37))
        #expect(GeoUri.parse("geo:48.2,16.37;crs=wgs84;u=5") == at(48.2, 16.37, 5))
        #expect(GeoUri.parse("geo:48.2,16.37;u=2.1") == at(48.2, 16.37, 3), "a fractional radius rounds up")
        #expect(GeoUri.parse("geo:48.2,16.37?q=48.2,16.37(Home)&z=17") == at(48.2, 16.37), "Android's query suffix")
        #expect(GeoUri.parse("geo:-33.8688,151.2093") == at(-33.8688, 151.2093))
    }

    @Test(arguments: [
        "", "geo:", "geo:abc", "geo:1", "geo:91,0", "geo:0,181", "geo:-90.1,0", "geo:1,2;u=x", "geo:1,2;foo=bar", "geo:1,2;u=",
        "geo:1,2 ", "geo:1.2.3,4", "geo:1,2,3,4", "https://example.com/geo:1,2", "geo:" + String(repeating: "1", count: 200),
    ])
    func parseRefusesWhatIsNotAPosition(_ text: String) {
        #expect(GeoUri.parse(text) == nil)
    }

    @Test(arguments: [
        "geo:123,0", "geo:1,1234", "geo:1.,2", "geo:1,2.", "geo:1.1234567890123,2", "geo:-,2", "geo:1,2,", "geo:1,2,-",
        "geo:1,2,5.", "geo:1,2;u=5.", "geo:1,2;u=1;crs=wgs84", "geo:1,2;crs=wgs85", "geo:+1,2", "geo:1,2?a b",
    ])
    func parseRefusesTheGrammarsEdges(_ text: String) {
        #expect(GeoUri.parse(text) == nil)
    }

    @Test func parseTakesTheGrammarsEdges() {
        #expect(GeoUri.parse("geo:1.123456789012,2") == at(1.123456789012, 2), "twelve decimals")
        #expect(GeoUri.parse("geo:-0,-0.5,-12.25;CRS=WGS84;U=0?") == at(0, -0.5, 1), "a zero radius reads as one metre")
        #expect(GeoUri.parse("geo:90,-180") == at(90, -180))
    }

    // MARK: ART, not Swift

    /// A radius Kotlin's `Int` cannot hold saturates there (`toInt()`); Swift's `Int(_:)` would trap on a peer's token.
    @Test func aHugeRadiusSaturatesAndNeverTraps() {
        let token = "geo:1,2;u=" + String(repeating: "9", count: 86)
        #expect(token.utf16.count == GeoUri.maxTokenLength)
        #expect(GeoUri.parse(token) == at(1, 2, 2_147_483_647))
        #expect(GeoUri.find("see " + token) == at(1, 2, 2_147_483_647))
    }

    /// ICU's `\d` takes any decimal digit, but only the altitude is never read as a number: in the coordinates and the
    /// radius, Kotlin's `toDoubleOrNull` refuses the digit and the token with it.
    @Test func digitsBeyondASCIIStandOnlyInTheAltitude() {
        #expect(GeoUri.parse("geo:١,2") == nil)
        #expect(GeoUri.parse("geo:1,٢") == nil)
        #expect(GeoUri.parse("geo:1,2;u=٣") == nil)
        #expect(GeoUri.parse("geo:1,2,٣") == at(1, 2))
        #expect(GeoUri.parse("geo:1,2,-٣.٤") == at(1, 2))
        #expect(GeoUri.parse("geo:1,2,𝟑") == at(1, 2), "a digit past the BMP is one code point to ICU")
    }

    /// ICU folds U+017F to `s` under `CASE_INSENSITIVE`. A Pixel trial pins this one (the plan's ART parity trial).
    @Test func theCaseInsensitivePartsFoldAsICUDoes() {
        #expect(GeoUri.parse("geo:1,2;crſ=wgſ84;u=5") == at(1, 2, 5))
        #expect(GeoUri.parse("gEo:1,2;CrS=WgS84;U=5") == at(1, 2, 5))
        #expect(GeoUri.parse("geо:1,2") == nil, "a Cyrillic o is no o")
    }

    /// ICU walks code points; a Swift `Regex` would walk grapheme clusters, and `?` with a combining mark after it would
    /// stop being `\?`.
    @Test func theQueryIsCodePointsUpToJavaRegexWhitespace() {
        #expect(GeoUri.parse("geo:1,2?\u{301}") == at(1, 2))
        #expect(GeoUri.find("x geo:1,2?q\u{301}e z") == at(1, 2))
        #expect(GeoUri.parse("geo:1,2?a\u{85}b") == nil, "U+0085 is regex whitespace, not Kotlin's, so it stays in the token")
        #expect(GeoUri.find("x geo:1,2?a\u{85}b") == nil)
    }

    /// The token cap counts UTF-16 units, as Kotlin's `length` does, not characters.
    @Test func theCapCountsUTF16Units() {
        let fits = "geo:1,2?" + String(repeating: "😀", count: 44)
        let over = "geo:1,2?" + String(repeating: "😀", count: 45)
        #expect(fits.utf16.count == GeoUri.maxTokenLength)
        #expect(GeoUri.parse(fits) == at(1, 2))
        #expect(GeoUri.parse(over) == nil)
        #expect(GeoUri.find("x " + over) == nil)
    }

    /// Tokens split where Kotlin's `isWhitespace` says, which takes U+001C and the no-break space and leaves U+0085.
    @Test func tokensSplitAtKotlinsWhitespace() {
        #expect(GeoUri.find("x\u{1C}geo:1,2") == at(1, 2))
        #expect(GeoUri.find("x\u{A0}geo:1,2") == at(1, 2))
        #expect(GeoUri.find("x\u{3000}geo:1,2") == at(1, 2))
        #expect(GeoUri.find("x\u{85}geo:1,2") == nil)
        #expect(GeoUri.find("x\u{200B}geo:1,2") == nil, "a zero-width space is no whitespace")
    }

    // MARK: In a body

    @Test func findTakesTheFirstTokenThatParsesAndLeavesProsePunctuationOutside() {
        #expect(GeoUri.find("meet at geo:37.421998,-122.084000;u=12.") == point)
        #expect(GeoUri.find("here:\ngeo:37.421998,-122.084000;u=12") == point)
        #expect(GeoUri.find("(geo:1,2) then geo:3,4") == at(1, 2))
        #expect(GeoUri.find("«geo:1,2»") == at(1, 2))
        #expect(GeoUri.find("no position here") == nil)
        #expect(GeoUri.find("xgeo:1,2") == nil, "a token glued to prose is not a position")
        #expect(GeoUri.find("geo:91,0 is not a place") == nil, "a token that fails the grammar is plain text")
        #expect(GeoUri.find("geo: 1,2") == nil)
        #expect(GeoUri.find("geo:91,0 then geo:3,4") == at(3, 4))
    }

    @Test func stripRemovesThePositionAndTheLineItStoodOn() {
        #expect(GeoUri.strip("See you at the gate\ngeo:37.421998,-122.084000;u=12") == "See you at the gate")
        #expect(GeoUri.strip("geo:37.421998,-122.084000;u=12").isEmpty)
        #expect(GeoUri.strip("meet at geo:1,2 now") == "meet at now")
        #expect(GeoUri.strip("first\n\nsecond\ngeo:1,2") == "first\n\nsecond")
        #expect(GeoUri.strip("untouched text") == "untouched text")
        #expect(GeoUri.strip("geo:91,0 stays") == "geo:91,0 stays")
    }

    @Test func stripCutsLinesAsKotlinDoesAndTouchesNothingWithoutAScheme() {
        #expect(GeoUri.strip("a\r\ngeo:1,2\r\nb") == "a\nb", "CRLF, LF and CR all end a line")
        #expect(GeoUri.strip("a\rgeo:1,2\rb") == "a\nb")
        #expect(GeoUri.strip("  a  \n") == "  a  \n", "no geo:, nothing trimmed")
        #expect(GeoUri.strip("  a\n geo:91,0 ") == "a\n geo:91,0", "a scheme anywhere trims the ends")
        #expect(GeoUri.strip("x  geo:1,2\tand\t\tmore") == "x and more", "runs of spaces and tabs left behind become one")
        #expect(GeoUri.strip("x\tgeo:1,2") == "x", "a lone tab is trimmed")
    }

    @Test func describeNamesThePositionOnOneLine() {
        #expect(
            GeoUri.describe("See you at the gate\ngeo:37.421998,-122.084000;u=12", label: GeoUri.label)
                == "See you at the gate 📍 Location")
        #expect(GeoUri.describe("geo:1,2", label: GeoUri.label) == "📍 Location")
        #expect(GeoUri.describe("geo:1,2, then geo:3,4.", label: "Location") == "Location, then Location.")
        #expect(GeoUri.describe("plain", label: GeoUri.label) == "plain")
        #expect(GeoUri.describe("", label: GeoUri.label).isEmpty)
        #expect(GeoUri.describe("a  b", label: "L") == "a  b", "no geo:, nothing collapsed")
    }

    /// Android collapses Java regex `\s` runs first and trims Kotlin's whitespace after, so a U+0085 at an end goes:
    /// `normalizeSingleLine`, which trims first, would keep it as a space.
    @Test func describeCollapsesBeforeItTrims() {
        #expect(GeoUri.describe("geo:1,2 \u{85}", label: "L") == "L")
        #expect(GeoUri.describe("a\u{85}\u{85}b geo:1,2", label: "L") == "a b L")
        #expect(GeoUri.describe("\u{1C}geo:1,2\u{1C}", label: "L") == "L")
    }

    // MARK: Redaction

    /// A point interpolated into a log line, an error or a dump shows no coordinates.
    @Test func aPointPrintsNoCoordinates() {
        var dumped = ""
        dump(point, to: &dumped)
        for text in ["\(point)", String(reflecting: point), dumped, "\([point])"] {
            #expect(!text.contains("37"), "\(text)")
            #expect(!text.contains("122"), "\(text)")
        }
    }
}
