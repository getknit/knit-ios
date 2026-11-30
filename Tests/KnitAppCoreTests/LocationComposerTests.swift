import KnitSync
import KnitWire
import Testing

@testable import KnitAppCore

/// The composer's staged location (ADR 2026-11.6rgb, P3), after knit-next's `ChatViewModelTest` location cases: the
/// disclosure, the grant, the window, and the one rule that nothing listens outside it.
@MainActor
@Suite struct LocationComposerTests {
    private typealias Rig = LocationRig

    /// Opens a window on `composer` and waits for its listener.
    private func started(_ composer: LocationComposer, _ rig: Rig) async {
        let before = rig.source.subscriptions
        await composer.start()
        await eventually { rig.source.subscriptions > before }
    }

    // MARK: The disclosure and the grant

    @Test func theFirstUseRaisesTheDisclosureAndContinueGoesOnToTheGrant() async {
        let rig = Rig(consented: false)
        rig.source.access = .notDetermined
        let composer = rig.composer()
        await composer.attach()
        #expect(composer.asksConsent)
        #expect(rig.source.requests == 0, "nothing is asked until the disclosure is read")
        #expect(rig.source.subscriptions == 0, "and nothing listens")
        await composer.acceptConsent()
        #expect(!composer.asksConsent)
        #expect(rig.preferences.locationConsented)
        #expect(rig.source.requests == 1, "Continue goes straight on to the grant")
        #expect(composer.staged?.status == .acquiring)
        composer.clear()
    }

    @Test func notNowAsksAgainNextTimeAndAConsentedTapSkipsIt() async {
        let rig = Rig(consented: false)
        let composer = rig.composer()
        await composer.attach()
        composer.declineConsent()
        #expect(!composer.asksConsent && !rig.preferences.locationConsented)
        #expect(rig.source.subscriptions == 0)
        rig.preferences.locationConsented = true
        await started(composer, rig)
        #expect(!composer.asksConsent)
        #expect(composer.staged?.status == .acquiring)
        composer.clear()
    }

    /// The grant is asked for once; one already given is not asked again.
    @Test func theGrantIsAskedForOnlyWhenNotAskedYet() async {
        let rig = Rig()
        let composer = rig.composer()
        await started(composer, rig)
        #expect(rig.source.requests == 0)
        composer.clear()
        rig.source.access = .notDetermined
        await started(composer, rig)
        #expect(rig.source.requests == 1)
        composer.clear()
    }

    /// A refused grant stages nothing, listens to nothing, and says so with the way to Settings; so does a refusal at the
    /// prompt.
    @Test func aRefusedGrantIsSaidWithoutListening() async {
        let rig = Rig()
        rig.source.access = .denied
        let composer = rig.composer()
        await composer.start()
        #expect(composer.refused && composer.staged == nil)
        composer.refused = false
        rig.source.access = .notDetermined
        rig.source.answer = .denied
        await composer.start()
        #expect(composer.refused && composer.staged == nil)
        #expect(rig.source.subscriptions == 0)
    }

    /// Location Services off is a state of its own, never a refusal, since iOS reads Knit's grant as refused while they are.
    @Test func locationServicesOffIsItsOwnState() async {
        let rig = Rig()
        rig.source.enabled = false
        rig.source.access = .denied
        let composer = rig.composer()
        await composer.start()
        #expect(composer.staged?.status == .servicesOff)
        #expect(!composer.refused)
        #expect(rig.source.subscriptions == 0 && rig.source.requests == 0)
    }

    // MARK: The window

    @Test func startSeedsFromTheCachedReadingThenTightensAndStopsOnceGoodEnough() async {
        let rig = Rig()
        rig.source.cached = Rig.reading(accuracy: 30, at: 500)
        let composer = rig.composer()
        await started(composer, rig)
        #expect(composer.staged?.status == .refining)
        #expect(composer.staged?.fix?.accuracyMetres == 30)
        #expect(rig.source.listeners == 1, "the composer is the one listener")
        rig.source.push(Rig.reading(accuracy: 15, at: 1500))
        await eventually { composer.staged?.fix?.accuracyMetres == 15 }
        #expect(rig.source.listeners == 1)
        rig.source.push(Rig.reading(accuracy: 5, at: 2500))
        await eventually { composer.staged?.status == .ready }
        #expect(composer.staged?.fix?.accuracyMetres == 5)
        await eventually { rig.source.listeners == 0 && rig.window.open == 0 }
        #expect(composer.staged?.point.flatMap(GeoUri.format) == "geo:37.421998,-122.084000;u=5")
    }

    /// A cached reading older than the limit, or from the future, does not seed the tile.
    @Test func aStaleCachedReadingDoesNotSeed() async {
        let rig = Rig()
        rig.source.cached = Rig.reading(accuracy: 10, at: 0)
        rig.clock.withLock { $0 = LocationFixPolicy.maxLastKnownAge + 1 }
        let composer = rig.composer()
        await started(composer, rig)
        #expect(composer.staged?.status == .acquiring && composer.staged?.fix == nil)
        composer.clear()
    }

    @Test func theWindowFreezesWhatItHasOrFailsWithNothing() async {
        let rig = Rig()
        let composer = rig.composer()
        await started(composer, rig)
        #expect(composer.staged?.status == .acquiring)
        await eventually { rig.window.open == 1 }
        let first = composer.listening
        rig.window.close()
        await first?.value
        #expect(composer.staged?.status == .failed)
        await eventually { rig.source.listeners == 0 }
        // Try Again: a fresh window, a reading, and the window closing on a ready tile.
        await composer.refresh()
        await eventually { rig.source.subscriptions == 2 }
        #expect(composer.staged?.status == .acquiring)
        rig.source.push(Rig.reading(accuracy: 20))
        await eventually { composer.staged?.status == .refining }
        await eventually { rig.window.open == 1 }
        let second = composer.listening
        rig.window.close()
        await second?.value
        #expect(composer.staged?.status == .ready)
        #expect(composer.staged?.fix?.accuracyMetres == 20)
        await eventually { rig.source.listeners == 0 }
    }

    @Test func noProviderAtAllFailsWithoutWaitingOutTheWindow() async {
        let rig = Rig()
        rig.source.noProvider = true
        let composer = rig.composer()
        await composer.start()
        await eventually { composer.staged?.status == .failed }
        #expect(rig.source.listeners == 0)
        await eventually { rig.window.open == 0 }
    }

    @Test func anApproximateGrantIsStagedAndSaysSo() async {
        let rig = Rig()
        rig.source.access = .allowed(.coarse)
        let composer = rig.composer()
        await started(composer, rig)
        rig.source.push(Rig.reading(accuracy: 2000, coarse: true))
        await eventually { composer.staged?.fix != nil }
        #expect(composer.staged?.precision == .coarse)
        #expect(composer.staged?.point.flatMap(GeoUri.format) == "geo:37.421998,-122.084000;u=2000")
        composer.clear()
    }

    // MARK: Leaving and coming back

    @Test func clearingStopsListeningAndLeavingFreezesUntilItComesBack() async {
        let rig = Rig()
        let composer = rig.composer()
        await composer.resume()
        #expect(rig.source.subscriptions == 0, "a composer with nothing staged never starts listening on its own")
        await started(composer, rig)
        rig.source.push(Rig.reading(accuracy: 25))
        await eventually { composer.staged?.fix != nil }
        composer.pause()
        await eventually { rig.source.listeners == 0 }
        #expect(composer.staged?.status == .ready, "what it had is frozen")
        #expect(composer.staged?.fix?.accuracyMetres == 25)
        await composer.resume()
        await eventually { rig.source.listeners == 1 }
        #expect(rig.source.subscriptions == 2, "coming back opens a fresh window on the tile that was cut short")
        composer.clear()
        #expect(composer.staged == nil)
        await eventually { rig.source.listeners == 0 && rig.window.open == 0 }
        composer.pause()
        await composer.resume()
        #expect(rig.source.subscriptions == 2, "a cleared tile does not come back")
    }

    /// A ready tile that is left and comes back stays as it was: only a window the leave cut short opens again.
    @Test func aReadyTileStaysReadyAcrossALeave() async {
        let rig = Rig()
        let composer = rig.composer()
        await started(composer, rig)
        rig.source.push(Rig.reading(accuracy: 4))
        await eventually { composer.staged?.status == .ready && rig.source.listeners == 0 }
        composer.pause()
        await composer.resume()
        #expect(rig.source.subscriptions == 1)
        #expect(composer.staged?.status == .ready)
    }

    /// A tile waiting for Location Services looks again on the way back from Settings, which Android misses.
    @Test func aTileWaitingForLocationServicesLooksAgainOnReturn() async {
        let rig = Rig()
        rig.source.enabled = false
        let composer = rig.composer()
        await composer.start()
        #expect(composer.staged?.status == .servicesOff)
        rig.source.enabled = true
        await composer.resume()
        await eventually { rig.source.listeners == 1 }
        #expect(composer.staged?.status == .acquiring)
        composer.clear()
    }

    // MARK: What it notes

    /// The composer notes its states by name and never a position, through a whole stage.
    @Test func itNotesStatesAndNeverAPosition() async {
        let rig = Rig()
        rig.source.cached = Rig.reading(accuracy: 30, at: 900)
        let composer = rig.composer()
        await started(composer, rig)
        rig.source.push(Rig.reading(accuracy: 3))
        await eventually { composer.staged?.status == .ready }
        composer.clear()
        let lines = rig.lines.withLock(\.self)
        #expect(lines == ["location: acquiring", "location: ready"])
        #expect(!lines.joined().contains("37") && !lines.joined().contains("122"))
    }
}
