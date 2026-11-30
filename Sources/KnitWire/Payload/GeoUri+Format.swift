extension GeoUri {
    // MARK: Writing

    /// The first dropped digit that rounds the kept ones up, half-up as Java's `Formatter` rounds.
    static let roundsUp = 5
    /// The digit a carry turns to 0.
    static let largestDigit = 9

    /// The token for `point`, clamped into range, with `;u=` only when the fix carried a radius above 0
    /// (`GeoUri.format`). `nil` when a coordinate is not a finite number, where Android would write `NaN`.
    public static func format(_ point: GeoPoint) -> String? {
        guard point.latitude.isFinite, point.longitude.isFinite else {
            return nil
        }
        let latitude = min(max(point.latitude, -latitudeLimit), latitudeLimit)
        let longitude = min(max(point.longitude, -longitudeLimit), longitudeLimit)
        let core = "geo:" + fixed(latitude) + "," + fixed(longitude)
        guard let accuracy = point.accuracyMetres, accuracy > 0 else {
            return core
        }
        return core + ";u=\(accuracy)"
    }

    /// The body a message carrying `point` sends (`ChatViewModel.bodyWithLocation`, `ChatViewModel.kt:2653-2686`): the
    /// words, already trimmed, then the token on a line of its own. The words go first, so a build that predates the card
    /// reads them before the token, and they are cut first, so the token always fits under ``TextLimits/message``: the
    /// receiver clamps the body there, and a token past it would be the part that vanished. No words send the token alone.
    /// `nil` when ``format(_:)`` refuses the point.
    public static func body(_ words: String, with point: GeoPoint) -> String? {
        guard let token = format(point) else {
            return nil
        }
        let kept = TextLimits.truncated(words, toUTF16: TextLimits.message - token.utf16.count - 1)
        return kept.isEmpty ? token : kept + "\n" + token
    }

    /// The plain `lat, lon` a person copies into a maps app's search box (`GeoUri.coordinates`), unclamped, as Android
    /// writes it.
    public static func coordinates(_ point: GeoPoint) -> String {
        fixed(point.latitude) + ", " + fixed(point.longitude)
    }

    /// `String.format(Locale.ROOT, "%.6f", value)` as Java's `Formatter` writes it: the shortest decimal digits of
    /// `value` rounded half-up at the sixth decimal, where `String(format:)` would round the binary value and could
    /// differ in the last digit on an exact tie. A negative value, zero included, keeps its sign, as Java's does.
    static func fixed(_ value: Double) -> String {
        // Java writes what is no finite number as `NaN`, `Infinity` or `-Infinity`.
        guard value.isFinite else {
            if value.isNaN {
                return "NaN"
            }
            return value < 0 ? "-Infinity" : "Infinity"
        }
        var (digits, point) = decimalDigits(of: value.magnitude)
        if point < 0 {
            digits.insert(contentsOf: repeatElement(0, count: -point), at: 0)
            point = 0
        }
        let needed = point + decimals + 1
        if digits.count < needed {
            digits.append(contentsOf: repeatElement(0, count: needed - digits.count))
        }
        var kept = Array(digits[..<(point + decimals)])
        if digits[point + decimals] >= roundsUp {
            var index = kept.count - 1
            while index >= 0, kept[index] == largestDigit {
                kept[index] = 0
                index -= 1
            }
            if index >= 0 {
                kept[index] += 1
            } else {
                kept.insert(1, at: 0)
                point += 1
            }
        }
        var whole = kept[..<point].drop { $0 == 0 }.map(String.init).joined()
        if whole.isEmpty {
            whole = "0"
        }
        let fraction = kept[point...].map(String.init).joined()
        return (value.sign == .minus ? "-" : "") + whole + "." + fraction
    }

    /// The decimal digits of a finite, non-negative `value`'s shortest form (`description`, `"37.421998"` or `"5e-07"`),
    /// and where the decimal point falls among them.
    private static func decimalDigits(of value: Double) -> (digits: [Int], point: Int) {
        let text = value.description
        var mantissa = Substring(text)
        var exponent = 0
        if let mark = text.firstIndex(of: "e"), let power = Int(text[text.index(after: mark)...]) {
            mantissa = text[..<mark]
            exponent = power
        }
        // `split` with empty pieces kept always answers at least one.
        let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        let whole = parts[0]
        let fraction = parts.count > 1 ? parts[1] : ""
        let digits = (whole + fraction).compactMap(\.wholeNumberValue)
        return (digits, whole.count + exponent)
    }
}
