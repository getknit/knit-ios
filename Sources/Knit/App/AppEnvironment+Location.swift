#if os(iOS)
    import KnitAppCore
    import KnitMesh

    extension AppEnvironment {
        /// Sending a location, a debug build's alone until a Pixel trial and the maintainer's approval (ADR 2026-11.6rgb, P3).
        /// A release build has none: no ⋯ menu, no tile, no grant asked for and no position read, and its Info.plist has no
        /// location key. Under `-demoLocation` the composer reads ``DemoLocation``'s fixed point instead of the phone's, and a
        /// demo offers it only then (``Parts/sendsLocation``).
        static func locationSharing(log: any KnitLog, demo: Bool) -> LocationSharing? {
            #if DEBUG
                // `scripts/check.sh release` fails when a release build holds this line: it would mean sending a location ships.
                log.log(.info, "location sharing is on in this debug build")
                let clock = SystemClock()
                let now: @Sendable () -> Int64 = { clock.monotonicMilliseconds() }
                // The composer's state names and CoreLocation's error codes: never a position.
                let note: @Sendable (String) -> Void = { log.log(.info, $0) }
                return LocationSharing(
                    source: { demo ? DemoLocation() as any LocationSource : DeviceLocation(now: now, log: note) },
                    now: now,
                    log: note
                )
            #else
                return nil
            #endif
        }
    }
#endif
