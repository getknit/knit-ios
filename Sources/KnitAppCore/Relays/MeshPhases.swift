public import KnitMesh
public import KnitWire

/// What ``MeshPhases`` tells: the live app's ``Mesh``, the demo's stand-in, or a test's.
public protocol PhaseTarget: AnyObject, Sendable {
    /// Whether Knit is in the background, where the links seek peers (ADR 2026-10.mueg).
    func setInBackground(_ background: Bool) async
    /// Ends every relay's session and dials none until ``resumeSpool()``.
    func pauseSpool() async
    /// Dials every relay again; a drain or a window becomes a full run.
    func resumeSpool() async
    /// Keeps the open sessions until the plane is quiet or `milliseconds` pass, then pauses, dialling nothing new (ADR
    /// 2026-11.adrq, G3a).
    func pauseSpoolWhenQuiet(within milliseconds: Int64) async
    /// From a paused or draining plane: dials each relay once and pauses when quiet or once `milliseconds` pass (G3a).
    func resumeSpoolWindow(for milliseconds: Int64) async
    /// Returns once the plane is paused, or once a full run has replaced its drain or window; at once if neither is armed.
    func spoolSettled() async
    /// Carries the relay at `url` under `handle`; answers whether it took it.
    @discardableResult
    func addSpoolRelay(_ handle: SpoolRelayHandle, url: AcceptedSpoolURL) async -> Bool
    /// Drops the relay `handle`.
    func removeSpoolRelay(_ handle: SpoolRelayHandle) async
    /// Where each relay stands, by handle and counts alone.
    func relayStatus() async -> RelayMeshStatus
}

/// The spool plane as the relay settings show it: whether it is paused, and each relay's connection by handle.
public struct RelayMeshStatus: Sendable, Equatable {
    /// One relay's connection.
    public struct Relay: Sendable, Equatable {
        /// `idle`, `dialing` or `open`.
        public let state: String
        /// Unreached sessions in a row.
        public let failures: Int

        /// A relay `state` after `failures` failures.
        public init(state: String, failures: Int) {
            self.state = state
            self.failures = failures
        }
    }

    /// Whether the plane is paused.
    public let paused: Bool
    /// Each relay the plane carries, by handle number.
    public let relays: [Int: Relay]

    /// A status.
    public init(paused: Bool, relays: [Int: Relay]) {
        self.paused = paused
        self.relays = relays
    }
}

extension Mesh: PhaseTarget {
    /// The plane's ``SpoolStatus`` with its counts left out: the settings show a word per relay, never a number.
    public func relayStatus() -> RelayMeshStatus {
        let status = spoolStatus
        let relays = status.relays.map { ($0.handle, RelayMeshStatus.Relay(state: $0.state, failures: $0.failures)) }
        // The plane keys its relays by handle, so each handle comes once.
        return RelayMeshStatus(paused: status.paused, relays: Dictionary(uniqueKeysWithValues: relays))
    }
}

/// The one serial stream into a mesh from the app (ADR 2026-11.adrq, P6 and G3a): the scene's phases, the gate, a background
/// refresh's start and end, and the relays the settings add and drop, applied in the order they were sent by one task, so a
/// quick toggle never overtakes the one before it and nothing reaches the mesh from a fresh task per change.
/// ``SpoolLifecycle`` decides when the spool runs, drains, opens a window and pauses; the links hear every phase.
public final class MeshPhases: Sendable {
    /// One input as sent, with the window it caps and what runs once it is done.
    private struct Sent: Sendable {
        let input: SpoolLifecycle.Input
        let window: Int64?
        let done: (@Sendable () -> Void)?
    }

    /// How long a drain may keep the sessions as Knit leaves the front: under the roughly 30 s iOS grants a background task.
    public static let drainMilliseconds: Int64 = 20_000
    /// How long a background refresh's window may run: under the roughly 30 s iOS grants one, with room to notify after it.
    public static let windowMilliseconds: Int64 = 25_000

    /// The mesh it tells.
    public let target: any PhaseTarget
    private let continuation: AsyncStream<Sent>.Continuation

    /// A stream into `target`, its task running from now on; a test may shorten the drain and the window.
    public init(
        target: any PhaseTarget,
        drainMilliseconds: Int64 = MeshPhases.drainMilliseconds,
        windowMilliseconds: Int64 = MeshPhases.windowMilliseconds
    ) {
        self.target = target
        let (stream, sink) = AsyncStream<Sent>.makeStream()
        continuation = sink
        Task {
            var lifecycle = SpoolLifecycle()
            for await sent in stream {
                var bounded = false
                for step in lifecycle.apply(sent.input) {
                    bounded = bounded || step == .drain || step == .resumeWindow
                    let window = min(windowMilliseconds, sent.window ?? windowMilliseconds)
                    await Self.perform(step, on: target, drain: drainMilliseconds, window: window)
                }
                guard bounded, let done = sent.done else {
                    sent.done?()
                    continue
                }
                // A drain or a window ends on the plane's own time: its `done` waits beside the stream, never in it, so a return
                // to the front behind it is applied at once and ends the wait.
                Task {
                    await target.spoolSettled()
                    done()
                }
            }
        }
    }

    /// Sends `input`; `done` runs once the mesh has done all it asked, a pause's closes issued among them, and for an input that
    /// began a drain or a window once the plane has settled, paused or running in full again. It runs at once when the stream has
    /// ended and nothing will reach the mesh, so a background task waiting on it is never held to its expiry. A `window`, in
    /// milliseconds, shortens a window this input opens below ``windowMilliseconds``: what a refresh's budget leaves.
    @preconcurrency
    public func send(_ input: SpoolLifecycle.Input, window: Int64? = nil, done: (@Sendable () -> Void)? = nil) {
        if case .terminated = continuation.yield(Sent(input: input, window: window, done: done)) {
            done?()
        }
    }

    /// Ends the stream: what the sample chats do as they close. Nothing sent after reaches the mesh.
    public func finish() {
        continuation.finish()
    }

    /// Ends the stream once nothing can send into it: what was sent still reaches the mesh, and the task then ends,
    /// so it never waits on a stream no one holds, keeping the mesh it tells alive.
    deinit {
        continuation.finish()
    }

    private static func perform(_ step: SpoolLifecycle.Step, on target: any PhaseTarget, drain: Int64, window: Int64) async {
        switch step {
        case .background(let background):
            await target.setInBackground(background)
        case .pause:
            await target.pauseSpool()
        case .resume:
            await target.resumeSpool()
        case .drain:
            await target.pauseSpoolWhenQuiet(within: drain)
        case .resumeWindow:
            await target.resumeSpoolWindow(for: window)
        case .add(let handle, let url):
            await target.addSpoolRelay(handle, url: url)
        case .remove(let handle):
            await target.removeSpoolRelay(handle)
        }
    }
}
