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
        ] + sendingStrings
    }

    /// Sending one (ADR 2026-11.6rgb, P3): the menu, the composer's location, its alerts and the disclosure.
    private static var sendingStrings: [String] {
        [
            Copy.System.locationUsage,
            Copy.Location.more,
            Copy.Location.send,
            Copy.Location.finding,
            Copy.Location.approximate("2.0 km"),
            Copy.Location.preciseHint,
            Copy.Location.asOf("Accurate to 12 m", "14:05"),
            Copy.Location.failed,
            Copy.Location.tryAgain,
            Copy.Location.refresh,
            Copy.Location.servicesOff,
            Copy.Location.scopeChat,
            Copy.Location.scopeRoom,
            Copy.Location.remove,
            Copy.Location.staged("37.421998, -122.084000, Accurate to 12 m"),
            Copy.Location.notReadyTitle,
            Copy.Location.notReadyBody,
            Copy.Location.refusedTitle,
            Copy.Location.refusedBody,
            Copy.LocationConsent.title,
            Copy.LocationConsent.whatTitle,
            Copy.LocationConsent.whatBody,
            Copy.LocationConsent.whenTitle,
            Copy.LocationConsent.whenBody,
            Copy.LocationConsent.scopeChat,
            Copy.LocationConsent.scopeRoom,
            Copy.LocationConsent.accept,
            Copy.LocationConsent.notNow,
        ]
    }

    /// The line that stands for a location is Android's own, so a quote rebuilt on either phone reads the same, and the
    /// engine's default for knit-peer and the tests is the same words.
    @Test func aLocationReadsAsAndroidsLabel() {
        #expect(Copy.Attachments.locationPreview == "📍 Location")
        #expect(Copy.Attachments.locationPreview == GeoUri.label)
    }
}
