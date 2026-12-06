#if os(iOS)
    // A background refresh for Internet relays is a debug build's alone until the maintainer approves the plane (ADR
    // 2026-11.adrq, G3a): the Debug build's Info.plist alone lists its identifier and the `fetch` mode, and
    // `scripts/check.sh release` fails a store build that holds this file's identifier, its marker or BackgroundTasks.
    #if DEBUG
        import BackgroundTasks
        import Foundation
        import KnitAppCore
        import KnitMesh

        /// iOS's background refresh for Internet relays (ADR 2026-11.adrq, G3a): ``RelayRefresh`` over `BGTaskScheduler`.
        @MainActor
        internal enum RelayBackgroundRefresh {
            /// The identifier the Debug build's Info.plist lists in `BGTaskSchedulerPermittedIdentifiers`. BGTaskScheduler
            /// traps when it registers one the plist lacks.
            nonisolated static let identifier = "app.getknit.knit.relays.refresh"

            /// Registers the refresh's launch handler, from the app delegate's launch, before it returns and after the launch
            /// began, so Bluetooth's restoration keeps its order. The handler runs on the main queue.
            static func register(_ launch: Launch) {
                // `scripts/check.sh release` fails when a release build holds this line: it would mean the refresh ships.
                UnifiedLog(clock: SystemClock()).log(.info, "relay refresh is on in this debug build")
                _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                    MainActor.assumeIsolated {
                        launch.refresh(PlatformRefreshTask(task), scheduler: PlatformRefreshScheduler())
                    }
                }
            }
        }

        /// A `BGTask` as ``RelayRefresh`` drives it. iOS calls the expiration handler on a queue of its own, and takes the
        /// completion from any thread.
        internal final class PlatformRefreshTask: RefreshTask, @unchecked Sendable {
            private let task: BGTask

            init(_ task: BGTask) {
                self.task = task
            }

            func onExpiry(_ handler: @escaping @Sendable () -> Void) {
                task.expirationHandler = handler
            }

            func complete(success: Bool) {
                task.setTaskCompleted(success: success)
                // The handler holds this wrapper, which holds the task: letting it go ends the cycle.
                task.expirationHandler = nil
            }
        }

        /// The ask for the next refresh, as `BGTaskScheduler` keeps it: one pending request per identifier, a new one in its
        /// place.
        internal struct PlatformRefreshScheduler: RefreshScheduler {
            /// The soonest iOS may run the next refresh, 15 minutes, in seconds; iOS runs it later still when it chooses.
            static let interval: TimeInterval = 900

            func schedule() {
                let request = BGAppRefreshTaskRequest(identifier: RelayBackgroundRefresh.identifier)
                request.earliestBeginDate = Date(timeIntervalSinceNow: Self.interval)
                do {
                    try BGTaskScheduler.shared.submit(request)
                } catch {
                    // Background App Refresh off, or too many asks pending: the code alone, which names nothing of the user.
                    let code = (error as NSError).code
                    UnifiedLog(clock: SystemClock()).log(.warning, "relay refresh ask refused (code \(code))")
                }
            }

            func cancel() {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: RelayBackgroundRefresh.identifier)
            }
        }
    #endif
#endif
