import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The plane's drains and windows on their own (ADR 2026-11.adrq, G3a): the end that decides at every entry, held dials that
/// never wake the timer, a window's one dial per relay and its floors, the upgrade, and how one run turns into another. The
/// meshes' side is ``SpoolRunMeshTests``.
@Suite struct SpoolRunPlaneTests {
    static let relay = SpoolRelayHandle(number: 1)
    static let second = SpoolRelayHandle(number: 2)

    /// A plane carrying ``relay``, paused, over an engine on a manual clock.
    private static func plane() throws -> (SpoolPlane, EngineFixture) {
        let fixture = EngineFixture(SpoolEngineLabTests.alice)
        var plane = SpoolPlane(me: fixture.me.nodeId)
        let added = plane.add(relay, url: try #require(SpoolLab.url), engine: fixture.engine)
        #expect(added)
        return (plane, fixture)
    }

    /// The dials among `actions`, by relay.
    private static func dials(_ actions: [SpoolPlane.SocketAction]) -> [SpoolRelayHandle: SpoolConnectionToken] {
        var dials: [SpoolRelayHandle: SpoolConnectionToken] = [:]
        for case .dial(let relay, let token, _) in actions {
            dials[relay] = token
        }
        return dials
    }

    /// Whether `actions` write anything.
    private static func writes(_ actions: [SpoolPlane.SocketAction]) -> Bool {
        actions.contains { if case .send = $0 { true } else { false } }
    }

    /// A refusal naming `Retry-After: 30`.
    private static let refusal = SpoolDialFailure(.http, status: 503, retryAfter: SpoolRetryAfter(header: Array("30".utf8)))

    // MARK: The end decides

    @Test func aSocketThatOpensPastTheWindowsEndIsClosedWithNothingWritten() throws {
        var (plane, fixture) = try Self.plane()
        plane.openWindow(for: 25_000, engine: fixture.engine)
        let token = try #require(Self.dials(plane.takeActions())[Self.relay], "the window dials at once")
        #expect(plane.miner.paused, "and keeps the miner paused")
        fixture.clock.advance(25_000)
        let opened = plane.opened(Self.relay, token: token, engine: fixture.engine)
        #expect(!opened, "the open comes past the end")
        let actions = plane.takeActions()
        #expect(actions == [.close(Self.relay, token, code: SpoolCloseCode.normal)], "closed, nothing written")
        #expect(plane.paused && plane.bounded == nil && plane.runCounts.windowsTimedOut == 1)
        #expect(plane.nextDeadline == nil)
    }

    @Test func aRecordThatArrivesPastTheDrainsEndIsReadByNothing() throws {
        var (plane, fixture) = try Self.plane()
        plane.resume(engine: fixture.engine)
        let token = try #require(Self.dials(plane.takeActions())[Self.relay])
        let open = plane.opened(Self.relay, token: token, engine: fixture.engine)
        #expect(open)
        _ = plane.takeActions()
        plane.drain(within: 20_000, engine: fixture.engine)
        #expect(plane.miner.paused, "the drain pauses the miner at once")
        fixture.clock.advance(20_000)
        let hello = SpoolHello(version: SpoolRecordLayer.version, minimum: nil, limits: FakeSpool.defaultLimits, powBits: 0)
        let next = plane.receive(.binary(hello.encoded), from: Self.relay, token: token, engine: fixture.engine)
        #expect(next == .stop)
        let actions = plane.takeActions()
        #expect(!Self.writes(actions) && actions.contains(.close(Self.relay, token, code: SpoolCloseCode.normal)))
        #expect(plane.paused && plane.runCounts.drainsTimedOut == 1)
        #expect(plane.relays[Self.relay]?.heal.counts.listings == 0)
    }

    @Test func aTickPastTheEndPausesBeforeAnythingElse() throws {
        var (plane, fixture) = try Self.plane()
        plane.openWindow(for: 1000, engine: fixture.engine)
        _ = plane.takeActions()
        fixture.clock.advance(1000)
        plane.tick(engine: fixture.engine)
        #expect(plane.paused && plane.runCounts.windowsTimedOut == 1)
    }

    /// A relay added after a window's end, before any tick, finds the plane paused first and is never dialled (G3a's review).
    @Test func aRelayAddedPastTheEndIsNotDialled() throws {
        var (plane, fixture) = try Self.plane()
        plane.openWindow(for: 1000, engine: fixture.engine)
        _ = plane.takeActions()
        fixture.clock.advance(1000)
        let added = plane.add(SpoolRelayHandle(number: 2), url: try #require(SpoolLab.url), engine: fixture.engine)
        #expect(added)
        #expect(plane.paused && plane.runCounts.windowsTimedOut == 1)
        #expect(Self.dials(plane.takeActions()).isEmpty, "the pause came before the add's dial")
    }

    // MARK: Held dials

    /// A session that ends mid-drain sets its redial as ever, but the drain holds it: the plane's deadline is the drain's end,
    /// never the redial, and a tick past the redial dials nothing.
    @Test func aSessionEndedMidDrainHoldsItsRedialAndTheTimerWaitsForTheEnd() throws {
        var (plane, fixture) = try Self.plane()
        plane.resume(engine: fixture.engine)
        let token = try #require(Self.dials(plane.takeActions())[Self.relay])
        let open = plane.opened(Self.relay, token: token, engine: fixture.engine)
        #expect(open)
        plane.drain(within: 40_000, engine: fixture.engine)
        let end = fixture.clock.monotonicMilliseconds() + 40_000
        plane.socketClosed(Self.relay, token: token, SpoolSocketEnd(.closed), engine: fixture.engine)
        let redial = try #require(plane.relays[Self.relay]?.link.nextDialAt, "the redial is set")
        #expect(redial < end && plane.nextDeadline == end, "the drain's end, not the redial")
        fixture.clock.advance(redial - fixture.clock.monotonicMilliseconds())
        plane.tick(engine: fixture.engine)
        let held = plane.takeActions()
        #expect(Self.dials(held).isEmpty, "no dial starts in a drain")
        #expect(plane.relays[Self.relay]?.link.nextDialAt == redial, "the redial stands for the upgrade")
        let settled = plane.settleRun(engine: fixture.engine)
        #expect(settled && plane.runCounts.drainsQuiet == 1, "an idle relay is quiet")
    }

    /// A window's failed dial is not tried again inside it, and the timer waits for the end; a resume then dials it at once.
    @Test func aWindowsFailedDialWaitsForTheUpgrade() throws {
        var (plane, fixture) = try Self.plane()
        let url = try #require(AcceptedSpoolURL("wss://lab.spool.test/spool/v1", allowCleartext: false))
        let added = plane.add(Self.second, url: url, engine: fixture.engine)
        #expect(added)
        plane.openWindow(for: 25_000, engine: fixture.engine)
        let dials = Self.dials(plane.takeActions())
        #expect(dials.count == 2, "every relay in the opening turn")
        let end = fixture.clock.monotonicMilliseconds() + 25_000
        plane.dialFailed(Self.relay, token: try #require(dials[Self.relay]), SpoolDialFailure(.unreachable), engine: fixture.engine)
        let redial = try #require(plane.relays[Self.relay]?.link.nextDialAt)
        #expect(plane.nextDeadline == min(end, fixture.clock.monotonicMilliseconds() + SpoolLink.openMilliseconds))
        #expect(!plane.isQuiet(now: fixture.clock.monotonicMilliseconds()), "the other dial is in flight")
        fixture.clock.advance(redial - fixture.clock.monotonicMilliseconds())
        plane.tick(engine: fixture.engine)
        let retried = plane.takeActions()
        #expect(Self.dials(retried).isEmpty, "never retried inside the window")
        #expect(try #require(plane.nextDeadline) > fixture.clock.monotonicMilliseconds(), "no past deadline")

        plane.resume(engine: fixture.engine)
        let upgraded = plane.takeActions()
        #expect(Self.dials(upgraded).keys.contains(Self.relay), "the upgrade dials it at once")
        #expect(!plane.miner.paused && plane.bounded == nil && plane.runCounts.runsUpgraded == 1)
        #expect(plane.relays[Self.relay]?.link.failures == 1, "and leaves its count")
    }

    // MARK: Floors

    /// A relay whose `Retry-After` lies past the window's end is done for it; one whose floor falls inside dials then.
    @Test func aWindowDialsNoSoonerThanARelaysFloor() throws {
        var (plane, fixture) = try Self.plane()
        plane.resume(engine: fixture.engine)
        let token = try #require(Self.dials(plane.takeActions())[Self.relay])
        let refusedAt = fixture.clock.monotonicMilliseconds()
        plane.dialFailed(Self.relay, token: token, Self.refusal, engine: fixture.engine)
        plane.pause(engine: fixture.engine)

        plane.openWindow(for: 25_000, engine: fixture.engine)
        let past = plane.takeActions()
        #expect(Self.dials(past).isEmpty && plane.windowDone == [Self.relay], "the floor lies past the end")
        #expect(plane.nextDeadline == refusedAt + 25_000, "the end alone")
        let settled = plane.settleRun(engine: fixture.engine)
        #expect(settled && plane.runCounts.windowsQuiet == 1)

        plane.openWindow(for: 40_000, engine: fixture.engine)
        let inside = plane.takeActions()
        #expect(Self.dials(inside).isEmpty && plane.windowDone.isEmpty)
        #expect(plane.nextDeadline == refusedAt + 30_000, "the floor falls inside")
        #expect(!plane.isQuiet(now: fixture.clock.monotonicMilliseconds()), "a dial is still due")
        fixture.clock.advance(30_000)
        plane.tick(engine: fixture.engine)
        let due = plane.takeActions()
        #expect(Self.dials(due).keys.contains(Self.relay), "then it dials, once")
        #expect(plane.windowDone == [Self.relay])
    }

    // MARK: One run into another

    @Test func aWindowDuringADrainBecomesAWindowWithTheLaterEnd() throws {
        var (plane, fixture) = try Self.plane()
        let url = try #require(AcceptedSpoolURL("wss://lab.spool.test/spool/v1", allowCleartext: false))
        plane.resume(engine: fixture.engine)
        let token = try #require(Self.dials(plane.takeActions())[Self.relay])
        let open = plane.opened(Self.relay, token: token, engine: fixture.engine)
        #expect(open)
        plane.drain(within: 20_000, engine: fixture.engine)
        let added = plane.add(Self.second, url: url, engine: fixture.engine)
        let waiting = plane.takeActions()
        #expect(added && Self.dials(waiting).isEmpty, "a relay added in a drain waits")
        let now = fixture.clock.monotonicMilliseconds()

        plane.openWindow(for: 25_000, engine: fixture.engine)
        #expect(plane.bounded == SpoolPlane.BoundedRun(kind: .window, until: now + 25_000))
        let windowed = plane.takeActions()
        #expect(Self.dials(windowed).keys.sorted() == [Self.second], "the idle relay gets its one dial")
        #expect(plane.windowDone == [Self.relay, Self.second], "the open one is done")
        #expect(plane.miner.paused, "the miner stays held")
        #expect(plane.runCounts.drains == 1 && plane.runCounts.windows == 1)

        plane.openWindow(for: 1000, engine: fixture.engine)
        #expect(plane.bounded?.until == now + 25_000 && plane.runCounts.windows == 1, "a second window keeps the later end")
        plane.drain(within: 30_000, engine: fixture.engine)
        #expect(plane.bounded == SpoolPlane.BoundedRun(kind: .drain, until: now + 25_000), "a drain keeps the earlier end")
        #expect(plane.windowDone.isEmpty && plane.runCounts.drains == 2)
        plane.drain(within: 5000, engine: fixture.engine)
        #expect(plane.bounded?.until == now + 5000 && plane.runCounts.drains == 2)
        plane.pause(engine: fixture.engine)
        #expect(plane.runCounts.runsCut == 1 && plane.bounded == nil)
    }

    @Test func aDrainOfAPausedPlaneAndAWindowOfARunningOneChangeNothing() throws {
        var (plane, fixture) = try Self.plane()
        plane.drain(within: 20_000, engine: fixture.engine)
        #expect(plane.paused && plane.bounded == nil && plane.runCounts.drains == 0)
        plane.resume(engine: fixture.engine)
        _ = plane.takeActions()
        plane.openWindow(for: 25_000, engine: fixture.engine)
        #expect(!plane.paused && plane.bounded == nil && plane.runCounts.windows == 0)
        let none = plane.takeActions()
        #expect(Self.dials(none).isEmpty && !plane.miner.paused)
        let settled = plane.settleRun(engine: fixture.engine)
        #expect(!settled, "no run, nothing to settle")
    }

    /// The quiet a run waits for reads the heal's marks: a converged heal is quiet; a listing owed on the connection or a dirty
    /// scope is not, unless the scope is parked or waits on its stamp.
    @Test func aHealIsQuietOnlyWhenItOwesNothingOnTheConnection() throws {
        let lab = try SpoolEngineLabTests.greeted()
        SpoolEngineLabTests.online(lab, [0, 1])
        lab.run(4)
        let scope = try #require(lab.scopes(1).first).id
        let now = lab[1].clock.monotonicMilliseconds()
        var heal = try #require(lab.planes[1].relays[lab.relay]?.heal)
        let session = try #require(lab.planes[1].relays[lab.relay]?.session)
        #expect(heal.isQuiet(session: session, now: now), "converged")
        heal.states[scope]?.listOwed = true
        #expect(!heal.isQuiet(session: session, now: now), "a listing owed on the connection")
        heal.states[scope]?.stampDemanded = true
        #expect(heal.isQuiet(session: session, now: now), "a scope waiting on its stamp owes nothing here")
        heal.states[scope]?.stampDemanded = false
        heal.states[scope]?.parkedUntil = now + 1000
        #expect(heal.isQuiet(session: session, now: now), "nor does a parked one")
        heal.states[scope]?.parkedUntil = nil
        heal.states[scope]?.listOwed = false
        heal.dirty.insert(scope)
        #expect(!heal.isQuiet(session: session, now: now), "a dirty scope owes a look")
    }

    @Test func theRunCountsReachStatusAndTheLog() throws {
        var (plane, fixture) = try Self.plane()
        plane.openWindow(for: 0, engine: fixture.engine)
        let settled = plane.settleRun(engine: fixture.engine)
        #expect(settled)
        let counts = plane.status(inbound: SpoolInbound.Counts(), now: fixture.clock.monotonicMilliseconds()).counts
        #expect(counts["windows"] == 1 && counts["windowsTimedOut"] == 1 && counts["drains"] == 0 && counts["runsCut"] == 0)
        let lines = plane.logLines(inbound: SpoolInbound.Counts(), now: fixture.clock.monotonicMilliseconds())
        #expect(lines.contains("spool runs: windows 1, windowsTimedOut 1"))
    }
}
