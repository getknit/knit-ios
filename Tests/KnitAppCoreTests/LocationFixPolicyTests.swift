import KnitWire
import Testing

@testable import KnitAppCore

/// The rules the staged location refines by, ported case for case from knit-next's `LocationFixPolicyTest.kt` (ADR
/// 2026-11.6rgb, P3), and the message form a reading takes.
@Suite struct LocationFixPolicyTests {
    private func fix(_ accuracy: Double?, at: Int64) -> LocationFix {
        LocationFix(latitude: 1, longitude: 2, accuracyMetres: accuracy, takenAt: at, elapsed: at)
    }

    @Test func theFirstReadingIsKeptWhateverItIs() {
        let first = fix(nil, at: 0)
        #expect(LocationFixPolicy.better(nil, first) == first)
    }

    @Test func withinOneMomentTheTighterRadiusWinsAndAKnownRadiusBeatsNone() {
        let wide = fix(40, at: 1000)
        let tight = fix(6, at: 2000)
        #expect(LocationFixPolicy.better(wide, tight) == tight)
        #expect(LocationFixPolicy.better(tight, fix(30, at: 3000)) == tight, "a wider newcomer is no improvement")
        #expect(LocationFixPolicy.better(fix(nil, at: 1500), tight) == tight)
        #expect(LocationFixPolicy.better(tight, fix(nil, at: 2500)) == tight)
        let same = fix(6, at: 2500)
        #expect(LocationFixPolicy.better(tight, same) == same, "a tie goes to the newer reading")
    }

    @Test func aClearlyNewerReadingWinsOnAgeAloneAndAClearlyOlderOneLoses() {
        let tightButOld = fix(3, at: 0)
        let looseButNow = fix(25, at: LocationFixPolicy.staleAfter + 1)
        #expect(LocationFixPolicy.better(tightButOld, looseButNow) == looseButNow)
        #expect(
            LocationFixPolicy.better(looseButNow, tightButOld) == looseButNow,
            "a late delivery of an old reading never replaces the current one")
    }

    @Test func goodEnoughNeedsAKnownRadiusAtOrUnderTheTarget() {
        #expect(LocationFixPolicy.isGoodEnough(fix(LocationFixPolicy.goodEnoughMetres, at: 0)))
        #expect(!LocationFixPolicy.isGoodEnough(fix(LocationFixPolicy.goodEnoughMetres + 0.5, at: 0)))
        #expect(!LocationFixPolicy.isGoodEnough(fix(nil, at: 0)))
    }

    @Test func aCachedReadingIsUsableOnlyWhileFresh() {
        let cached = fix(10, at: 10_000)
        #expect(LocationFixPolicy.usableLastKnown(cached, now: 10_000 + LocationFixPolicy.maxLastKnownAge) == cached)
        #expect(LocationFixPolicy.usableLastKnown(cached, now: 10_000 + LocationFixPolicy.maxLastKnownAge + 1) == nil)
        #expect(LocationFixPolicy.usableLastKnown(cached, now: 9000) == nil, "a reading from the future is a clock fault")
        #expect(LocationFixPolicy.usableLastKnown(nil, now: 0) == nil)
    }

    @Test func theMessageFormRoundsTheRadiusUp() {
        #expect(fix(12.2, at: 0).point == GeoPoint(latitude: 1, longitude: 2, accuracyMetres: 13))
        #expect(fix(0.1, at: 0).point == GeoPoint(latitude: 1, longitude: 2, accuracyMetres: 1))
        #expect(fix(nil, at: 0).point == GeoPoint(latitude: 1, longitude: 2, accuracyMetres: nil))
    }

    /// A radius past Kotlin's `Int` saturates there, as `Double.toInt()` does, where Swift's `Int(_:)` would trap; one that
    /// is not a number states none.
    @Test func aRadiusPastIntSaturatesAndNoNumberStatesNone() {
        #expect(fix(1e300, at: 0).point.accuracyMetres == Int(Int32.max))
        #expect(fix(.infinity, at: 0).point.accuracyMetres == Int(Int32.max))
        #expect(fix(.nan, at: 0).point.accuracyMetres == nil)
    }

    /// A reading prints no coordinates, so a log line or a crash text that interpolates one leaks no place.
    @Test func aReadingPrintsNoCoordinates() {
        let reading = LocationFix(latitude: 37.421998, longitude: -122.084, accuracyMetres: 12, takenAt: 0, elapsed: 0)
        var dumped = ""
        dump(reading, to: &dumped)
        for text in ["\(reading)", String(reflecting: reading), dumped] {
            #expect(!text.contains("37.4") && !text.contains("122.0"), "\(text)")
        }
    }
}
