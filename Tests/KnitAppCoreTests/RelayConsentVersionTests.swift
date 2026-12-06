import Testing

@testable import KnitAppCore

/// The consent sheet's words moved to version 2 when relays began connecting while Knit is closed (ADR 2026-11.adrq, G3a): a
/// consent given to version 1's, which said relays ran only while Knit was open, opens nothing, and the switch asks again.
@Suite struct RelayConsentVersionTests {
    @Test func aConsentToTheFirstWordsIsVoidUnderTheSecond() {
        var book = RelayBook()
        book.switchOn = true
        book.consent = RelayConsent(version: 1, nonce: "n")
        #expect(RelayBook.consentVersion == 2)
        #expect(!book.consented(given: "n"))
        book.consent = RelayConsent(version: 2, nonce: "n")
        #expect(book.consented(given: "n"))
    }
}
