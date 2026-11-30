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

    /// Send Your Location's first use in Nearby, on `-demoLocation`'s fixed point (ADR 2026-11.6rgb, P3): the ⋯ menu opens
    /// the disclosure, which says who in radio range sees it, and the disclosure is audited.
    func testSendYourLocationOpensWithTheDisclosure() throws {
        let app = launch("-demoScene", "location", "-demoLocation")
        try app.reveal(AccessibilityID.chatRow("nearby")).tap()
        try app.appear(AccessibilityID.chatThread)
        try app.appear(AccessibilityID.chatMore).tap()
        try app.appear(AccessibilityID.chatSendLocation).tap()
        let sheet = try app.appear(AccessibilityID.chatLocationConsent)
        let scope = NSPredicate(format: "label BEGINSWITH 'In Nearby, everyone in Bluetooth range'")
        XCTAssert(sheet.staticTexts.matching(scope).firstMatch.exists, "the room's scope")
        settle(sheet)
        audit(app, screen: AccessibilityID.chatLocationConsent)
        app.terminate()
    }

    /// Continue stages the fixed point in the composer, which says how sure it is and who sees it; Send posts it, and it
    /// draws as a card in the thread. The thread is audited with the location staged.
    func testASentLocationDrawsAsACard() throws {
        let app = launch("-demoScene", "location", "-demoLocation")
        try app.reveal(AccessibilityID.chatRow("nearby")).tap()
        try app.appear(AccessibilityID.chatThread)
        try app.appear(AccessibilityID.chatMore).tap()
        try app.appear(AccessibilityID.chatSendLocation).tap()
        try app.appear(AccessibilityID.chatLocationConsentAccept).tap()
        let staged = try app.appear(AccessibilityID.chatLocationStaged)
        let ready = NSPredicate(format: "label CONTAINS 'Accurate to 5 m, as of'")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: ready, evaluatedWith: staged)], timeout: 10), .completed, staged.label)
        XCTAssert(staged.label.contains("37.421998, -122.084000"), staged.label)
        XCTAssert(staged.label.contains("Everyone nearby will see your exact location"), staged.label)
        XCTAssertFalse(app.element(AccessibilityID.chatMore).exists, "the menu offers no second location")
        audit(app, screen: AccessibilityID.chatThread)
        try app.appear(AccessibilityID.chatSend).tap()
        let sent = "Location: 37.421998, -122.084000, Accurate to 5 m"
        let card = app.buttons.matching(identifier: AccessibilityID.chatLocationCard).matching(NSPredicate(format: "label == %@", sent))
            .firstMatch
        try card.appear("the sent location's card")
        XCTAssertFalse(app.element(AccessibilityID.chatLocationStaged).exists, "the location went with the message")
        app.terminate()
    }
}

// swiftlint:enable prefer_nimble
