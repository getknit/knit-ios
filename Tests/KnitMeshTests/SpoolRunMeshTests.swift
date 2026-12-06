import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Drains through two ``Mesh``es over ``FakeSpool`` (ADR 2026-11.adrq, G3a): what the app runs under its background task when
/// the scene leaves the front. A drain keeps the open sessions until the plane is quiet or its end, dials nothing, and mines
/// nothing; a resume upgrades it. The windows are ``SpoolWindowMeshTests``; the plane alone is ``SpoolRunPlaneTests``.
@Suite struct SpoolRunMeshTests {
    static let second = SpoolRelayHandle(number: 2)
    static let drain: Int64 = 20_000

    /// Steps the rig a second at a time until mesh `index`'s plane pauses, at most `steps` times; answers how long it took.
    static func untilPaused(_ rig: SpoolMeshRig, _ index: Int, steps: Int = 30) async -> Int64? {
        let started = rig.clock.monotonicMilliseconds()
        for _ in 0..<steps {
            if await rig[index].spoolStatus.paused {
                return rig.clock.monotonicMilliseconds() - started
            }
            await rig.advance(1000)
        }
        return nil
    }

    /// Adds a second relay to mesh `index` whose dial waits at the door: a dial in flight, so the plane is not quiet.
    static func holdASecondDial(_ rig: SpoolMeshRig, _ index: Int) async throws {
        rig.net.holdsOpens = true
        let url = try #require(AcceptedSpoolURL("wss://second.spool.test/spool/v1", allowCleartext: false))
        #expect(await rig[index].addSpoolRelay(second, url: url))
        await rig.settle()
    }

    /// Relay 1's count `word` on mesh `index`.
    static func count(_ rig: SpoolMeshRig, _ index: Int, _ word: String) async -> Int? {
        await rig[index].spoolStatus.relays.first { $0.handle == SpoolMeshRig.relay.number }?.counts[word]
    }

    /// The miner's counts on mesh `index`.
    static func minerCounts(_ rig: SpoolMeshRig, _ index: Int) async -> [String: Int] {
        await rig[index].spoolStatus.counts.filter { $0.key.hasPrefix("miner") }
    }

    /// A DM custodied a second after the scope's last heal, then a drain: its push is stored on the spool before the plane
    /// pauses, as quiet, well inside the drain.
    @Test func aDMSentAsThePhoneLocksGoesUpBeforeTheDrainPauses() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(4)
        await rig.advance(1000)
        rig.net.forgetSent()
        let id = try await rig.send(0, 1, "sent as the phone locks")
        await rig[0].pauseSpoolWhenQuiet(within: Self.drain)
        #expect(!(await rig[0].spoolStatus.paused), "the custody change owes a look")
        let took = try #require(await Self.untilPaused(rig, 0), "the drain ended")
        #expect(took < Self.drain, "quiet before the end: \(took)")
        #expect(rig.net.sent(by: 0).contains { if case .push = $0 { true } else { false } }, "the push went")
        let counts = await rig[0].spoolStatus.counts
        #expect(counts["drains"] == 1 && counts["drainsQuiet"] == 1 && counts["drainsTimedOut"] == 0)
        await rig.run(4)
        #expect(rig.holds(1, id), "the spool held it for bob")
        SpoolLogOracle.check(rig.allLines(0), nodes: SpoolMeshTests.nodes)
    }

    @Test func aQuietPlanePausesOnTheSameTurn() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(8)
        await rig[0].pauseSpoolWhenQuiet(within: Self.drain)
        #expect(await rig[0].spoolStatus.paused, "paused in the drain's own turn")
        #expect(await rig[0].spoolStatus.counts["drainsQuiet"] == 1)
        await rig[0].spoolSettled()
        #expect(await rig[0].spoolDeadline == nil)
    }

    /// A spool that never reads: the push never leaves the socket, and the drain ends at its end, mining nothing.
    @Test func aSpoolThatNeverAnswersTimesTheDrainOut() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(6)
        let miner = await Self.minerCounts(rig, 0)
        rig.net.neverReads = true
        _ = try await rig.send(0, 1, "into the void")
        await rig[0].pauseSpoolWhenQuiet(within: Self.drain)
        await rig.run(19, every: 1000)
        #expect(!(await rig[0].spoolStatus.paused), "a second before the end")
        await rig.run(2, every: 1000)
        let counts = await rig[0].spoolStatus.counts
        #expect(await rig[0].spoolStatus.paused && counts["drainsTimedOut"] == 1 && counts["drainsQuiet"] == 0)
        #expect(await Self.minerCounts(rig, 0) == miner, "nothing mined")
    }

    /// A spool that streams a moving `digest` of the scope faster than the inbound budget reads keeps the reader waiting and
    /// a round owed: the drain ends at its end.
    @Test func aSpoolThatKeepsStreamingDigestsTimesTheDrainOut() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(6)
        let scope = try #require(rig.spoolScope())
        let miner = await Self.minerCounts(rig, 0)
        Self.streamDigests(rig, scope, from: 0)
        await rig.settle()
        await rig[0].pauseSpoolWhenQuiet(within: Self.drain)
        for step in 1..<24 {
            let paused = await rig[0].spoolStatus.paused
            #expect(!paused || step > 20, "streaming at \(step) s")
            Self.streamDigests(rig, scope, from: step * Self.digestsPerSecond)
            await rig.rawAdvance(1000)
        }
        let counts = await rig[0].spoolStatus.counts
        #expect(await rig[0].spoolStatus.paused && counts["drainsTimedOut"] == 1)
        #expect(await Self.minerCounts(rig, 0) == miner, "nothing mined")
    }

    /// More digests a second than the inbound budget's records.
    private static let digestsPerSecond = SpoolInboundBudget.records * 2

    /// Hands mesh 0's socket ``digestsPerSecond`` `digest`s of `scope` the spool never computed, numbered on from `first`.
    private static func streamDigests(_ rig: SpoolMeshRig, _ scope: SpoolID, from first: Int) {
        let connections = rig.net.state.withLock { state in
            state.sockets.values.filter { $0.tag == 0 && $0.end == nil }.map(\.connection)
        }
        rig.net.withSpool { spool in
            for step in first..<first + digestsPerSecond {
                var digest = spool.digest(scope)
                digest.digest = ScopeCrypto.digestBytes(UInt64(step + 1) &* 0x9E37_79B9_7F4A_7C15)
                digest.count = step + 1
                for connection in connections {
                    spool.inject(digest.encoded, into: connection)
                }
            }
        }
    }

    /// A session the spool ends mid-drain is not redialled, and its redial never wakes the timer: the drain then ends quiet,
    /// with the other relay's dial still waiting at the door.
    @Test func aDrainDialsNothingAndASessionEndedInItWakesNoTimer() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(4)
        try await Self.holdASecondDial(rig, 0)
        await rig[0].pauseSpoolWhenQuiet(within: Self.drain)
        let end = rig.clock.monotonicMilliseconds() + Self.drain
        let dials = rig.net.dials
        rig.net.dropAll()
        await rig.settle()
        let redial = try #require(await rig[0].spoolRedial(SpoolMeshRig.relay), "the session's end set a redial")
        let deadline = try #require(await rig[0].spoolDeadline)
        #expect(deadline != redial && deadline <= end && deadline > rig.clock.monotonicMilliseconds(), "never the redial")
        let firings = await rig[0].timerFirings
        await rig.run(10, every: 1000)
        #expect(await Self.count(rig, 0, "dials") == 1, "no redial in a drain")
        #expect(await rig[0].timerFirings - firings <= 12, "no spin")
        #expect(rig.net.dials - dials <= 1, "bob's redial alone")
        rig.net.holdsOpens = false
        rig.net.releaseOpens()
    }

    /// A pow demand that arrives during a drain, on a session whose dial was already in flight, starts no search: the scope
    /// waits on its stamp, which owes nothing on the connection, so the drain ends quiet, and the front searches it.
    @Test func aPowDemandDuringADrainStartsNoSearch() async throws {
        let bob = FakeStampRunner()
        let spool = FakeSpool(powBits: 8, now: EngineFixture.start)
        let rig = try await SpoolMeshRig.make(spool: spool, runners: [FakeStampRunner(), bob])
        await rig.run(2)
        #expect(bob.held.count == 1)
        await rig[1].removeSpoolRelay(SpoolMeshRig.relay)
        bob.release(.cancelled(tried: 1))
        await rig.until { await rig[1].spool.miner.running == nil }
        let started = bob.started.count
        rig.net.holdsOpens = true
        #expect(await rig[1].addSpoolRelay(SpoolMeshRig.relay, url: try #require(SpoolLab.url)))
        await rig[1].pauseSpoolWhenQuiet(within: Self.drain)
        #expect(!(await rig[1].spoolStatus.paused), "a dial in flight")
        rig.net.holdsOpens = false
        rig.net.releaseOpens()
        await rig.run(2)
        #expect(bob.started.count == started && bob.held.isEmpty, "no search in a drain")
        #expect(await rig[1].spool.miner.requests.count == 1, "the demand waits for the front")
        let status = await rig[1].spoolStatus
        #expect(status.paused && status.counts["drainsQuiet"] == 1)
        await rig[1].resumeSpool()
        #expect(bob.held.count == 1, "the front searches it")
    }

    /// A resume during a drain keeps the open session, dials nothing, and lets the miner carry on the search the drain
    /// stopped.
    @Test func aResumeDuringADrainKeepsTheSessionAndLetsTheMinerRun() async throws {
        let alice = FakeStampRunner()
        let rig = try await SpoolMeshRig.make(spool: FakeSpool(powBits: 8, now: EngineFixture.start), runners: [alice, FakeStampRunner()])
        await rig.run(2)
        #expect(alice.held.count == 1)
        try await Self.holdASecondDial(rig, 0)
        let dials = await Self.count(rig, 0, "dials")
        let sessions = await Self.count(rig, 0, "sessions")
        await rig[0].pauseSpoolWhenQuiet(within: Self.drain)
        #expect(alice.stopAsked, "the drain stopped the search")
        alice.release(.cancelled(tried: 1))
        await rig.until { await rig[0].spool.miner.running == nil }
        await rig.run(2)
        #expect(alice.held.isEmpty && alice.started.count == 1, "nothing mined in the drain")
        #expect(!(await rig[0].spoolStatus.paused))

        await rig[0].resumeSpool()
        #expect(alice.held.count == 1, "the upgrade carried the search on")
        await rig.settle()
        let dialsNow = await Self.count(rig, 0, "dials")
        let sessionsNow = await Self.count(rig, 0, "sessions")
        #expect(dialsNow == dials && sessionsNow == sessions, "no redial")
        #expect(await rig[0].spoolStatus.relays.first?.state == "open")
        let counts = await rig[0].spoolStatus.counts
        #expect(counts["runsUpgraded"] == 1 && counts["drainsQuiet"] == 0 && counts["drainsTimedOut"] == 0)
        await rig.run(4)
        #expect(!(await rig[0].spoolStatus.paused), "a full run now")
        rig.net.holdsOpens = false
        rig.net.releaseOpens()
    }

    /// A drain on a stopped mesh and on a paused plane settles at once; the mesh's stop mid-drain releases its waiter, and the
    /// next start leaves the spool paused.
    @Test func aDrainSettlesAtOnceWithNothingToWaitForAndAStopReleasesIt() async throws {
        let rig = try await SpoolMeshRig.make()
        await rig.run(4)
        let mesh = rig[0]
        try await Self.holdASecondDial(rig, 0)
        await mesh.pauseSpoolWhenQuiet(within: Self.drain)
        let waiter = Task { await mesh.spoolSettled() }
        await rig.until { await mesh.spoolSettleWaiters.count == 1 }
        await mesh.stop()
        await waiter.value
        #expect(await mesh.spoolStatus.counts["runsCut"] == 1)
        await mesh.pauseSpoolWhenQuiet(within: Self.drain)
        await mesh.spoolSettled()

        let dials = rig.net.dials
        await mesh.start()
        await rig.settle()
        let paused = await mesh.spoolStatus.paused
        #expect(rig.net.dials == dials && paused, "a start after a drain resumes nothing")
        await mesh.pauseSpoolWhenQuiet(within: Self.drain)
        await mesh.spoolSettled()
        #expect(await mesh.spoolStatus.counts["drains"] == 1, "a paused plane arms no drain")
        rig.net.holdsOpens = false
        rig.net.releaseOpens()
    }
}
