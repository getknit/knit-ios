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
/// - **One budget.** The run takes no more than ``budget`` from the handler, under the 30 seconds iOS grants. The window
///   runs at most ``MeshPhases/windowMilliseconds`` and never into the last ``reserve`` of the budget, which the session's
///   hand-on gets, with whatever else is left. The content filter's model loads as the run starts, beside the window, since
///   a suspended Knit holds none of it and a DM the window brings is screened before its notification (2026-12-06 trial: a
///   cold load outlasted a 3 s hand-on, and the notification waited for the next wake). The run lets the model go again
///   before it ends, so Knit is suspended without it.
/// - **Expiry pauses at once.** iOS's expiry sends the refresh's end into the stream and ends the refresh as soon as it returns;
///   the plane's own deadline decides at its next entry, so a later wake runs no relay connection.
public enum RelayRefresh {
    /// How long a refresh runs at most, from its handler to its end: under the 30 seconds iOS grants one, so the end is ours
    /// rather than the expiry's. The hand-on gets what is left of it once the window settles.
    public static let budget: Duration = .seconds(budgetSeconds)
    /// ``budget`` in seconds.
    public static let budgetSeconds = 27
    /// The end of the budget a window never runs into, kept for the session's hand-on.
    public static let reserve: Duration = .seconds(reserveSeconds)
    private static let reserveSeconds = 5

    /// Runs one refresh: with the gate open, asks for the next, starts `waits`' preparation, waits until `waits` says the
    /// mesh runs (on a cold launch iOS made for the refresh, the mesh starts after this is called, and a window on a stopped
    /// mesh does nothing), opens the window through `phases`, waits for it to settle and for the session's hand-on within
    /// what is left of ``budget``, lets `waits`' preparation go, then ends the refresh; with the gate closed, withdraws the
    /// ask and ends it. A mesh that never starts ends the refresh as failed, the next already asked for. Answers the task
    /// that waits for the start and opens the window, which a test awaits; `nil` with the gate closed.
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
        let spell = Spell(task: task, phases: phases, waits: waits)
        // The window opens, or the expiry lands, inside the same lock: an expiry before the window means no window at all,
        // and one after it closes the window it opened, never one that opens behind it.
        task.onExpiry {
            spell.run.withLock { state in
                state.expired = true
                phases.send(.refresh(false))
            }
            // The expiry ends the refresh at once and waits on nothing: the release lands when Knit next runs, if not before.
            Task { await spell.letGo() }
            spell.end(false)
        }
        return Task {
            guard await waits.started() else {
                await spell.letGo()
                spell.end(false)
                return
            }
            spell.openWindow()
        }
    }

    /// One refresh from its handler on: its clock, where it stands, and the preparation it started.
    private struct Spell: Sendable {
        let task: any RefreshTask
        let phases: MeshPhases
        let waits: Waits
        let clock = ContinuousClock()
        let start: ContinuousClock.Instant
        let run = Lock(Run())
        /// Beside the start and the window, never before them: what it loads is ready by the time a DM lands.
        let preparing: Task<Void, Never>

        init(task: any RefreshTask, phases: MeshPhases, waits: Waits) {
            self.task = task
            self.phases = phases
            self.waits = waits
            start = clock.now
            preparing = Task { await waits.prepare() }
        }

        /// Ends the refresh, once.
        func end(_ success: Bool) {
            if run.withLock({ $0.complete() }) {
                task.complete(success: success)
            }
        }

        /// Lets go what the preparation readied, once it has.
        func letGo() async {
            await preparing.value
            await waits.finished()
        }

        /// What is left of the budget, less `kept`, in whole milliseconds and never below 0.
        func left(keeping kept: Duration = .zero) -> Int64 {
            Int64(max((budget - kept - (clock.now - start)) / .milliseconds(1), 0))
        }

        /// Opens the window unless the refresh expired, cut to leave the reserve; once it settles, hands on, lets the
        /// preparation go and ends the refresh, unless an expiry did first.
        func openWindow() {
            run.withLock { state in
                guard !state.expired else {
                    return
                }
                phases.send(.refresh(true), window: left(keeping: reserve)) {
                    Task {
                        await waits.handedOn(left())
                        phases.send(.refresh(false)) {
                            Task {
                                // An expiry already let it go and ended the refresh.
                                guard !run.withLock({ $0.expired }) else {
                                    return
                                }
                                await letGo()
                                end(true)
                            }
                        }
                    }
                }
            }
        }
    }

    /// What a refresh waits on in the app: the mesh's start before its window, and the session's hand-on of what the window
    /// brought after it; and what it readies beside them.
    public struct Waits: Sendable {
        /// Waits for the mesh's first start, if one is under way, and answers whether the mesh runs.
        public let started: @Sendable () async -> Bool
        /// Waits until the session has handed on what the mesh published, notifications among it, within the milliseconds
        /// it is given.
        public let handedOn: @Sendable (Int64) async -> Void
        /// Readies what the hand-on will need, the content filter's model, as the run starts; nothing waits for it.
        public let prepare: @Sendable () async -> Void
        /// Lets go what ``prepare`` readied; the run awaits it before it ends, so iOS suspends Knit without it.
        public let finished: @Sendable () async -> Void

        /// What a refresh waits on, what it readies and how it lets that go.
        @preconcurrency
        public init(
            started: @escaping @Sendable () async -> Bool,
            handedOn: @escaping @Sendable (Int64) async -> Void,
            prepare: @escaping @Sendable () async -> Void = {
                // Nothing to ready.
            },
            finished: @escaping @Sendable () async -> Void = {
                // Nothing to let go.
            }
        ) {
            self.started = started
            self.handedOn = handedOn
            self.prepare = prepare
            self.finished = finished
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
