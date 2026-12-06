import KnitMesh
import KnitSync
import Testing

@testable import KnitAppCore

/// A background refresh's run (ADR 2026-11.adrq, G3a): only with the gate open, one chain of asks, a window through the stream,
/// the session's hand-on before the end, and an expiry that pauses at once and ends the refresh once.
@Suite(.timeLimit(.minutes(1))) struct RelayRefreshTests {
    /// A refresh as iOS hands one over: what ended it, how often, and the expiry it was given.
    private final class RecordedTask: RefreshTask {
        private struct State {
            var ends: [Bool] = []
            var expiry: (@Sendable () -> Void)?
        }

        private let state = Lock(State())

        var ends: [Bool] { state.withLock { $0.ends } }

        func onExpiry(_ handler: @escaping @Sendable () -> Void) {
            state.withLock { $0.expiry = handler }
        }

        func complete(success: Bool) {
            state.withLock { state in
                state.ends.append(success)
                state.expiry = nil
            }
        }

        /// What iOS does as it runs the refresh out.
        func expire() {
            state.withLock { $0.expiry }?()
        }

        /// Whether the task still holds an expiry handler.
        var holdsExpiry: Bool { state.withLock { $0.expiry != nil } }
    }

    /// The asks for the next refresh, in order.
    private final class Scheduler: RefreshScheduler {
        enum Ask: Equatable {
            case schedule
            case cancel
        }

        private let state = Lock([Ask]())

        var asks: [Ask] { state.withLock { $0 } }

        func schedule() {
            state.withLock { $0.append(.schedule) }
        }

        func cancel() {
            state.withLock { $0.append(.cancel) }
        }
    }

    @Test func aClosedGateWithdrawsTheAskAndEndsWithNothingSent() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target)
        let task = RecordedTask()
        let scheduler = Scheduler()
        let waits = RelayRefresh.Waits {
            Issue.record("a closed gate waits for no start")
            return false
        } handedOn: {
            Issue.record("a closed gate hands nothing on")
        }
        #expect(RelayRefresh.run(task, gateOpen: false, phases: phases, scheduler: scheduler, waits: waits) == nil)
        #expect(task.ends == [true])
        #expect(scheduler.asks == [.cancel])
        await Self.flush(phases)
        #expect(target.calls.isEmpty, "no window, no pause")
    }

    @Test func anOpenGateAsksForTheNextOpensAWindowHandsOnThenPausesAndEndsOnce() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target, windowMilliseconds: 7)
        phases.send(.gate(true))
        let task = RecordedTask()
        let scheduler = Scheduler()
        let handedOn = Lock(false)
        let waits = RelayRefresh.Waits {
            true
        } handedOn: {
            handedOn.withLock { $0 = true }
        }
        RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: scheduler, waits: waits)
        #expect(scheduler.asks == [.schedule], "the next is asked for before the window opens")
        await eventually { task.ends == [true] }
        #expect(handedOn.withLock { $0 })
        #expect(target.calls == [.window(7), .pause])
        #expect(!task.holdsExpiry, "the ended task lets its handler go")
    }

    @Test func anExpiryPausesAtOnceAndEndsTheRefreshOnceAsFailed() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target)
        phases.send(.gate(true))
        let task = RecordedTask()
        let release = Lock<CheckedContinuation<Void, Never>?>(nil)
        let waiting = Lock(false)
        let waits = RelayRefresh.Waits {
            true
        } handedOn: {
            await withCheckedContinuation { continuation in
                release.withLock { $0 = continuation }
                waiting.withLock { $0 = true }
            }
        }
        RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: Scheduler(), waits: waits)
        await eventually { waiting.withLock { $0 } }
        task.expire()
        #expect(task.ends == [false])
        await eventually { target.calls == [.window(MeshPhases.windowMilliseconds), .pause] }
        release.withLock { $0 }?.resume()
        await Self.flush(phases)
        #expect(task.ends == [false], "the hand-on's end after the expiry ends nothing again")
        #expect(target.calls == [.window(MeshPhases.windowMilliseconds), .pause], "and pauses no plane again")
    }

    /// On a cold launch iOS made for the refresh, the mesh starts after the refresh's handler: the window waits for it, since a
    /// window on a stopped mesh does nothing (G3a's review).
    @Test func theWindowWaitsForTheMeshToStart() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target)
        phases.send(.gate(true))
        let task = RecordedTask()
        let start = Lock<CheckedContinuation<Bool, Never>?>(nil)
        let waits = RelayRefresh.Waits {
            await withCheckedContinuation { continuation in start.withLock { $0 = continuation } }
        } handedOn: {
            // The window brings nothing to hand on here.
        }
        RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: Scheduler(), waits: waits)
        await eventually { start.withLock { $0 != nil } }
        await Self.flush(phases)
        #expect(target.calls.isEmpty, "no window before the mesh runs")
        start.withLock { $0 }?.resume(returning: true)
        await eventually { task.ends == [true] }
        #expect(target.calls == [.window(MeshPhases.windowMilliseconds), .pause])
    }

    @Test func aMeshThatNeverStartsEndsTheRefreshAsFailedWithNoWindow() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target)
        phases.send(.gate(true))
        let task = RecordedTask()
        let scheduler = Scheduler()
        let waits = RelayRefresh.Waits {
            false
        } handedOn: {
            Issue.record("no window, nothing to hand on")
        }
        await RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: scheduler, waits: waits)?.value
        #expect(task.ends == [false])
        await Self.flush(phases)
        #expect(target.calls.isEmpty)
        #expect(scheduler.asks == [.schedule], "the next is already asked for")
    }

    @Test func anExpiryBeforeTheMeshStartsOpensNoWindow() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target)
        phases.send(.gate(true))
        let task = RecordedTask()
        let start = Lock<CheckedContinuation<Bool, Never>?>(nil)
        let waits = RelayRefresh.Waits {
            await withCheckedContinuation { continuation in start.withLock { $0 = continuation } }
        } handedOn: {
            Issue.record("no window, nothing to hand on")
        }
        let opening = RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: Scheduler(), waits: waits)
        await eventually { start.withLock { $0 != nil } }
        task.expire()
        start.withLock { $0 }?.resume(returning: true)
        await opening?.value
        await Self.flush(phases)
        #expect(task.ends == [false])
        #expect(target.calls.isEmpty, "no window opens behind the expiry")
    }

    private static func flush(_ phases: MeshPhases) async {
        await withCheckedContinuation { continuation in
            phases.send(.remove(SpoolRelayHandle(number: 0))) { continuation.resume() }
        }
    }
}
