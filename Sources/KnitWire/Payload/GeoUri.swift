/// The text form a shared location takes inside a message body (knit-next `GeoUri.kt`, ADR 2026-09.tss4 there): an
/// RFC 5870 `geo:` token, `geo:37.421998,-122.084000;u=12`, carried as ordinary words. No wire field, capability bit or
/// blob carries it, so a build that predates it shows the line as text.
///
/// The rules are ART's, not the desktop JDK's (ADR 2026-10.7uyt). `GeoUri.GRAMMAR` runs on ICU there, so it is matched
/// here by hand over Unicode scalars, the code points ICU walks:
/// - `\d` in the altitude, which is never read as a number, is any decimal digit (`Nd`); in the latitude, the longitude
///   and the uncertainty only ASCII digits parse, since Kotlin's `toDoubleOrNull` refuses others and the token with them;
/// - `\S` in the query is anything but ``TextLimits/isJavaRegexWhitespace(_:)``;
/// - the case-insensitive literals fold as ICU does, which lets `ſ` (U+017F) stand for `s` in `crs=wgs84`;
/// - a token is a run between ``TextLimits/isKotlinWhitespace(_:)`` characters, as `Char.isWhitespace` splits it.
///
/// A Swift `Regex` would compare grapheme clusters, and `?` with a combining mark after it would stop matching `\?`.
public enum GeoUri {
    /// The stand-in a line shows for a position when the reader's own words are not to hand (`GeoUri.LABEL`).
    public static let label = "📍 Location"
    /// The longest token read, in UTF-16 units (`GeoUri.MAX_TOKEN_LENGTH`); the grammar caps well under it.
    public static let maxTokenLength = 96

    /// How far a latitude and a longitude reach, in degrees.
    static let latitudeLimit = 90.0
    static let longitudeLimit = 180.0
    /// The decimals `format` writes (`%.6f`).
    static let decimals = 6
    /// The largest radius Kotlin's `Double.toInt()` keeps: `Int.MAX_VALUE`, where it saturates and Swift would trap.
    static let largestRadius = 2_147_483_647.0
    /// The integer digits a latitude and a longitude may have, and the decimals either may.
    static let latitudeDigits = 1...2
    static let longitudeDigits = 1...3
    static let fractionDigits = 1...12
    /// The shortest run of spaces and tabs `strip` squeezes to one (`[ \t]{2,}`).
    static let blankRun = 2

    /// Punctuation that opens on a token and is not part of it (`LEADING_PUNCT`).
    static let leading: Set<Unicode.Scalar> = ["(", "\"", "'", "“", "‘", "«", "[", "{"]
    /// Punctuation that trails a token in prose and is not part of it (`TRAILING_PUNCT`).
    static let trailing: Set<Unicode.Scalar> = [".", ",", ";", ":", "!", "?", "\"", "'", "”", "’", "»", ")", "]", "}"]

    // MARK: Reading

    /// `text` as exactly one position, or `nil` when it is anything else (`GeoUri.parse`). Never traps: a radius past
    /// what Kotlin's `Int` holds saturates there.
    public static func parse(_ text: some StringProtocol) -> GeoPoint? {
        guard text.utf16.count <= maxTokenLength else {
            return nil
        }
        return parse(scalars: ArraySlice(text.unicodeScalars))
    }

    /// The first position in `body`, or `nil` when none of its tokens parses (`GeoUri.find`).
    public static func find(_ body: String) -> GeoPoint? {
        let scalars = Array(body.unicodeScalars)
        guard mentionsScheme(ArraySlice(scalars)) else {
            return nil
        }
        return scan(ArraySlice(scalars)).first?.point
    }

    /// `body` with every position taken out, for a bubble that draws the card in its place (`GeoUri.strip`): a line that
    /// held only positions goes with them, runs of spaces or tabs left behind become one, and the ends are trimmed. A body
    /// without `geo:` comes back untouched.
    public static func strip(_ body: String) -> String {
        let scalars = Array(body.unicodeScalars)
        guard mentionsScheme(ArraySlice(scalars)) else {
            return body
        }
        let kept = lines(of: scalars).compactMap { line -> String? in
            let found = scan(line)
            guard !found.isEmpty else {
                return string(line)
            }
            let rest = TextLimits.trimmed(squeezingBlankRuns(removing(found, from: line)))
            return rest.isEmpty ? nil : rest
        }
        return TextLimits.trimmed(kept.joined(separator: "\n"))
    }

    /// `body` with every position replaced by `label`, on one line (`GeoUri.describe`): what a list, a notification and
    /// a reply's quote show. Each run of Java regex `\s` becomes one space before Kotlin's `trim()`, in that order, which
    /// differs from ``TextLimits/normalizeSingleLine(_:)`` on U+0085. A body without `geo:` comes back untouched.
    public static func describe(_ body: String, label: String) -> String {
        let scalars = Array(body.unicodeScalars)
        guard mentionsScheme(ArraySlice(scalars)) else {
            return body
        }
        var out = String.UnicodeScalarView()
        var cursor = scalars.startIndex
        for found in scan(ArraySlice(scalars)) {
            out.append(contentsOf: scalars[cursor..<found.range.lowerBound])
            out.append(contentsOf: label.unicodeScalars)
            cursor = found.range.upperBound
        }
        out.append(contentsOf: scalars[cursor...])
        return TextLimits.trimmed(TextLimits.collapsingWhitespaceRuns(String(out)))
    }

    // MARK: Scanning

    /// One position found, and the scalars its token spans.
    private struct Found {
        let range: Range<Int>
        let point: GeoPoint
    }

    /// Every whitespace-bounded token of `text` that parses, with the punctuation around each left outside it
    /// (`GeoUri.scan`).
    private static func scan(_ text: ArraySlice<Unicode.Scalar>) -> [Found] {
        var found: [Found] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !TextLimits.isKotlinWhitespace(text[index]) else {
                index += 1
                continue
            }
            var end = index
            while end < text.endIndex, !TextLimits.isKotlinWhitespace(text[end]) {
                end += 1
            }
            var start = index
            while start < end, leading.contains(text[start]) {
                start += 1
            }
            var stop = end
            while stop > start, trailing.contains(text[stop - 1]) {
                stop -= 1
            }
            let token = text[start..<stop]
            if hasScheme(token), utf16Count(token) <= maxTokenLength, let point = parse(scalars: token) {
                found.append(Found(range: start..<stop, point: point))
            }
            index = end
        }
        return found
    }

    /// Whether `text` holds `geo:` anywhere, ignoring ASCII case (`body.contains("geo:", ignoreCase = true)`): no other
    /// character upper- or lower-cases to one of its letters.
    private static func mentionsScheme(_ text: ArraySlice<Unicode.Scalar>) -> Bool {
        var index = text.startIndex
        while index < text.endIndex {
            if hasScheme(text[index...]) {
                return true
            }
            index += 1
        }
        return false
    }

    /// `text` cut into lines as Kotlin's `lines()` cuts it: at CRLF, LF or CR.
    private static func lines(of text: [Unicode.Scalar]) -> [ArraySlice<Unicode.Scalar>] {
        var lines: [ArraySlice<Unicode.Scalar>] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let scalar = text[index]
            guard scalar == "\n" || scalar == "\r" else {
                index += 1
                continue
            }
            lines.append(text[start..<index])
            index += 1
            if scalar == "\r", index < text.endIndex, text[index] == "\n" {
                index += 1
            }
            start = index
        }
        lines.append(text[start...])
        return lines
    }

    /// `line` without the tokens `found` spans.
    private static func removing(_ found: [Found], from line: ArraySlice<Unicode.Scalar>) -> String {
        var out = String.UnicodeScalarView()
        var cursor = line.startIndex
        for each in found {
            out.append(contentsOf: line[cursor..<each.range.lowerBound])
            cursor = each.range.upperBound
        }
        out.append(contentsOf: line[cursor...])
        return String(out)
    }

    /// `text` with each run of two or more spaces or tabs made one space (`Regex("[ \\t]{2,}")`); a lone tab stays.
    private static func squeezingBlankRuns(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var run = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == " " || scalar == "\t" {
                run.append(scalar)
                continue
            }
            out.append(contentsOf: run.count >= blankRun ? " ".unicodeScalars : run)
            run = String.UnicodeScalarView()
            out.append(scalar)
        }
        out.append(contentsOf: run.count >= blankRun ? " ".unicodeScalars : run)
        return String(out)
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        String(String.UnicodeScalarView(scalars))
    }

    private static func utf16Count(_ scalars: ArraySlice<Unicode.Scalar>) -> Int {
        scalars.reduce(0) { $0 + $1.utf16.count }
    }
}
