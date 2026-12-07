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
        } handedOn: { _ in
            Issue.record("a closed gate hands nothing on")
        } prepare: {
            Issue.record("a closed gate readies nothing")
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
        let handedOn = Lock<Int64?>(nil)
        let prepared = Lock(0)
        let finishedBeforeEnd = Lock<[Bool]>([])
        let waits = RelayRefresh.Waits {
            true
        } handedOn: { milliseconds in
            handedOn.withLock { $0 = milliseconds }
        } prepare: {
            prepared.withLock { $0 += 1 }
        } finished: {
            finishedBeforeEnd.withLock { $0.append(task.ends.isEmpty) }
        }
        RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: scheduler, waits: waits)
        #expect(scheduler.asks == [.schedule], "the next is asked for before the window opens")
        await eventually { task.ends == [true] }
        let left = handedOn.withLock { $0 }
        #expect(left.map { $0 > 0 && Double($0) <= RelayRefresh.budget / .milliseconds(1) } == true, "the hand-on gets what is left")
        #expect(prepared.withLock { $0 } == 1, "the filter's model is readied once, as the run starts")
        #expect(finishedBeforeEnd.withLock { $0 } == [true], "and let go once, before the refresh ends")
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
        let finished = Lock(0)
        let waits = RelayRefresh.Waits {
            true
        } handedOn: { _ in
            await withCheckedContinuation { continuation in
                release.withLock { $0 = continuation }
                waiting.withLock { $0 = true }
            }
        } finished: {
            finished.withLock { $0 += 1 }
        }
        RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: Scheduler(), waits: waits)
        await eventually { waiting.withLock { $0 } }
        task.expire()
        #expect(task.ends == [false])
        await eventually { Self.budgetedWindowThenPause(target.calls) }
        release.withLock { $0 }?.resume()
        await Self.flush(phases)
        #expect(task.ends == [false], "the hand-on's end after the expiry ends nothing again")
        #expect(Self.budgetedWindowThenPause(target.calls), "and pauses no plane again")
        await eventually { finished.withLock { $0 } == 1 }
        await Self.flush(phases)
        #expect(finished.withLock { $0 } == 1, "the expiry lets the model go, once")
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
        } handedOn: { _ in
            // The window brings nothing to hand on here.
        }
        RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: Scheduler(), waits: waits)
        await eventually { start.withLock { $0 != nil } }
        await Self.flush(phases)
        #expect(target.calls.isEmpty, "no window before the mesh runs")
        start.withLock { $0 }?.resume(returning: true)
        await eventually { task.ends == [true] }
        #expect(Self.budgetedWindowThenPause(target.calls), "the window leaves the budget's reserve to the hand-on")
    }

    @Test func aMeshThatNeverStartsEndsTheRefreshAsFailedWithNoWindow() async {
        let target = RecordingTarget()
        let phases = MeshPhases(target: target)
        phases.send(.gate(true))
        let task = RecordedTask()
        let scheduler = Scheduler()
        let finishedBeforeEnd = Lock<[Bool]>([])
        let waits = RelayRefresh.Waits {
            false
        } handedOn: { _ in
            Issue.record("no window, nothing to hand on")
        } finished: {
            finishedBeforeEnd.withLock { $0.append(task.ends.isEmpty) }
        }
        await RelayRefresh.run(task, gateOpen: true, phases: phases, scheduler: scheduler, waits: waits)?.value
        #expect(task.ends == [false])
        #expect(finishedBeforeEnd.withLock { $0 } == [true], "what was readied goes before the refresh ends")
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
        } handedOn: { _ in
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

    /// Whether `calls` are a window cut to what the budget leaves before its reserve, then a pause.
    private static func budgetedWindowThenPause(_ calls: [RecordingTarget.Call]) -> Bool {
        guard calls.count == 2, case .window(let milliseconds) = calls[0], calls[1] == .pause else {
            return false
        }
        let most = (RelayRefresh.budget - RelayRefresh.reserve) / .milliseconds(1)
        return Double(milliseconds) <= most && Double(milliseconds) > most - 5000 && milliseconds < MeshPhases.windowMilliseconds
    }

    private static func flush(_ phases: MeshPhases) async {
        await withCheckedContinuation { continuation in
            phases.send(.remove(SpoolRelayHandle(number: 0))) { continuation.resume() }
        }
    }
}
