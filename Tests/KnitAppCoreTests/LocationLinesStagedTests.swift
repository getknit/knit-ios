import Testing

@testable import KnitAppCore

/// What the composer's staged location says in each state (`StagedLocationTile`, ADR 2026-11.6rgb, P3).
@Suite struct LocationLinesStagedTests {
    private func staged(_ status: StagedLocation.Status, accuracy: Double? = 12, precision: LocationPrecision? = .fine) -> StagedLocation {
        let found = status == .refining || status == .ready
        let fix = LocationFix(latitude: 37.421998, longitude: -122.084, accuracyMetres: accuracy, takenAt: 0, elapsed: 0)
        return StagedLocation(fix: found ? fix : nil, status: status, precision: precision)
    }

    private let time: (Int64) -> String = { _ in "14:05" }

    @Test func eachStateSaysWhatItIsDoing() {
        #expect(LocationLines.detail(of: staged(.acquiring), time: time) == "Finding your location…")
        #expect(LocationLines.detail(of: staged(.failed), time: time).hasPrefix("Couldn't find your location"))
        #expect(LocationLines.detail(of: staged(.servicesOff, precision: nil), time: time).hasPrefix("Location Services are off"))
        #expect(LocationLines.detail(of: staged(.refining), time: time) == "Accurate to 12 m")
        #expect(LocationLines.detail(of: staged(.ready, accuracy: 1260), time: time) == "Accurate to 1.3 km, as of 14:05")
        #expect(LocationLines.detail(of: staged(.ready, accuracy: nil), time: time) == "Location, as of 14:05")
    }

    @Test func anApproximateGrantSaysSoAndHowToSharpenIt() {
        let rough = staged(.ready, accuracy: 2000, precision: .coarse)
        #expect(LocationLines.detail(of: rough, time: time) == "Approximate, to about 2.0 km, as of 14:05")
        #expect(LocationLines.preciseHint(of: rough) != nil)
        #expect(LocationLines.preciseHint(of: staged(.ready)) == nil, "a precise grant needs no hint")
        #expect(LocationLines.preciseHint(of: staged(.acquiring, precision: .coarse)) == nil, "nor does a tile with no reading")
    }

    @Test func voiceOverReadsItInOneSentence() {
        let line = LocationLines.description(of: staged(.ready), scope: Copy.Location.scopeChat, time: time)
        #expect(line == "Your location: 37.421998, -122.084000, Accurate to 12 m, as of 14:05, Sent only to this chat")
    }
}
