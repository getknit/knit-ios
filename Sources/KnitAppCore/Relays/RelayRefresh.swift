import KnitSync

/// A background refresh iOS granted, as ``RelayRefresh`` drives it: `BGAppRefreshTask` in the app, a recording in a test.
public protocol RefreshTask: AnyObject, Sendable {
    /// What runs when iOS is about to end the refresh; set once, before the run starts.
    func onExpiry(_ handler: @escaping @Sendable () -> Void)
    /// Tells iOS the refresh is over, and lets go of the expiry handler, which holds this task. Called once.
    func complete(success: Bool)
}

/// Asks iOS for the next background refresh, or withdraws the ask: `BGTaskScheduler` in the app, a recording in a test.
public protocol RefreshScheduler: Sendable {
    /// Asks for a refresh no sooner than 15 minutes from now, in place of any ask still pending.
    func schedule()
    /// Withdraws the pending ask, if any.
    func cancel()
}

/// Internet relays during a background refresh iOS grants (ADR 2026-11.adrq, G3a): the spool opens a window, dials each relay
/// once, syncs, and pauses when it is quiet or the window's time is up; the session then hands on what arrived, its
/// notifications among it, before the refresh ends. A debug build's alone, like the relays: the app's adapter, its identifier
/// and its Info.plist keys sit in a debug build only, and `scripts/check.sh release` fails a store build that holds them.
///
/// - **Only with the gate open.** A run that finds it closed withdraws the ask and ends: nothing asks again until the gate is
///   open as Knit next leaves the front. The caller judges it once the environment is running, never from a read made before
///   the first unlock.
/// - **One chain.** Each run asks for the next before it starts, so the chain survives a run iOS cuts short. When iOS runs one
///   is iOS's call: often hours apart, never after a force-quit, and never with Background App Refresh off or in Low Power Mode.
/// - **Expiry pauses at once.** iOS's expiry sends the refresh's end into the stream and ends the refresh as soon as it returns;
///   the plane's own deadline decides at its next entry, so a later wake runs no relay connection.
public enum RelayRefresh {
    /// How long the session may take to hand on what the window brought before the refresh ends, in milliseconds.
    public static let handOnMilliseconds: Int64 = 3000

    /// Runs one refresh: with the gate open, asks for the next, waits until `waits` says the mesh runs (on a cold launch
    /// iOS made for the refresh, the mesh starts after this is called, and a window on a stopped mesh does nothing), opens the
    /// window through `phases`, waits for it to settle and for the session's hand-on, then ends the refresh; with the gate closed,
    /// withdraws the ask and ends it. A mesh that never starts ends the refresh as failed, the next already asked for. Answers
    /// the task that waits for the start and opens the window, which a test awaits; `nil` with the gate closed.
    @preconcurrency
    @discardableResult
    public static func run(
        _ task: any RefreshTask,
        gateOpen: Bool,
        phases: MeshPhases,
        scheduler: any RefreshScheduler,
        waits: Waits
    ) -> Task<Void, Never>? {
        guard gateOpen else {
            scheduler.cancel()
            task.complete(success: true)
            return nil
        }
        scheduler.schedule()
        let run = Lock(Run())
        let end: @Sendable (Bool) -> Void = { success in
            if run.withLock({ $0.complete() }) {
                task.complete(success: success)
            }
        }
        // The window opens, or the expiry lands, inside the same lock: an expiry before the window means no window at all,
        // and one after it closes the window it opened, never one that opens behind it.
        task.onExpiry {
            run.withLock { state in
                state.expired = true
                phases.send(.refresh(false))
            }
            end(false)
        }
        return Task {
            guard await waits.started() else {
                end(false)
                return
            }
            run.withLock { state in
                guard !state.expired else {
                    return
                }
                phases.send(.refresh(true)) {
                    Task {
                        await waits.handedOn()
                        phases.send(.refresh(false)) { end(true) }
                    }
                }
            }
        }
    }

    /// What a refresh waits on in the app: the mesh's start before its window, and the session's hand-on of what the window
    /// brought after it.
    public struct Waits: Sendable {
        /// Waits for the mesh's first start, if one is under way, and answers whether the mesh runs.
        public let started: @Sendable () async -> Bool
        /// Waits until the session has handed on what the mesh published, notifications among it, within a bound.
        public let handedOn: @Sendable () async -> Void

        /// What a refresh waits on.
        @preconcurrency
        public init(started: @escaping @Sendable () async -> Bool, handedOn: @escaping @Sendable () async -> Void) {
            self.started = started
            self.handedOn = handedOn
        }
    }

    /// Where one refresh stands.
    private struct Run {
        /// iOS ran it out.
        var expired = false
        /// It was ended, once.
        var completed = false

        /// Marks it ended, and answers whether this was the first end.
        mutating func complete() -> Bool {
            defer { completed = true }
            return !completed
        }
    }
}
