import KnitMesh
import KnitSync
import KnitWire
import Testing

@testable import KnitAppCore

/// When the spool runs (ADR 2026-11.adrq, P6 and G3a): in full at the front with the gate open, `foreground` false until the
/// first `.active`, false again on `.background`, and kept on `.inactive`; a drain as a full run leaves the front; a window while
/// a background refresh runs away from it; each step only on an edge.
@Suite struct SpoolLifecycleTests {
    private static func steps(_ inputs: [SpoolLifecycle.Input]) -> [SpoolLifecycle.Step] {
        var lifecycle = SpoolLifecycle()
        return inputs.flatMap { lifecycle.apply($0) }
    }

    @Test func aLaunchInTheBackgroundResumesNothingUntilTheFirstActive() {
        #expect(Self.steps([.gate(true), .launched(background: true)]) == [.background(true)])
        #expect(
            Self.steps([.gate(true), .launched(background: true), .scene(.active)]) == [.background(true), .background(false), .resume])
    }

    @Test func inactiveBeforeTheFirstActiveDoesNotResume() {
        #expect(Self.steps([.gate(true), .launched(background: false), .scene(.inactive)]) == [.background(false), .background(false)])
    }

    @Test func inactiveKeepsTheSpoolAndActiveAfterItSendsNothing() {
        let steps = Self.steps([.gate(true), .scene(.active), .scene(.inactive), .scene(.active)])
        #expect(steps == [.background(false), .resume, .background(false), .background(false)])
    }

    @Test func backgroundDrainsAndTheNextActiveResumes() {
        let steps = Self.steps([.gate(true), .scene(.active), .scene(.background), .scene(.inactive), .scene(.active)])
        #expect(steps == [.background(false), .resume, .background(true), .drain, .background(false), .background(false), .resume])
    }

    @Test func activeThenBackgroundBackToBackEndsPaused() {
        var lifecycle = SpoolLifecycle()
        _ = lifecycle.apply(.gate(true))
        _ = lifecycle.apply(.scene(.active))
        _ = lifecycle.apply(.scene(.background))
        #expect(!lifecycle.wanted)
    }

    @Test func theGateDecidesAtTheFrontAndNothingInTheBackground() {
        #expect(Self.steps([.scene(.active), .gate(true), .gate(false)]) == [.background(false), .resume, .pause])
        #expect(Self.steps([.scene(.background), .gate(true), .gate(false)]) == [.background(true)])
        #expect(Self.steps([.scene(.active), .gate(true), .gate(true)]) == [.background(false), .resume], "a repeat is no edge")
    }

    @Test func relaysPassThroughInOrder() throws {
        let url = try #require(AcceptedSpoolURL(SpoolURL.house, allowCleartext: false))
        let handle = SpoolRelayHandle(number: 1)
        #expect(Self.steps([.add(handle, url), .remove(handle)]) == [.add(handle, url), .remove(handle)])
    }

    @Test func aBurstEndsAsItsLastPhaseSays() {
        for last in [AppPhase.background, .active] {
            var lifecycle = SpoolLifecycle()
            _ = lifecycle.apply(.gate(true))
            var phases = (0..<9).map { $0.isMultiple(of: 2) ? AppPhase.active : .background }
            phases.append(last)
            var resumes = 0
            var drains = 0
            for phase in phases {
                for step in lifecycle.apply(.scene(phase)) {
                    resumes += step == .resume ? 1 : 0
                    drains += step == .drain ? 1 : 0
                }
            }
            #expect(lifecycle.wanted == (last == .active))
            #expect(resumes - drains == (last == .active ? 1 : 0), "every resume but the last met its drain")
        }
    }

    // MARK: Drains and windows (G3a)

    @Test func aBackgroundThatFollowsNoFullRunDrainsNothing() {
        // A restoration launch's scene, or the phase a late build replays, connects in the background: nothing ran to drain.
        #expect(Self.steps([.gate(true), .launched(background: true), .scene(.background)]) == [.background(true), .background(true)])
        #expect(Self.steps([.scene(.active), .scene(.background)]) == [.background(false), .background(true)], "the gate was closed")
    }

    @Test func theGateClosingPausesADrainAtOnce() {
        let steps = Self.steps([.gate(true), .scene(.active), .scene(.background), .gate(false)])
        #expect(steps == [.background(false), .resume, .background(true), .drain, .pause])
    }

    @Test func aRefreshAwayFromTheFrontOpensAWindowAndItsEndPauses() {
        let steps = Self.steps([.gate(true), .launched(background: true), .refresh(true), .refresh(false)])
        #expect(steps == [.background(true), .resumeWindow, .pause])
    }

    @Test func aRefreshWithTheGateClosedDoesNothing() {
        #expect(Self.steps([.launched(background: true), .refresh(true), .refresh(false)]) == [.background(true)])
    }

    @Test func theGateOpeningDuringARefreshAwayFromTheFrontOpensAWindowNotAFullRun() {
        #expect(Self.steps([.refresh(true), .gate(true)]) == [.resumeWindow])
        let away = Self.steps([.scene(.background), .refresh(true), .gate(true), .gate(false)])
        #expect(away == [.background(true), .resumeWindow, .pause])
    }

    @Test func aRefreshDuringADrainTurnsItIntoAWindow() {
        let steps = Self.steps([.gate(true), .scene(.active), .scene(.background), .refresh(true), .refresh(false)])
        #expect(steps == [.background(false), .resume, .background(true), .drain, .resumeWindow, .pause])
    }

    @Test func theFrontDuringAWindowRunsInFullAndLeavingItDrains() {
        let steps = Self.steps([.gate(true), .refresh(true), .scene(.active), .refresh(false), .scene(.background)])
        #expect(steps == [.resumeWindow, .background(false), .resume, .background(true), .drain])
    }

    /// A refresh's end closes only the window it opened: a drain the user began by leaving the front after an upgrade keeps
    /// its time (G3a's review).
    @Test func aRefreshsEndKeepsADrainTheUserBegan() {
        var lifecycle = SpoolLifecycle()
        let inputs = [SpoolLifecycle.Input.gate(true), .refresh(true), .scene(.active), .scene(.background)]
        let opening = inputs.flatMap { lifecycle.apply($0) }
        #expect(opening == [.resumeWindow, .background(false), .resume, .background(true), .drain])
        #expect(lifecycle.apply(.refresh(false)).isEmpty)
        #expect(lifecycle.mode == .draining)
    }

    @Test func aRefreshAtTheFrontChangesNothing() {
        let steps = Self.steps([.gate(true), .scene(.active), .refresh(true), .refresh(false)])
        #expect(steps == [.background(false), .resume])
    }

    @Test func anExpiryPausesADrainAloneAndNeverAtTheFront() {
        #expect(
            Self.steps([.gate(true), .scene(.active), .scene(.background), .backgroundExpired])
                == [.background(false), .resume, .background(true), .drain, .pause])
        #expect(Self.steps([.gate(true), .scene(.active), .backgroundExpired]) == [.background(false), .resume], "at the front")
        #expect(Self.steps([.gate(true), .refresh(true), .backgroundExpired]) == [.resumeWindow], "a window has its own end")
        // The expiry racing a return to the front lands after it.
        #expect(
            Self.steps([.gate(true), .scene(.active), .scene(.background), .scene(.active), .backgroundExpired])
                == [.background(false), .resume, .background(true), .drain, .background(false), .resume])
    }

    /// A refresh or an expiry never tells the links Knit's place: only the scene does, so neither restarts the seeking spell
    /// (ADR 2026-10.mueg).
    @Test func aRefreshOrAnExpiryNeverTellsTheLinks() {
        var lifecycle = SpoolLifecycle()
        _ = lifecycle.apply(.gate(true))
        _ = lifecycle.apply(.scene(.active))
        _ = lifecycle.apply(.scene(.background))
        for input in [SpoolLifecycle.Input.refresh(true), .backgroundExpired, .refresh(false), .refresh(true), .backgroundExpired] {
            let steps = lifecycle.apply(input)
            #expect(!steps.contains { if case .background = $0 { true } else { false } }, "\(input)")
        }
    }
}

/// The phases through ``MeshPhases`` into a real ``Mesh`` whose spool starts paused, dialling a counting factory: the order
/// the stream keeps is the order the sockets open and close in.
@Suite(.timeLimit(.minutes(1))) struct MeshPhasesTests {
    /// A started mesh, its relay carried and the gate open, as the app leaves it after a launch with the switch on.
    /// A mesh, the stream into it, and the sockets it opened.
    private struct Rig {
        let mesh: Mesh
        let phases: MeshPhases
        let sockets: CountingSockets
    }

    private static func rig(background: Bool) async throws -> Rig {
        let sockets = CountingSockets()
        let mesh = try pausedMesh(sockets)
        // A drain of no time: the existing pause's order, which these tests pin; the drain itself is the mesh's (KnitMeshTests).
        let phases = MeshPhases(target: mesh, drainMilliseconds: 0)
        phases.send(.add(SpoolRelayHandle(number: 1), try #require(AcceptedSpoolURL(SpoolURL.house, allowCleartext: false))))
        phases.send(.gate(true))
        await mesh.start()
        phases.send(.launched(background: background))
        await flush(phases)
        return Rig(mesh: mesh, phases: phases, sockets: sockets)
    }

    private static func flush(_ phases: MeshPhases) async {
        await withCheckedContinuation { continuation in
            phases.send(.remove(SpoolRelayHandle(number: 0))) { continuation.resume() }
        }
    }

    private static func send(_ phases: MeshPhases, _ scenes: [AppPhase]) async {
        for scene in scenes {
            phases.send(.scene(scene))
        }
        await flush(phases)
    }

    @Test func aBackgroundLaunchOpensNoSocketUntilActive() async throws {
        let rig = try await Self.rig(background: true)
        #expect(await rig.mesh.spoolStatus.paused, "a background launch leaves the spool paused")
        #expect(await rig.mesh.spoolStatus.relays.map(\.state) == ["idle"], "the relay is carried and undialled")
        #expect(rig.sockets.opens == 0)
        await Self.send(rig.phases, [.inactive])
        #expect(await rig.mesh.spoolStatus.paused, "inactive before the first active resumes nothing")
        await Self.send(rig.phases, [.active])
        await eventually { rig.sockets.opens == 1 }
        await rig.mesh.stop()
    }

    @Test func inactiveBetweenTwoActivesOpensOneConnection() async throws {
        let rig = try await Self.rig(background: false)
        await Self.send(rig.phases, [.active, .inactive, .active])
        await eventually { await rig.mesh.spoolStatus.relays.first?.state == "open" }
        #expect(rig.sockets.opens == 1 && rig.sockets.closes == 0)
        await rig.mesh.stop()
    }

    @Test func theBackgroundClosesAndTheNextActiveReopens() async throws {
        let rig = try await Self.rig(background: false)
        await Self.send(rig.phases, [.active])
        await eventually { rig.sockets.opens == 1 }
        await Self.send(rig.phases, [.background])
        #expect(await rig.mesh.spoolStatus.paused, "the pause has run once the stream says it has")
        await eventually { rig.sockets.closes == 1 }
        await Self.send(rig.phases, [.active])
        await eventually { rig.sockets.opens == 2 }
        await eventually { await rig.mesh.spoolStatus.relays.first?.state == "open" }
        await rig.mesh.stop()
    }

    /// The background task covers the pause: `done` runs once the rig.mesh is paused and the close issued.
    @Test func aBackgroundsDoneRunsAfterThePause() async throws {
        let rig = try await Self.rig(background: false)
        await Self.send(rig.phases, [.active])
        await eventually { await rig.mesh.spoolStatus.relays.first?.state == "open" }
        await withCheckedContinuation { continuation in
            rig.phases.send(.scene(.background)) { continuation.resume() }
        }
        #expect(await rig.mesh.spoolStatus.paused)
        #expect(rig.sockets.closes == 1, "the close was issued before done")
        await rig.mesh.stop()
    }

    @Test func aBurstOfTenFlipsEndsAsTheLastOneSays() async throws {
        for last in [AppPhase.background, .active] {
            let rig = try await Self.rig(background: false)
            var flips = (0..<9).map { $0.isMultiple(of: 2) ? AppPhase.active : .background }
            flips.append(last)
            await Self.send(rig.phases, flips)
            if last == .active {
                await eventually { await rig.mesh.spoolStatus.relays.first?.state == "open" }
                await eventually { rig.sockets.open == 1 }
            } else {
                #expect(await rig.mesh.spoolStatus.paused)
                await eventually { rig.sockets.open == 0 }
            }
            await rig.mesh.stop()
        }
    }

    /// A drain ends on the plane's own time, so the background's `done` waits beside the stream: here on a clock that never
    /// moves and a relay that never says hello, so only a return to the front ends it, and that keeps the session (G3a).
    @Test func aDrainHoldsItsDoneUntilAReturnToTheFrontWhichKeepsTheSocket() async throws {
        let sockets = CountingSockets()
        let mesh = try pausedMesh(sockets)
        let phases = MeshPhases(target: mesh)
        phases.send(.add(SpoolRelayHandle(number: 1), try #require(AcceptedSpoolURL(SpoolURL.house, allowCleartext: false))))
        phases.send(.gate(true))
        await mesh.start()
        await Self.send(phases, [.active])
        await eventually { sockets.opens == 1 }
        let done = Lock(false)
        phases.send(.scene(.background)) { done.withLock { $0 = true } }
        await Self.flush(phases)
        #expect(!done.withLock { $0 }, "a session that never said hello is never quiet")
        #expect(await !mesh.spoolStatus.paused, "the drain keeps the session")
        await Self.send(phases, [.active])
        await eventually { done.withLock { $0 } }
        #expect(sockets.opens == 1 && sockets.closes == 0, "the front took the drain over without a redial")
        await mesh.stop()
    }

    /// The background task's expiry pauses a drain at once, and its `done` then runs.
    @Test func anExpiryPausesADrainAndRunsItsDone() async throws {
        let sockets = CountingSockets()
        let mesh = try pausedMesh(sockets)
        let phases = MeshPhases(target: mesh)
        phases.send(.add(SpoolRelayHandle(number: 1), try #require(AcceptedSpoolURL(SpoolURL.house, allowCleartext: false))))
        phases.send(.gate(true))
        await mesh.start()
        await Self.send(phases, [.active])
        await eventually { sockets.opens == 1 }
        await withCheckedContinuation { continuation in
            phases.send(.scene(.background)) { continuation.resume() }
            phases.send(.backgroundExpired)
        }
        #expect(await mesh.spoolStatus.paused)
        await eventually { sockets.closes == 1 }
        await mesh.stop()
    }

    @Test func theMeshReportsItsRelaysByHandle() async throws {
        let rig = try await Self.rig(background: false)
        #expect(await rig.mesh.relayStatus() == RelayMeshStatus(paused: true, relays: [1: .init(state: "idle", failures: 0)]))
        rig.phases.finish()
        await rig.mesh.stop()
    }
}
