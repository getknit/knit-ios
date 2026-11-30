import KnitAppCore
import KnitWire
import Testing

extension CopyCatalogTests {
    /// A shared location's strings (ADR 2026-11.6rgb), apart so the suite stays under the lint's length.
    static var locationStrings: [String] {
        [
            Copy.Attachments.locationPreview,
            Copy.Location.title,
            Copy.Location.accuracy("12 m"),
            Copy.Location.metres(12),
            Copy.Location.kilometres(1.2),
            Copy.Location.card("37.421998, -122.084000"),
            Copy.Location.openInMaps,
            Copy.Location.copyCoordinates,
            Copy.Location.pinName,
            Copy.Location.mapsFailedTitle,
            Copy.Location.mapsFailedBody,
        ]
    }

    /// The line that stands for a location is Android's own, so a quote rebuilt on either phone reads the same, and the
    /// engine's default for knit-peer and the tests is the same words.
    @Test func aLocationReadsAsAndroidsLabel() {
        #expect(Copy.Attachments.locationPreview == "📍 Location")
        #expect(Copy.Attachments.locationPreview == GeoUri.label)
    }
}
