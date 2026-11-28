import KnitWire
import Testing

/// The rules every door that stores or dials a relay agrees on (knit-next's `SpoolUrlTest`, ADR 2026-11.adrq). The
/// build document's URL and the ticket host are Android's alone and are not ported.
@Suite struct SpoolURLTests {
    @Test func aSchemeIsReadIgnoringItsCase() {
        #expect(SpoolURL.isAcceptable("WSS://relay.example.org/spool/v1", allowCleartext: false))
        #expect(SpoolURL.isAcceptable("Wss://relay.example.org/spool/v1", allowCleartext: false))
        #expect(SpoolURL.isAcceptable("WS://10.0.0.5:8080/spool/v1", allowCleartext: true))
    }

    @Test func caseDoesNotWidenWhatAReleaseBuildMayDial() {
        #expect(!SpoolURL.isAcceptable("WS://10.0.0.5:8080/spool/v1", allowCleartext: false))
        #expect(!SpoolURL.isAcceptable("ws://10.0.0.5:8080/spool/v1", allowCleartext: false))
        #expect(!SpoolURL.isAcceptable("HTTPS://relay.example.org/spool/v1", allowCleartext: true))
        #expect(!SpoolURL.isAcceptable("relay.example.org/spool/v1", allowCleartext: true))
        #expect(!SpoolURL.isAcceptable("", allowCleartext: true))
        #expect(!SpoolURL.isAcceptable("wss:/", allowCleartext: true))
    }

    /// The one departure from Kotlin: its `startsWith(ignoreCase = true)` folds the long s into `s`; this build refuses
    /// a scheme that is not ASCII.
    @Test func aSchemeSpelledWithALongSIsRefused() {
        #expect(!SpoolURL.isAcceptable("w\u{017F}s://relay.example.org/spool/v1", allowCleartext: true))
        #expect(SpoolURL.canonical("w\u{017F}s://relay.example.org/spool/v1") == "w\u{017F}s://relay.example.org/spool/v1")
    }

    @Test func theStoredFormLowercasesTheSchemeAndNothingElse() {
        #expect(SpoolURL.canonical("WSS://Relay.Example.ORG/Spool/v1?k=SeCrEt") == "wss://Relay.Example.ORG/Spool/v1?k=SeCrEt")
        #expect(SpoolURL.canonical("WS://10.0.0.5:8080/spool/v1") == "ws://10.0.0.5:8080/spool/v1")
        #expect(SpoolURL.canonical("wss://relay.example.org/spool/v1") == "wss://relay.example.org/spool/v1")
        #expect(SpoolURL.canonical("HTTPS://relay.example.org") == "HTTPS://relay.example.org")
    }

    @Test func theRenamedHouseRelayFoldsToItsCurrentNameKeepingThePortPathAndToken() {
        #expect(SpoolURL.canonical("wss://lax.spool.getknit.app/spool/v1") == SpoolURL.house)
        #expect(
            SpoolURL.canonical("WSS://LAX.spool.getknit.app:8443/spool/v1?k=SeCrEt")
                == "wss://public-1.spool.getknit.app:8443/spool/v1?k=SeCrEt"
        )
        #expect(SpoolURL.canonical("wss://lax.spool.getknit.app?k=t") == "wss://public-1.spool.getknit.app?k=t")
        #expect(SpoolURL.canonical("wss://u@lax.spool.getknit.app/spool/v1") == "wss://u@public-1.spool.getknit.app/spool/v1")
        #expect(SpoolURL.canonical(SpoolURL.house) == SpoolURL.house)
    }

    @Test func onlyTheExactFormerHostIsRenamedNeverTheLabUnderIt() {
        for url in [
            "wss://lab.lax.spool.getknit.app/spool/v1",
            "wss://stun.lab.lax.spool.getknit.app/x",
            "wss://lax.spool.getknit.app.evil/spool/v1",
            "wss://relay.example.org/lax.spool.getknit.app",
            "wss://[::1]:9470/spool/v1",
        ] {
            #expect(SpoolURL.canonical(url) == url)
        }
    }

    /// A combining mark after a separator leaves the separator whole: the text is read as bytes, as Kotlin reads chars.
    @Test func aCombiningMarkNeverHidesASeparator() {
        #expect(SpoolURL.redact("wss://relay.example.org/spool/v1?\u{301}k=secret") == "wss://relay.example.org/spool/v1")
        #expect(SpoolURL.host("wss://relay.example.org/\u{301}spool/v1") == "relay.example.org")
    }

    @Test func theHostRowAndTheRedactionDoNotCareAboutCase() {
        #expect(SpoolURL.host("WSS://relay.example.org/spool/v1?k=secret-token") == "relay.example.org")
        #expect(SpoolURL.redact("WSS://relay.example.org/spool/v1?k=secret-token") == "WSS://relay.example.org/spool/v1")
        #expect(SpoolURL.host("wss://relay.example.org:9470?k=secret-token") == "relay.example.org:9470")
    }

    @Test func aRowNeverRendersEmpty() {
        #expect(SpoolURL.host("relay.example.org?k=secret-token") == "relay.example.org")
        #expect(SpoolURL.host("wss:///spool/v1") == "wss:///spool/v1")
        #expect(SpoolURL.host("ws") == "ws")
    }

    /// knit-next's `a spool URL has one shape whatever scheme it carries` (`SpoolUrlTest.kt:87` at `main`, ADR 2026-11.ut8g):
    /// a bare host[:port], then nothing, a path or a query, in printable ASCII with no `\` or `#`.
    @Test func aSpoolURLHasOneShapeWhateverSchemeItCarries() {
        let wellFormed = [
            "wss://relay.example.org",
            "wss://relay.example.org/spool/v1?k=Ab-_c=d",
            "ws://10.0.2.2:9470/spool/v1",
            "WSS://Relay.Example.ORG:8443/spool/v1",
            "wss://[::1]:9470/spool/v1",
            "wss://relay_1.example.org?k=t",
            "wss://255.255.255.255/spool/v1",
            "wss://0x10.example.org/spool/v1",
            "wss://relay.example.123/spool/v1",
            // An `@` past the authority names nothing: the row reads evil.example, which is what is dialled.
            "wss://evil.example/spool/v1?x=a@b",
        ]
        for url in wellFormed {
            #expect(SpoolURL.isWellFormed(url), "\(url)")
        }
        let malformed = [
            "wss://",
            "wss://u@relay.example.org/spool/v1",
            "wss://relay.example.org\\x/spool/v1",
            "wss://relay.example.org/spool\\v1",
            "wss://relay.example.org/spool/v1#f",
            "wss://rel%61y.example.org/spool/v1",
            "wss://r\u{E9}lay.example.org/spool/v1",
            "wss://relay.example.org/spool/v1?k=\u{E9}",
            "wss://relay.example.org /spool/v1",
            "wss://.relay.example.org/spool/v1",
            "wss://[fe80::1%25wlan0]/spool/v1",
            "wss://relay.example.org:99999/spool/v1",
            // Numbers the resolver reads as another address than the text: octal, one part, hex, too few parts.
            "wss://010.0.0.010/spool/v1",
            "wss://3232235777/spool/v1",
            "wss://0x7f.1/spool/v1",
            "wss://10.1/spool/v1",
            "wss://256.1.1.1/spool/v1",
            "wss://1.2.3.4.5/spool/v1",
            // This port's own edges of the same rule: an empty or doubled label, a dot before the port, a bare `:`.
            "wss://relay..example.org/spool/v1",
            "wss://relay.example.org./spool/v1",
            "wss://relay.example.org.:443/spool/v1",
            "wss://relay.example.org:/spool/v1",
            "wss://relay.example.org:0443/spool/v1",
            "wss://[]/spool/v1",
        ]
        for url in malformed {
            #expect(!SpoolURL.isWellFormed(url), "\(url)")
            // The dialer's rule takes the shape with the scheme, so a debug build is no more permissive about it.
            #expect(!SpoolURL.isAcceptable(url, allowCleartext: true), "\(url)")
        }
    }

    /// knit-next's `the host row and the ticket host are the host the socket dials` (`SpoolUrlTest.kt:134`, its host half;
    /// tickets are not ported): the authority ends at `/`, `\`, `?` or `#`, and the host is what follows its last `@`.
    @Test func theHostRowIsTheHostTheSocketDials() {
        #expect(SpoolURL.host("wss://public-1.spool.getknit.app@evil.example/spool/v1") == "evil.example")
        #expect(SpoolURL.host("wss://evil.example\\@public-1.spool.getknit.app/spool/v1") == "evil.example")
        #expect(SpoolURL.host("wss://evil.example:443#@public-1.spool.getknit.app/spool/v1") == "evil.example:443")
        #expect(SpoolURL.host("wss://relay.example.org:9470/spool/v1?k=secret-token") == "relay.example.org:9470")
        #expect(SpoolURL.host("wss://[::1]:9470/spool/v1") == "[::1]:9470")
    }

    /// A plain URL's shown host is its dialled host (P1's security review): printable ASCII, no user info, no backslash.
    @Test func aPlainURLShowsTheHostItDials() {
        for plain in [SpoolURL.house, "wss://relay.example.org:9470/spool/v1?k=a@b", "ws://10.0.0.5/spool/v1#x@y"] {
            #expect(SpoolURL.isPlain(plain), "\(plain)")
        }
        for spoof in [
            "wss://relay.example@other.example/spool/v1",
            "wss://relay.example\\@other.example/spool/v1",
            "wss://other.example\\relay.example/spool/v1",
            "wss://relay.example.org /spool/v1",
            "wss://\u{202E}gro.elpmaxe/spool/v1",
            "wss://r\u{0435}lay.example/spool/v1",
            "wss://relay.example.org/spool/v1\u{7F}",
        ] {
            #expect(!SpoolURL.isPlain(spoof), "\(spoof)")
        }
    }
}
