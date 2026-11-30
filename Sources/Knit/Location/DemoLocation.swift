#if os(iOS) && DEBUG
    import KnitAppCore
    import KnitMesh

    /// What `-demoLocation` reads in place of the phone's position (ADR 2026-11.6rgb, P3): Android's public demo point, good
    /// to 5 m, so the composer's window closes at once on a ready tile. The Simulator's own location would need a GPX file a
    /// UI test cannot hand it, and the lab's position must never be the one a test sends.
    @MainActor
    internal final class DemoLocation: LocationSource {
        /// Android's demo point (`GeoUriTest.kt`), and a radius under ``LocationFixPolicy/goodEnoughMetres``.
        private static let latitude = 37.421998
        private static let longitude = -122.084
        private static let accuracyMetres = 5.0
        private let clock = SystemClock()

        var access: LocationAccess { .allowed(.fine) }

        // swiftlint:disable:next async_without_await - the source's requirement is async; this one is always allowed
        func requestAccess() async -> LocationAccess {
            access
        }

        // swiftlint:disable:next async_without_await - the source's requirement is async; this one is always on
        func servicesEnabled() async -> Bool {
            true
        }

        func lastKnown() -> LocationFix? {
            nil
        }

        func readings() -> AsyncStream<LocationFix> {
            let reading = LocationFix(
                latitude: Self.latitude,
                longitude: Self.longitude,
                accuracyMetres: Self.accuracyMetres,
                takenAt: clock.wallMilliseconds(),
                elapsed: clock.monotonicMilliseconds()
            )
            return AsyncStream { continuation in
                continuation.yield(reading)
                continuation.finish()
            }
        }
    }
#endif
