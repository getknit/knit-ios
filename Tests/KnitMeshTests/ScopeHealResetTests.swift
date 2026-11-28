import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our own unanswered reset in the heal loop (knit-next ADR 2026-10.j67x rule 1, C-3.1-5; `ScopeSyncTest.kt` at knit-next
/// `989abec66`; ADR 2026-11.adrq, P9b): the retiring scope the peer still reads takes the reset and nothing else of ours, a
/// scope the table reshapes heals at once and judges again what its old shape refused, a listing already out when the
/// table moves is judged under the new shape, and a spool's `maxScopes` grants the pending pair both or neither.
extension ScopeFixture {
    /// The init ephemeral ``dm(_:from:to:sentAt:version:reset:bareFlag:pendingInit:ratchet:padding:id:)`` puts on frame
    /// `number`'s header.
    static func initEph(_ number: Int) -> [UInt8] {
        fixtureBytes(32, seed: 500 + number)
    }
}

@Suite struct ScopeHealResetTests {
    private typealias Fixture = ScopeFixture
    /// The root the pair was on, which Bob still reads, and the reset's new one.
    private static let oldSeed = 40
    private static let newSeed = 41

    private static var eph: [UInt8] { Fixture.initEph(1) }
    private static var reset: TestFrame { Fixture.dm(1, reset: true) }

    /// Alice's table while her reset waits: the new root's scope live, the old one retiring, both carrying the reset.
    private static func pending(_ member: TestPeer) -> [SpoolScope] {
        [
            Fixture.scope(for: member, seed: newSeed, resetInit: eph),
            Fixture.scope(for: member, retiring: true, seed: oldSeed, resetInit: eph),
        ]
    }

    private static func blob(_ frame: TestFrame, _ seed: Int) -> SpoolID {
        Fixture.sealed(frame, seed: seed).id
    }

    /// `our unanswered reset is pushed into the scope it replaced, and nothing else of ours is` (`ScopeSyncTest.kt:1596`):
    /// Bob, away from Alice's radios, is still on the old root. Her retiring scope, the one he subscribes, takes the reset
    /// alone; the new scope takes everything of hers; he pulls the reset out of the scope he holds, and his own old-era DM
    /// still drains to her through it.
    @Test func ourUnansweredResetIsPushedIntoTheScopeItReplacedAndNothingElseOfOursIs() {
        let after = Fixture.dm(2, pendingInit: true)
        let oldEra = Fixture.dm(3, from: Fixture.bob, to: Fixture.alice)
        var lab = HealLab([Fixture.alice, Fixture.bob]) { member in
            member == Fixture.alice ? Self.pending(member) : [Fixture.scope(for: member, seed: Self.oldSeed)]
        }
        lab.members[0].hold([Self.reset, after])
        lab.members[1].hold([oldEra])
        lab.run(6)

        let old = Fixture.scope(for: Fixture.alice, seed: Self.oldSeed).id
        let fresh = Fixture.scope(for: Fixture.alice, seed: Self.newSeed).id
        #expect(lab.spool.liveIds(old).contains(Self.blob(Self.reset, Self.oldSeed)), "the reset refills the scope Bob is on")
        #expect(!lab.spool.liveIds(old).contains(Self.blob(after, Self.oldSeed)), "and nothing else of Alice's does (#90)")
        #expect(
            Set(lab.spool.liveIds(fresh)).isSuperset(of: [Self.blob(Self.reset, Self.newSeed), Self.blob(after, Self.newSeed)]),
            "everything of Alice's goes to the new scope")
        #expect(lab.members[1].delivered.contains { $0.envelope.id == Self.reset.envelope.id }, "Bob pulled the reset")
        #expect(lab.members[0].delivered.contains { $0.envelope.id == oldEra.envelope.id }, "Bob's old-era DM still drains to Alice")
        lab.expectQuiet(old)
        #expect(lab.members[0].heal.localFold(fresh) == lab.spoolDigest(fresh), "Alice folds the new scope too")
    }

    /// `a scope whose push set changed with the table is healed at once, not on the tick` (`ScopeSyncTest.kt:1661`), and
    /// the port's own half: the round that ran on the old table left the reset in the unpushable set, out of a fold that
    /// matches the spool's, so only the reshape's owed listing brings it back.
    @Test func aScopeWhosePushSetChangedWithTheTableIsHealedAtOnceNotOnTheTick() {
        let old = Fixture.scope(for: Fixture.alice, seed: Self.oldSeed)
        var lab = HealLab([Fixture.alice]) { _ in [old] }
        let alice = lab.members[0]
        lab.run(3)
        alice.hold([Self.reset])
        lab.run(2)
        #expect(lab.spool.liveIds(old.id).isEmpty, "the stale-table round refused it")
        #expect(alice.heal.state(old.id)?.unpushable.contains(Self.blob(Self.reset, Self.oldSeed)) == true, "and left it unpushable")
        #expect(alice.heal.localFold(old.id) == lab.spoolDigest(old.id), "with a fold that matches")

        alice.heal.adopt(Self.pending(Fixture.alice))
        lab.run(3)
        #expect(lab.now.monotonic < 2 * ScopeHeal.tickMilliseconds)
        #expect(lab.spool.liveIds(old.id) == [Self.blob(Self.reset, Self.oldSeed)], "the retiring scope took the reset before the tick")
        #expect(alice.heal.state(old.id)?.unpushable.isEmpty == true)
        lab.expectQuiet(old.id)
    }

    /// A listing in flight when the table reshapes its scope is judged under the new shape (blobs' design pass B1): the
    /// reset the old shape would have refused is pushed by the very step that waited on the listing, and the scope still
    /// owes the next round a listing of its own.
    @Test func aListingInFlightWhenTheTableReshapesItsScopeIsJudgedUnderTheNewShape() {
        let old = Fixture.scope(for: Fixture.alice, seed: Self.oldSeed)
        var lab = HealLab([Fixture.alice]) { _ in [old] }
        let alice = lab.members[0]
        lab.run(3)
        alice.custody.store(Fixture.carried(Self.reset), origin: .own, now: lab.now.wall)
        alice.heal.custodyChanged()
        alice.forgetSent()
        let at = SpoolNow(
            monotonic: lab.now.monotonic + ScopeHeal.healFloorMilliseconds, wall: lab.now.wall + ScopeHeal.healFloorMilliseconds)
        alice.beginRound(at: at)
        guard case .listing? = alice.heal.step?.phase else {
            Issue.record("the old scope's step waits on its listing")
            return
        }
        alice.heal.adopt(Self.pending(Fixture.alice))
        #expect(alice.heal.step?.scope.resetInit == Self.eph && alice.heal.state(old.id)?.listOwed == true)
        alice.pump()
        #expect(alice.pushes.contains(Self.blob(Self.reset, Self.oldSeed)), "the step that listed pushed the reset")
        #expect(lab.spool.liveIds(old.id) == [Self.blob(Self.reset, Self.oldSeed)])
        #expect(alice.heal.state(old.id)?.listOwed == true, "a listing already out does not clear the one the reshape owes")
        lab.run(4)
        lab.expectQuiet(old.id)
    }

    /// The pending pair takes a spool's room as one (blobs' design pass B2): with room for exactly one of them, neither is
    /// subscribed and the next scope takes the room; with room for both, both are.
    @Test func aSpoolsMaxScopesGrantsThePendingPairBothOrNeither() {
        func limits(_ maxScopes: Int) -> SpoolLimits {
            SpoolLimits(maxBlob: 65_536, maxRecord: 66_048, maxScopes: maxScopes, maxPull: 64, maxFramesCap: 400, maxTtlMs: 604_800_000)
        }
        let first = Fixture.scope(for: Fixture.alice, seed: 100)
        let last = Fixture.scope(for: Fixture.alice, seed: 103)
        let table = [first] + Self.pending(Fixture.alice) + [last]

        var tight = HealLab([Fixture.alice], scopes: { _ in table }, spool: FakeSpool(limits: limits(2), now: Fixture.wall))
        tight.run(2)
        let squeezed = tight.members[0]
        #expect(squeezed.anchor(first.id) != nil && squeezed.anchor(last.id) != nil, "the room went to the scopes that fit")
        #expect(Self.pending(Fixture.alice).allSatisfy { squeezed.anchor($0.id) == nil }, "neither of the pair")
        #expect(squeezed.subs.flatMap(\.subs).count == 2)

        var roomy = HealLab([Fixture.alice], scopes: { _ in table }, spool: FakeSpool(limits: limits(3), now: Fixture.wall))
        roomy.run(2)
        let fitted = roomy.members[0]
        #expect(Self.pending(Fixture.alice).allSatisfy { fitted.anchor($0.id) != nil }, "both of the pair")
        #expect(fitted.anchor(first.id) != nil && fitted.anchor(last.id) == nil, "and the cap drops the last")
    }

    /// A pair whose replaced scope is already subscribed needs room for the new one alone; on a connection at its cap, the
    /// new scope waits for the connection to end, as a new scope does in Kotlin.
    @Test func aPendingPairWhoseReplacedScopeIsSubscribedNeedsRoomForTheNewOneAlone() {
        let limits = SpoolLimits(maxBlob: 65_536, maxRecord: 66_048, maxScopes: 2, maxPull: 64, maxFramesCap: 400, maxTtlMs: 604_800_000)
        let old = Fixture.scope(for: Fixture.alice, seed: Self.oldSeed)
        let other = Fixture.scope(for: Fixture.alice, seed: 100)
        var lab = HealLab([Fixture.alice], scopes: { _ in [old] }, spool: FakeSpool(limits: limits, now: Fixture.wall))
        lab.run(2)
        let alice = lab.members[0]
        alice.heal.adopt(Self.pending(Fixture.alice) + [other])
        lab.run(2)
        #expect(Self.pending(Fixture.alice).allSatisfy { alice.anchor($0.id) != nil }, "the new scope took the one room left")
        #expect(alice.anchor(other.id) == nil)

        var full = HealLab([Fixture.alice], scopes: { _ in [old, other] }, spool: FakeSpool(limits: limits, now: Fixture.wall))
        full.run(2)
        let capped = full.members[0]
        capped.heal.adopt(Self.pending(Fixture.alice) + [other])
        full.run(2)
        #expect(capped.anchor(Fixture.scope(for: Fixture.alice, seed: Self.newSeed).id) == nil, "no room on this connection")
        capped.reconnect()
        full.run(2)
        #expect(Self.pending(Fixture.alice).allSatisfy { capped.anchor($0.id) != nil }, "the next connection subscribes the pair first")
        #expect(capped.anchor(other.id) == nil)
    }

    private static func limits(_ maxScopes: Int) -> SpoolLimits {
        SpoolLimits(maxBlob: 65_536, maxRecord: 66_048, maxScopes: maxScopes, maxPull: 64, maxFramesCap: 400, maxTtlMs: 604_800_000)
    }

    /// A proof-of-work spool that already holds `held`, so their `sub`s need no stamp, while every other scope's does.
    private static func powSpool(maxScopes: Int, holding held: [SpoolScope]) -> FakeSpool {
        let spool = FakeSpool(limits: limits(maxScopes), powBits: 4, now: Fixture.wall)
        for scope in held {
            spool.scopes[scope.id] = FakeSpool.Scope(bounds: ScopeFrames.bounds)
        }
        return spool
    }

    /// Whether exactly one of the pending pair is subscribed on `member`'s connection.
    private static func splitsThePair(_ member: HealMember) -> Bool {
        pending(Fixture.alice).count { member.session.isSubscribed($0.id) } == 1
    }

    /// A scope waiting on a stamp holds its room (blobs' shape 5): the reset's new scope is new to a proof-of-work spool,
    /// whose first `sub` it refuses, and while its stamp is mined no later scope takes the room, so the pair ends up
    /// subscribed together and the last scope, past the cap, never is.
    @Test func aScopeWaitingOnAStampHoldsItsRoomThePendingPairIncluded() {
        let first = Fixture.scope(for: Fixture.alice, seed: 100)
        let last = Fixture.scope(for: Fixture.alice, seed: 103)
        let pair = Self.pending(Fixture.alice)
        let spool = Self.powSpool(maxScopes: 3, holding: [first, pair[1], last])
        var lab = HealLab([Fixture.alice], scopes: { _ in [first] + pair + [last] }, spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        lab.run(4)
        #expect(!alice.pendingMining.isEmpty, "the new scope waits on its stamp")
        #expect(!alice.session.isSubscribed(last.id), "and holds its room meanwhile")
        for request in alice.pendingMining {
            alice.mine(request)
        }
        alice.pendingMining.removeAll()
        lab.run(2)
        #expect(pair.allSatisfy { alice.anchor($0.id) != nil } && alice.anchor(first.id) != nil, "both of the pair")
        #expect(alice.anchor(last.id) == nil && !alice.subs.contains { $0.subs.contains { $0.scope == last.id.bytes } })
    }

    /// The UTC day's end: the replaced scope's stamp no longer reusable, it waits on a new one while the new scope needs
    /// none, and the pair is still subscribed both or neither.
    @Test func aStampThatLapsedAtTheDaysEndNeverSplitsThePair() {
        let first = Fixture.scope(for: Fixture.alice, seed: 100)
        let pair = Self.pending(Fixture.alice)
        let spool = Self.powSpool(maxScopes: 2, holding: [first, pair[0]])
        var lab = HealLab([Fixture.alice], scopes: { _ in [first] + pair }, spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        lab.run(2)
        // A stamp whose window closed at a day's end: no longer reusable.
        let lapsed = SpoolPow.utcDay(nowMs: lab.now.wall) - 3
        #expect(!SpoolPow.reusable(stampDay: lapsed, nowMs: lab.now.wall))
        alice.heal.states[pair[1].id]?.stampDemanded = true
        alice.heal.states[pair[1].id]?.stamp = PowStamp(counter: 0, day: lapsed)
        alice.heal.states[pair[1].id]?.stampBits = 4
        alice.reconnect()
        #expect(!Self.splitsThePair(alice))
        for _ in 0..<4 {
            lab.run(1)
            #expect(!Self.splitsThePair(alice), "both or neither")
        }
        #expect(alice.anchor(first.id) != nil)
    }

    /// A reshape while a push is in flight (blobs' design pass, finding 6): the reset still queued behind it was judged under
    /// the old shape, and once the answer clears the init it is pushed nowhere, while the frame in flight lands.
    @Test func aReshapeWhilePushingDropsTheStaleReset() throws {
        var lab = HealLab([Fixture.alice]) { member in Self.pending(member) }
        let alice = lab.members[0]
        lab.run(3)
        // Custody serves the newest first, so the reset is the push queued behind this one.
        let plain = Fixture.dm(2)
        alice.hold([Self.reset, plain])
        let at = SpoolNow(
            monotonic: lab.now.monotonic + ScopeHeal.healFloorMilliseconds, wall: lab.now.wall + ScopeHeal.healFloorMilliseconds)
        alice.beginRound(at: at)
        var pushing = false
        for _ in 0..<64 where !pushing {
            for output in alice.session.drain() {
                switch output {
                case .send(let bytes):
                    alice.spool.receive(bytes, from: alice.connection)
                case .event(let event):
                    alice.heal.handle(event, session: &alice.session, now: at)
                    _ = alice.heal.drain()
                case .close:
                    break
                }
            }
            if case .pushing? = alice.heal.step?.phase {
                pushing = true
            }
            for outgoing in alice.spool.take(alice.connection) {
                if case .record(let bytes) = outgoing {
                    alice.session.receive(bytes)
                }
            }
        }
        #expect(pushing, "a push in flight")
        let fresh = try #require(Self.pending(Fixture.alice).first)
        #expect(
            alice.heal.step?.scope.id == fresh.id && alice.heal.step?.pushes.contains { $0.envelope.id == Self.reset.envelope.id } == true,
            "the reset queued behind it")
        let answered = [
            Fixture.scope(for: Fixture.alice, seed: Self.newSeed),
            Fixture.scope(for: Fixture.alice, retiring: true, seed: Self.oldSeed),
        ]
        alice.heal.adopt(answered)
        alice.pump()
        #expect(lab.spool.liveIds(fresh.id).contains(Self.blob(plain, Self.newSeed)), "the frame in flight landed")
        #expect(!lab.spool.liveIds(fresh.id).contains(Self.blob(Self.reset, Self.newSeed)), "the stale reset went nowhere")
        lab.run(4)
        #expect(!lab.spool.liveIds(fresh.id).contains(Self.blob(Self.reset, Self.newSeed)))
        #expect(
            lab.spool.liveIds(answered[1].id).isEmpty || !lab.spool.liveIds(answered[1].id).contains(Self.blob(Self.reset, Self.oldSeed)))
    }
}
