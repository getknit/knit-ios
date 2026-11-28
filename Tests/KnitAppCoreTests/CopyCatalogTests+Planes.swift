import Foundation
import KnitAppCore
import Testing

extension CopyCatalogTests {
    /// The "via Internet" mark's strings (ADR 2026-11.adrq, G4), apart so the suite stays under the lint's length.
    static var planeStrings: [String] {
        [Copy.Delivery.deliveredOverInternet, Copy.Delivery.arrivedOverInternet]
    }

    /// Both are clean prose on one line, as the rest of the catalog is, and each names the Internet, the hop it marks.
    @Test func everyPlaneStringIsCleanProseOnOneLine() {
        for text in Self.planeStrings {
            #expect(!text.isEmpty)
            #expect(!text.contains("\n") && !text.contains("  ") && !text.contains(" .") && !text.contains(" ,"), "\(text)")
            #expect(text == text.trimmingCharacters(in: .whitespaces), "\(text)")
            #expect(!text.contains("%"), "a placeholder left unfilled: \(text)")
            #expect(text.contains("Internet"), "\(text)")
        }
    }
}
