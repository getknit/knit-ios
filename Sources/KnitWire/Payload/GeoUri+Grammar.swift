extension GeoUri {
    // MARK: The grammar

    /// Whether `text` starts with `geo:`, ignoring ASCII case (`startsWith("geo:", ignoreCase = true)`).
    static func hasScheme(_ text: ArraySlice<Unicode.Scalar>) -> Bool {
        var reader = Reader(text)
        return reader.literal("geo:")
    }

    /// `token` matched whole against `GeoUri.GRAMMAR` (`GeoUri.kt:48-53`), then read as `GeoUri.parse` reads it
    /// (`GeoUri.kt:84-98`): both coordinates in range, and a radius rounded up to at least one metre.
    static func parse(scalars token: ArraySlice<Unicode.Scalar>) -> GeoPoint? {
        var reader = Reader(token)
        guard reader.literal("geo:"),
            let latitude = reader.coordinate(digits: latitudeDigits),
            reader.literal(","),
            let longitude = reader.coordinate(digits: longitudeDigits)
        else {
            return nil
        }
        // An altitude, `,-?\d+(?:\.\d+)?`, matched and never read. Nothing after the longitude but this group starts with a
        // comma, so a comma that does not lead a whole altitude fails the token, backtracking or not.
        if reader.peek == "," {
            reader.advance()
            reader.skipHyphen()
            guard reader.decimalDigits() else {
                return nil
            }
            if reader.peek == "." {
                reader.advance()
                guard reader.decimalDigits() else {
                    return nil
                }
            }
        }
        _ = reader.literal(";crs=wgs84")
        var radius: Double?
        if reader.literal(";u=") {
            guard let metres = reader.unsignedNumber() else {
                return nil
            }
            radius = metres
        }
        if reader.peek == "?" {
            reader.advance()
            while let scalar = reader.peek, !TextLimits.isJavaRegexWhitespace(scalar) {
                reader.advance()
            }
        }
        guard reader.atEnd, abs(latitude) <= latitudeLimit, abs(longitude) <= longitudeLimit else {
            return nil
        }
        let accuracy = radius.map { metres in max(1, Int(min(metres.rounded(.up), largestRadius))) }
        return GeoPoint(latitude: latitude, longitude: longitude, accuracyMetres: accuracy)
    }
}

private struct Reader {
    private let scalars: ArraySlice<Unicode.Scalar>
    private var index: Int

    init(_ scalars: ArraySlice<Unicode.Scalar>) {
        self.scalars = scalars
        index = scalars.startIndex
    }

    var atEnd: Bool { index == scalars.endIndex }
    var peek: Unicode.Scalar? { atEnd ? nil : scalars[index] }

    mutating func advance() {
        index += 1
    }

    /// A copy moved on by `count`.
    func advanced(by count: Int) -> Self {
        var copy = self
        copy.index += count
        return copy
    }

    /// Reads `text` ignoring case as ICU folds it, or reads nothing and answers `false`.
    mutating func literal(_ text: String) -> Bool {
        var probe = self
        for expected in text.unicodeScalars {
            guard let scalar = probe.peek, Self.folds(scalar, to: expected) else {
                return false
            }
            probe.advance()
        }
        self = probe
        return true
    }

    /// `-?\d{a,b}(?:\.\d{1,12})?` with ASCII digits, as a number: a coordinate.
    mutating func coordinate(digits allowed: ClosedRange<Int>) -> Double? {
        let start = index
        skipHyphen()
        let whole = asciiDigits()
        guard allowed.contains(whole) else {
            return nil
        }
        if peek == "." {
            let fraction = advanced(by: 1).countingASCIIDigits()
            guard GeoUri.fractionDigits.contains(fraction) else {
                return nil
            }
            index += 1 + fraction
        }
        return Double(String(String.UnicodeScalarView(scalars[start..<index])))
    }

    /// `\d+(?:\.\d+)?` with ASCII digits, as a number: the uncertainty.
    mutating func unsignedNumber() -> Double? {
        let start = index
        guard asciiDigits() > 0 else {
            return nil
        }
        if peek == ".", advanced(by: 1).countingASCIIDigits() > 0 {
            advance()
            _ = asciiDigits()
        }
        return Double(String(String.UnicodeScalarView(scalars[start..<index])))
    }

    mutating func skipHyphen() {
        if peek == "-" {
            advance()
        }
    }

    /// Reads ICU's `\d+`, any decimal digit, and answers whether it read one.
    mutating func decimalDigits() -> Bool {
        let start = index
        while let scalar = peek, scalar.properties.generalCategory == .decimalNumber {
            advance()
        }
        return index > start
    }

    /// Reads ASCII digits and answers how many.
    private mutating func asciiDigits() -> Int {
        let count = countingASCIIDigits()
        index += count
        return count
    }

    private func countingASCIIDigits() -> Int {
        var count = 0
        while index + count < scalars.endIndex, ("0"..."9").contains(scalars[index + count]) {
            count += 1
        }
        return count
    }

    /// Whether `scalar` matches `expected`, an ASCII character of the grammar, under ICU's case folding: ASCII case, and
    /// U+017F, which folds to `s`. No other character folds to a letter the grammar spells.
    private static func folds(_ scalar: Unicode.Scalar, to expected: Unicode.Scalar) -> Bool {
        if scalar == expected {
            return true
        }
        if scalar.isASCII, expected.properties.isAlphabetic {
            return scalar.properties.lowercaseMapping == expected.properties.lowercaseMapping
        }
        return expected == "s" && scalar == "\u{17F}"
    }
}
