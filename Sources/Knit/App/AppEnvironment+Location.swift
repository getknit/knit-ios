#if os(iOS)
    import KnitAppCore
    import KnitMesh

    extension AppEnvironment {
        /// Sending a location, in every build since the maintainer approved it for the store (ADR 2026-11.6rgb, ADR
        /// 2026-11.j45a), the sample chats included. The composer reads the phone's position through ``DeviceLocation``, only
        /// while Send Your Location listens and never in the background. Under `-demoLocation`, which only a debug build
        /// reads, it reads ``DemoLocation``'s fixed point instead, and a demo offers it only then (``Parts/sendsLocation``).
        static func locationSharing(log: any KnitLog, demo: Bool) -> LocationSharing? {
            let clock = SystemClock()
            let now: @Sendable () -> Int64 = { clock.monotonicMilliseconds() }
            // The composer's state names and CoreLocation's error codes: never a position.
            let note: @Sendable (String) -> Void = { log.log(.info, $0) }
            return LocationSharing(
                source: { source(demo: demo, now: now, log: note) },
                now: now,
                log: note
            )
        }

        /// The phone's position, or the demo's fixed point under `-demoLocation` in a debug build.
        private static func source(
            demo: Bool, now: @escaping @Sendable () -> Int64, log: @escaping @Sendable (String) -> Void
        ) -> any LocationSource {
            #if DEBUG
                if demo {
                    return DemoLocation()
                }
            #endif
            return DeviceLocation(now: now, log: log)
        }
    }
#endif
