import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Windows through two ``Mesh``es over ``FakeSpool`` (ADR 2026-11.adrq, G3a): what the app runs when iOS grants a background
/// refresh. A window resumes a paused plane with one dial per relay and the miner held, and pauses itself once quiet.
@Suite struct SpoolWindowMeshTests {
    static let window: Int64 = 25_000

    /// Alice sends while Bob's plane is paused; Bob's window dials once, runs its `sub`, digest and compare, pulls the DM and
    /// delivers it once, pushes the receipt the delivery sealed, and only then pauses itself; Alice's ✓✓ converges.
    @Test func aWindowPullsAWaitingDMAndSendsTheReceiptBeforeItPauses() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(4)
        await rig[1].pauseSpool()
        let id = try await rig.send(0, 1, "while bob's phone sleeps")
        await rig.run(2)
        #expect(!rig.holds(1, id))
        rig.net.forgetSent()
        let dials = rig.net.dials
        let rounds = await SpoolRunMeshTests.count(rig, 1, "roundsCompared") ?? 0

        await rig[1].resumeSpoolWindow(for: Self.window)
        #expect(!(await rig[1].spoolStatus.paused), "the window runs")
        let took = try #require(await SpoolRunMeshTests.untilPaused(rig, 1), "the window ended")
        #expect(took < Self.window, "quiet before the end: \(took)")
        #expect(rig.net.dials == dials + 1, "one dial")
        let sent = rig.net.sent(by: 1)
        #expect(sent.contains { if case .sub = $0 { true } else { false } }, "the sub")
        #expect(sent.contains { if case .push = $0 { true } else { false } }, "the receipt went up")
        #expect(await SpoolRunMeshTests.count(rig, 1, "roundsCompared") ?? 0 > rounds, "a round compared")
        #expect(rig.holds(1, id), "delivered")
        let rows = rig.lab.radio.thread(1, with: 0)
        #expect(Set(rows).count == rows.count, "once")
        let counts = await rig[1].spoolStatus.counts
        #expect(counts["windows"] == 1 && counts["windowsQuiet"] == 1 && counts["windowsTimedOut"] == 0)

        await rig.run(4)
        #expect(rig.lab[0].stores.messages.message(id)?.delivered == true, "alice's double tick converged")
        #expect(rig.net.dials == dials + 1, "bob dialled nothing after the window")
        SpoolLogOracle.check(rig.allLines(1), nodes: SpoolMeshTests.nodes)
    }

    /// A window's failed dial is never retried inside it; with nothing else to wait for, the window ends at once.
    @Test func aWindowsFailedDialIsNotRetried() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(4)
        await rig[1].pauseSpool()
        rig.net.refuse([SpoolDialFailure(.unreachable)])
        let dials = rig.net.dials
        await rig[1].resumeSpoolWindow(for: Self.window)
        await rig.settle()
        #expect(rig.net.dials == dials + 1)
        let status = await rig[1].spoolStatus
        #expect(status.paused && status.counts["windowsQuiet"] == 1)
        await rig.run(6)
        #expect(rig.net.dials == dials + 1, "never retried")
        #expect(await rig[1].spoolDeadline == nil)
    }

    /// A scope that waits on a stamp runs no search in a window: it owes nothing on the connection, and the window ends quiet.
    @Test func aScopeThatNeedsAStampRunsNoSearchInAWindow() async throws {
        let bob = FakeStampRunner()
        let rig = try await SpoolMeshRig.make(spool: FakeSpool(powBits: 8, now: EngineFixture.start), runners: [FakeStampRunner(), bob])
        await rig.run(2)
        #expect(bob.held.count == 1)
        await rig[1].pauseSpool()
        bob.release(.cancelled(tried: 1))
        await rig.until { await rig[1].spool.miner.running == nil }
        let started = bob.started.count

        await rig[1].resumeSpoolWindow(for: Self.window)
        await rig.run(3)
        #expect(bob.started.count == started && bob.held.isEmpty, "no search in a window")
        #expect(await rig[1].spool.miner.requests.count == 1, "the demand waits for the front")
        let status = await rig[1].spoolStatus
        #expect(status.paused && status.counts["windowsQuiet"] == 1)
    }

    /// The upgrade from a window keeps its open session and dials nothing.
    @Test func aResumeDuringAWindowKeepsItsSession() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(4)
        await rig[1].pauseSpool()
        rig.net.neverReads = true
        let dials = rig.net.dials
        await rig[1].resumeSpoolWindow(for: Self.window)
        await rig.settle()
        let paused = await rig[1].spoolStatus.paused
        #expect(rig.net.dials == dials + 1 && !paused, "the window waits on its sub")
        let sessions = await SpoolRunMeshTests.count(rig, 1, "sessions")
        await rig[1].resumeSpool()
        await rig.settle()
        let sessionsNow = await SpoolRunMeshTests.count(rig, 1, "sessions")
        #expect(rig.net.dials == dials + 1 && sessionsNow == sessions, "no redial")
        #expect(await rig[1].spoolStatus.relays.first?.state == "open")
        let counts = await rig[1].spoolStatus.counts
        #expect(counts["runsUpgraded"] == 1 && counts["windowsQuiet"] == 0 && counts["windowsTimedOut"] == 0)
        await rig[1].spoolSettled()
    }

    /// A window on a stopped mesh does nothing.
    @Test func aWindowOnAStoppedMeshDoesNothing() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig[1].stop()
        let dials = rig.net.dials
        await rig[1].resumeSpoolWindow(for: Self.window)
        await rig[1].spoolSettled()
        let windows = await rig[1].spoolStatus.counts["windows"]
        #expect(rig.net.dials == dials && windows == 0)
    }
}
