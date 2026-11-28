/// The rules about a spool URL's text (`SpoolUrl.kt` in knit-next, knit-next ADR 2026-09.66cw), shared by the dialer and
/// the relay settings so the two never disagree about which URL a build may use.
///
/// The text is read as UTF-8 bytes, never as characters (ADR 2026-09.jc2x): every separator is ASCII, and a combining
/// mark after a `/` would otherwise hide it from a search by `Character`.
///
/// One departure from the Kotlin: a scheme is matched ignoring ASCII case only. Kotlin's `startsWith(ignoreCase = true)`
/// also folds U+017F, the long s, into `s`, so it reads `wſs://` as `wss://`. Refusing that scheme here costs nothing an
/// honest relay uses.
public enum SpoolURL {
    /// The house relay every phone seeds (knit-next `res/values/spools.xml`).
    public static let house = "wss://public-1.spool.getknit.app/spool/v1"

    private static let secureScheme = Array("wss://".utf8)
    private static let cleartextScheme = Array("ws://".utf8)
    private static let separator = Array("://".utf8)
    /// Printable ASCII, `!` to `~`.
    private static let firstPrintable: UInt8 = 0x21
    private static let lastPrintable: UInt8 = 0x7E
    /// A port's most digits and its largest value, and a dotted quad's octets and an octet's largest value.
    private static let maxPortDigits = 5
    private static let maxPort = 65_535
    private static let dottedQuadOctets = 4
    private static let maxOctet = 255
    private static let maxOctetDigits = 3
    /// What starts a hex label, as `inet_aton` reads one.
    private static let hexPrefixes = [Array("0x".utf8), Array("0X".utf8)]
    /// What ends an authority as the socket reads one (`AUTHORITY_END`, `SpoolUrl.kt:96`): a `\` is a `/` to it.
    private static let authorityEnds: [UInt8] = [UInt8(ascii: "/"), UInt8(ascii: "\\"), UInt8(ascii: "?"), UInt8(ascii: "#")]
    /// A house relay's former host name and its current one (knit-spool-coordinator ADR 2026-10.ftp9): the same spool,
    /// matched exactly, never as a suffix, since `lab.lax.spool.getknit.app` is another spool.
    private static let renamedHosts = [("lax.spool.getknit.app", "public-1.spool.getknit.app")]

    /// Whether `url` is one this build dials: a scheme it may use, `wss://` always and `ws://` only when `allowCleartext`,
    /// which the caller sets in a debug build alone (C-7.1-2), on a URL of the one shape ``isWellFormed(_:)`` passes
    /// (`isAcceptable`, `SpoolUrl.kt:48` at knit-next `main`). Both the relay settings and the dialer ask, so a release
    /// build is never pointed at a plaintext relay, however its settings were edited, and every door refuses what the
    /// dialer would.
    public static func isAcceptable(_ url: String, allowCleartext: Bool) -> Bool {
        guard let scheme = scheme(of: Array(url.utf8)) else {
            return false
        }
        return (scheme == secureScheme || allowCleartext) && isWellFormed(url)
    }

    /// Whether `url` has the one shape a spool URL takes, whatever its scheme (`isWellFormed`, `SpoolUrl.kt:69-94` at
    /// knit-next `main`, knit-next ADR 2026-11.ut8g): `scheme://host[:port]`, then nothing, a path or a query, all printable
    /// ASCII with no `\` and no `#` anywhere. The host is dot-separated labels of letters, digits, `-` and `_`, or a bracketed
    /// IPv6 literal of hex digits, `:` and `.`, and a port is 1 to 65535 with no leading zero. A host the resolver would
    /// read as a number, every label digits or `0x` hex, must be four plain decimal octets: `inet_aton` reads `010` as octal
    /// and `3232235777` as one address. So no user info, percent-escape or letter outside ASCII reaches the host, and the
    /// host a relay's row shows is the host its socket dials. Read over bytes, as Kotlin's pattern reads ASCII.
    public static func isWellFormed(_ url: String) -> Bool {
        let bytes = Array(url.utf8)
        var at = bytes.prefix(while: isLetter).count
        guard at > 0, bytes[at...].starts(with: separator) else {
            return false
        }
        at += separator.count
        let hostStart = at
        guard let hostEnd = hostEnd(bytes, from: at) else {
            return false
        }
        at = hostEnd
        if at < bytes.count, bytes[at] == ascii(":") {
            let digits = bytes[(at + 1)...].prefix(while: isDigit)
            guard let first = digits.first, first != ascii("0"), digits.count <= maxPortDigits, let port = Int(text(digits)),
                port <= maxPort
            else {
                return false
            }
            at += 1 + digits.count
        }
        if at < bytes.count {
            guard bytes[at] == ascii("/") || bytes[at] == ascii("?"), bytes[(at + 1)...].allSatisfy(isPathByte) else {
                return false
            }
        }
        return !isNumeric(host: bytes[hostStart..<hostEnd]) || isDottedQuad(bytes[hostStart..<hostEnd])
    }

    /// Whether `url` shows a person the host its socket dials: every byte printable ASCII, so no space, control, format
    /// character, bidi override or lookalike letter, and an authority with no user info (`@`) and no backslash, which a
    /// shown `host[:port]` would read differently from the parser that dials. An invite's URL must pass (ADR
    /// 2026-11.adrq).
    public static func isPlain(_ url: String) -> Bool {
        let bytes = Array(url.utf8)
        guard bytes.allSatisfy({ (firstPrintable...lastPrintable).contains($0) }) else {
            return false
        }
        let rest = firstIndex(of: separator, in: bytes).map { bytes[($0 + separator.count)...] } ?? bytes[...]
        let authority = rest.prefix { $0 != ascii("/") && $0 != ascii("?") && $0 != ascii("#") }
        return !authority.contains(ascii("@")) && !authority.contains(ascii("\\"))
    }

    /// The one stored form of `url` (`canonical`): the scheme lowercased and a renamed house relay's host replaced,
    /// nothing else touched, since a path and a token are case-sensitive. Relays are matched by exact text downstream,
    /// so a typed `WSS://relay/spool/v1` and an invite's `wss://relay/spool/v1` would otherwise be two rows for one
    /// host. A URL with neither scheme comes back as it was.
    public static func canonical(_ url: String) -> String {
        let bytes = Array(url.utf8)
        guard let scheme = scheme(of: bytes) else {
            return url
        }
        let rest = bytes[scheme.count...]
        let end = rest.firstIndex { authorityEnds.contains($0) } ?? rest.endIndex
        let authority = rest[..<end]
        let at = authority.lastIndex(of: ascii("@"))
        let hostPort = at.map { authority[($0 + 1)...] } ?? authority
        // An IPv6 literal is never a renamed relay.
        guard hostPort.first != ascii("["), let renamed = renamedHost(Array(hostPort.prefix { $0 != ascii(":") })) else {
            return text(scheme + rest)
        }
        let userInfo = at.map { Array(authority[...$0]) } ?? []
        let port = hostPort.drop { $0 != ascii(":") }
        return text(scheme + userInfo + Array(renamed.utf8) + port + rest[end...])
    }

    /// `url` without its `?k=` token (`redact`). Every rendering of a relay goes through this: the token is a private
    /// spool's whole access control, so it never reaches a log line, a screen or a bug report.
    public static func redact(_ url: String) -> String {
        let bytes = Array(url.utf8)
        return text(bytes.prefix { $0 != ascii("?") })
    }

    /// The `host[:port]` a relay's row shows (`host`, `SpoolUrl.kt:157-161` at knit-next `main`): no scheme, user info, path
    /// or token, read off the authority as the socket ends it (at `/`, `\`, `?` or `#`) and after its last `@`, so a row
    /// stored before the shape rule is titled with the host it would reach. The redacted URL when the shape is unexpected,
    /// so a row is never empty.
    public static func host(_ url: String) -> String {
        let withoutToken = Array(redact(url).utf8)
        guard let start = firstIndex(of: separator, in: withoutToken) else {
            return text(withoutToken)
        }
        let authority = withoutToken[(start + separator.count)...].prefix { !authorityEnds.contains($0) }
        let hostPort = authority.lastIndex(of: ascii("@")).map { authority[($0 + 1)...] } ?? authority
        return hostPort.isEmpty ? text(withoutToken) : text(hostPort)
    }

    /// Where a host that starts at `start` ends: a bracketed IPv6 literal, or one or more non-empty labels joined by single
    /// dots, so a leading, trailing or doubled dot is no host. `nil` when no host starts there.
    private static func hostEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        if start < bytes.count, bytes[start] == ascii("[") {
            let literal = bytes[(start + 1)...].prefix(while: isLiteralByte)
            let close = start + 1 + literal.count
            guard !literal.isEmpty, close < bytes.count, bytes[close] == ascii("]") else {
                return nil
            }
            return close + 1
        }
        var at = start
        while true {
            let label = bytes[at...].prefix(while: isLabelByte)
            guard !label.isEmpty else {
                return nil
            }
            at += label.count
            guard at + 1 < bytes.count, bytes[at] == ascii("."), isLabelByte(bytes[at + 1]) else {
                return at < bytes.count && bytes[at] == ascii(".") ? nil : at
            }
            at += 1
        }
    }

    /// Whether every label of `host` is one `inet_aton` reads as part of a number (`NUMERIC_LABEL`): decimal or octal
    /// digits, or `0x` and hex digits. A bracketed literal is never numeric this way.
    private static func isNumeric(host: ArraySlice<UInt8>) -> Bool {
        host.first != ascii("[") && host.split(separator: ascii("."), omittingEmptySubsequences: false).allSatisfy(isNumericLabel)
    }

    private static func isNumericLabel(_ label: ArraySlice<UInt8>) -> Bool {
        if let prefix = hexPrefixes.first(where: { label.starts(with: $0) }) {
            return label.dropFirst(prefix.count).allSatisfy(isHexDigit)
        }
        return !label.isEmpty && label.allSatisfy(isDigit)
    }

    /// Whether `host` is four decimal octets from 0 to 255 with no leading zero (`DOTTED_QUAD`), the one numeric host whose
    /// text is the address dialled.
    private static func isDottedQuad(_ host: ArraySlice<UInt8>) -> Bool {
        let octets = host.split(separator: ascii("."), omittingEmptySubsequences: false)
        return octets.count == dottedQuadOctets
            && octets.allSatisfy { octet in
                guard (1...maxOctetDigits).contains(octet.count), octet.allSatisfy(isDigit), octet.count == 1 || octet.first != ascii("0"),
                    let value = Int(text(octet))
                else {
                    return false
                }
                return value <= maxOctet
            }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (ascii("A")...ascii("Z")).contains(byte) || (ascii("a")...ascii("z")).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (ascii("0")...ascii("9")).contains(byte)
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (ascii("a")...ascii("f")).contains(byte) || (ascii("A")...ascii("F")).contains(byte)
    }

    /// A host label's byte: a letter, a digit, `-` or `_`.
    private static func isLabelByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || isDigit(byte) || byte == ascii("-") || byte == ascii("_")
    }

    /// An IPv6 literal's byte: a hex digit, `:` or `.`.
    private static func isLiteralByte(_ byte: UInt8) -> Bool {
        isHexDigit(byte) || byte == ascii(":") || byte == ascii(".")
    }

    /// A path or query byte: printable ASCII but `#` (0x23) and `\` (0x5C).
    private static func isPathByte(_ byte: UInt8) -> Bool {
        (firstPrintable...lastPrintable).contains(byte) && byte != ascii("#") && byte != ascii("\\")
    }

    /// Which scheme `url` carries, as its lowercase bytes, or `nil` for any other.
    private static func scheme(of url: [UInt8]) -> [UInt8]? {
        for scheme in [secureScheme, cleartextScheme] where url.count >= scheme.count {
            if zip(url, scheme).allSatisfy({ asciiLowercase($0) == $1 }) {
                return scheme
            }
        }
        return nil
    }

    /// The current name for a former house host, read as Kotlin's `lowercase()` reads it and compared by bytes.
    private static func renamedHost(_ host: [UInt8]) -> String? {
        let lowered = text(host).lowercased()
        return renamedHosts.first { lowered.utf8.elementsEqual($0.0.utf8) }?.1
    }

    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else {
            return nil
        }
        return (0...(haystack.count - needle.count)).first { haystack[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    private static func asciiLowercase(_ byte: UInt8) -> UInt8 {
        (ascii("A")...ascii("Z")).contains(byte) ? byte + (ascii("a") - ascii("A")) : byte
    }

    private static func ascii(_ scalar: Unicode.Scalar) -> UInt8 {
        UInt8(ascii: scalar)
    }

    /// Bytes cut from valid UTF-8 at ASCII boundaries, which are valid UTF-8 again, so decoding substitutes nothing.
    private static func text(_ bytes: some Collection<UInt8>) -> String {
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: bytes, as: UTF8.self)
    }
}
