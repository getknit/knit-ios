#if os(iOS)
    import KnitAppCore
    import UIKit

    // How the environment hears the scene's phases, apart from the class only to keep its file inside the lint's length.
    extension AppEnvironment {
        /// The scene moved to `phase`: the stream tells the links whether Knit is in the background, and the spool runs, drains
        /// and pauses as ``SpoolLifecycle`` says. Control Center or an alert over Knit is neither background nor front: Knit is
        /// still on screen, Android still finds it, and the relays keep their sockets. A return to the front first tries the
        /// relays' owed reads and deletes again. Going to the background takes a background task that ends once the spool has
        /// settled: drained until quiet or its time is up (ADR 2026-11.adrq, G3a), its stop set and its sockets' closes
        /// issued before iOS suspends Knit. If iOS runs the task out first, the spool pauses at once. In the live launch of a
        /// build that carries relays, going asks for iOS's next background refresh while the relays' gate is open, and
        /// withdraws the ask while it is closed. Going posts `-demoNotification`'s notification.
        func scene(_ phase: AppPhase) {
            let background = phase == .background
            if phase == .active {
                relays?.becameActive()
            }
            if background, relays != nil {
                let phases = phases
                let task = PauseTask.begin { phases.send(.backgroundExpired) }
                phases.send(.scene(phase)) { Task { @MainActor in task.end() } }
            } else {
                phases.send(.scene(phase))
            }
            #if KNIT_RELAYS
                if background, let relays, let refreshScheduler {
                    if relays.spoolEnabled {
                        refreshScheduler.schedule()
                    } else {
                        refreshScheduler.cancel()
                    }
                }
            #endif
            if background, let model {
                Task { await model.release() }
            }
            if let textModel {
                Task { await textModel.setInBackground(background) }
            }
            if background, let demoNotification {
                let alerts = notifier
                Task { await alerts.post(demoNotification) }
            }
        }

        /// Lets the filter's models go: memory runs low. The next photo or message screened loads its model again.
        func releaseModel() {
            if let model {
                Task { await model.release() }
            }
            if let textModel {
                Task { await textModel.release() }
            }
        }
    }

    /// The background task that covers the spool's drain and pause as Knit leaves the front (ADR 2026-11.adrq, P6 and G3a):
    /// taken when the scene goes to the background and ended once the spool has settled, so its sends are out or its time is
    /// up, the miner's stop is set and every socket's close is issued before iOS suspends Knit.
    @MainActor
    internal final class PauseTask {
        private var identifier = UIBackgroundTaskIdentifier.invalid

        /// A task begun now, which ends itself if iOS runs it out, after `expired`: the drain's pause, sent into the stream.
        /// iOS wants the task ended at once there, so the pause may still be on its way when Knit is suspended; the plane's own
        /// deadline then decides at its next entry. The expiration handler holds the task strongly, so the task lives until it
        /// is ended, whichever comes first; UIKit lets the handler go when the task ends.
        static func begin(expired: @escaping @MainActor () -> Void) -> PauseTask {
            let task = PauseTask()
            task.identifier = UIApplication.shared.beginBackgroundTask(withName: "spool pause") {
                expired()
                task.end()
            }
            return task
        }

        /// Ends the task, once.
        func end() {
            guard identifier != .invalid else {
                return
            }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }
#endif
