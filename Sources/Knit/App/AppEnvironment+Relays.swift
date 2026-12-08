#if os(iOS)
    import KnitAppCore
    import KnitCrypto
    import KnitMesh
    // The spool's socket reaches only a build that carries Internet relays (`KNIT_RELAYS`, ADR 2026-11.adrq, G6b):
    // `RelayBuildGateTests` holds this import, and the factory's line below, inside `#if KNIT_RELAYS`.
    #if KNIT_RELAYS
        import KnitSpoolNet
    #endif

    #if KNIT_RELAYS
        /// The relay settings the identity replacer voids the consent of, which exist only once the environment it is
        /// composed into does.
        @MainActor
        private final class ConsentHolder {
            weak var relays: InternetRelays?
        }

        extension AppEnvironment {
            /// What opens a relay's socket in the live launch of a build that carries relays: one factory per mesh, its marker
            /// logged as it is made, which `scripts/check.sh release` looks for in a Release build.
            static func spoolSockets(log: any KnitLog) -> any SpoolSocketFactory {
                // The composition root names the socket; the loading itself stays in KnitSpoolNet.
                // swiftlint:disable:next seam_url_loading
                URLSessionSpoolSocketFactory(log: log)
            }

            /// The live environment from `parts`, dialling relays through a socket factory of its own, with the relay settings
            /// over `preferences` and the Keychain, read now: after the identity, so the preferences answer, since before the
            /// first unlock they can read back empty and must never seed the house relay again or overwrite the switch.
            /// `replace` is Diagnostics' test identities, a debug build's alone: a Release build passes `nil`, so it offers
            /// none (`RelayBuildGateTests` pins both). Replacing the identity first voids the relay consent in the kept list
            /// and deletes its nonce (``InternetRelays/forgetConsent()``), then replaces the identity: no consent outlives the
            /// identity it was given beside, whatever the Keychain's delete does, and a replacement that fails costs only a
            /// switch that asks again.
            static func liveWithRelays(
                _ parts: Parts, ratchet: Bool, preferences: any AppPreferences, replace: IdentityReplacer?
            ) -> AppEnvironment {
                let secrets = KeychainRelayStore(log: parts.log)
                let consent = ConsentHolder()
                var dialling = parts
                dialling.spoolSockets = spoolSockets(log: parts.log)
                var voiding: IdentityReplacer?
                if let replace {
                    voiding = { keys in
                        consent.relays?.forgetConsent()
                        try replace(keys)
                    }
                }
                let environment = compose(dialling, ratchet: ratchet, replace: voiding)
                environment.startRelays(preferences: preferences, secrets: secrets, log: parts.log)
                consent.relays = environment.relays
                environment.refreshScheduler = PlatformRefreshScheduler()
                return environment
            }

            /// A background refresh iOS granted (ADR 2026-11.adrq, G3a): ``RelayRefresh`` over this environment's stream, with the
            /// gate as the relay settings read it now, the content filter's model readied as it starts and let go as it ends,
            /// the window opened once the mesh runs, and the session's hand-on of what the window brought, notifications among
            /// it, before the refresh ends.
            func refreshRelays(_ task: any RefreshTask, scheduler: any RefreshScheduler) {
                let session = session
                let log = UnifiedLog(clock: SystemClock())
                RelayRefresh.run(
                    task,
                    gateOpen: relays?.spoolEnabled == true,
                    phases: phases,
                    scheduler: scheduler,
                    waits: RelayRefresh.Waits(
                        started: { [weak self] in await self?.meshStarted() ?? false },
                        handedOn: { milliseconds in
                            if await !session.handedOn(within: milliseconds) {
                                // The line names nothing of the user. What is left is handed on at the next wake.
                                log.log(.warning, "relay refresh ended before the session handed on what it brought")
                            }
                        },
                        prepare: {
                            await session.prepareScreening(holdingFor: RelayRefresh.budgetSeconds)
                        },
                        finished: {
                            await session.endScreeningHold()
                        }
                    )
                )
            }

            #if DEBUG
                /// The demo from `parts`, with relay settings in memory over ``DemoRelays``, which opens no socket, when
                /// `relays` (`-demoRelays`): a UI test walks the settings and reaches no relay. The demo is a debug build's
                /// alone, so this is too.
                static func demoWithRelays(_ parts: Parts, relays: Bool) -> AppEnvironment {
                    var demo = parts
                    demo.demoRelays = relays
                    let environment = compose(demo, ratchet: false, replace: nil) // A demo keeps no prekeys and reaches no one.
                    if relays {
                        environment.startRelays(preferences: MemoryPreferences(), secrets: MemoryRelaySecrets(), log: parts.log)
                    }
                    return environment
                }
            #endif

            /// Makes the relay settings over this environment's stream into the mesh and reads the list, which tells the mesh
            /// what to carry: the live launch's, once the identity was read, or the demo's under `-demoRelays`. It compiles only
            /// where `KNIT_RELAYS` is set, so the build carries relays.
            func startRelays(preferences: any AppPreferences, secrets: any RelaySecretStore, log: any KnitLog) {
                // `scripts/check.sh release` reads this line to learn that a Release build carries the relay settings.
                log.log(.info, "internet relays are on in this build")
                let made = InternetRelays(
                    buildCarriesRelays: true, preferences: preferences, secrets: secrets, phases: phases, log: log
                )
                made.load()
                relays = made
            }
        }
    #endif
#endif
