import KnitAppCore
import Testing

extension CopyCatalogTests {
    /// The words of a request from someone who added us (ADR 2026-11.a25p), apart so the suite stays under the lint's
    /// length.
    static var addedYouStrings: [String] {
        [
            Copy.Requests.add,
            Copy.Requests.addBack("Sam"),
            Copy.Requests.addedYou,
            Copy.Requests.dismiss,
            Copy.Chat.addedYouTitle("Sam"),
            Copy.Chat.addedYouBody,
            Copy.Chat.add,
        ]
    }

    @Test func aRequestFromSomeoneWhoAddedUsNamesThemAndOffersAdd() {
        #expect(Copy.Chat.addedYouTitle("Sam") == "Sam added you")
        #expect(Copy.Requests.add == "Add")
        #expect(Copy.Requests.addBack("Sam") == "Add Sam back")
        #expect(Copy.Chat.add == Copy.Requests.add)
    }
}
