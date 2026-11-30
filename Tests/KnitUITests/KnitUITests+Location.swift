// XCUITest has no Swift Testing form, and Nimble is no dependency of ours: XCTest's own assertions are the only ones.
// swiftlint:disable prefer_nimble

import XCTest

// MARK: Shared locations

// The location walk (ADR 2026-11.6rgb), apart from the rest only to keep the class under SwiftLint's body and file lengths.
extension KnitUITests {
    /// The location scene's room: Sam's post draws a card in its token's place, with "@Priya" lit before it and the link
    /// hidden in the token's query nowhere on screen; Priya's location alone draws a card and no words. The chat list
    /// names the newest as a location. The room is audited with both cards on screen.
    func testASharedLocationDrawsAsACard() throws {
        let app = launch("-demoScene", "location")
        let room = try app.reveal(AccessibilityID.chatRow("nearby"))
        XCTAssert(room.label.contains("📍 Location"), "the list printed the location: \(room.label)")
        room.tap()
        try app.appear(AccessibilityID.chatThread)
        let sams = try app.reveal(AccessibilityID.chatMessage("location-2"))
        XCTAssert(sams.label.contains("@Priya meet us here"), "Sam's words: \(sams.label)")
        let priyas = try app.reveal(AccessibilityID.chatMessage("location-3"))
        let cards = app.buttons.matching(identifier: AccessibilityID.chatLocationCard)
        let labels = (0..<cards.count).map { cards.element(boundBy: $0).label }
        XCTAssertEqual(
            Set(labels), ["Location: 37.421998, -122.084000, Accurate to 12 m", "Location: 37.426900, -122.080300"], "the cards")
        for row in [sams, priyas] {
            XCTAssertFalse(row.label.contains("geo:"), "a token showed: \(row.label)")
            XCTAssertFalse(row.label.contains("example.com"), "the query's link showed: \(row.label)")
        }
        XCTAssertFalse(
            app.links.matching(NSPredicate(format: "label CONTAINS 'example.com'")).firstMatch.exists, "a link came from the token")
        audit(app, screen: AccessibilityID.chatThread)
        app.terminate()
    }
}

// swiftlint:enable prefer_nimble
