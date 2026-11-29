import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A stamp demand the heal cannot meet ends (ADR 2026-11.adrq, amended after the 2026-11-28 trial): every answer without a
/// stamp (exhausted, over budget, the unloaded miner's, the day's two stamps spent, the retiring skip) clears the demand and
/// parks the scope for the spool's own hint, the `pow` refusal's clamped `retryMs`, so the next pass sends a plain `sub` and
/// a scope a peer has since made at the spool is taken. Kotlin sends that stampless `SUB` whenever `stampFor` finds none
/// (`ScopeSync.kt:1995-2005`, `:3707-3723` at knit-next `989abec66`) and parks it on the second refusal (`:3312-3334`).
@Suite struct ScopeHealUnmetDemandTests {
    private typealias Fixture = ScopeFixture
    private let scope = ScopeFixture.scope(for: ScopeFixture.alice).id
    private static let minute: Int64 = 60_000

    /// The `sub` entries `member` sent naming `scope`, in order.
    private static func subs(_ member: HealMember, naming scope: SpoolID) -> [ScopeSub] {
        member.subs.flatMap { $0.subs.filter { $0.scope == scope.bytes } }
    }

    /// The `pow` field of every push `member` sent, in order.
    private static func pushStamps(_ member: HealMember) -> [PowStamp?] {
        member.sent.compactMap { record in
            guard case .push(let push) = record else {
                return nil
            }
            return .some(push.pow)
        }
    }

    /// Steps `lab` every 5 s for `milliseconds`, answering each search `member` asks with `answer` at once, and answers when
    /// each `sub` naming `scope` went out, on the monotonic clock.
    private static func drive(
        _ lab: inout HealLab, _ member: HealMember, scope: SpoolID, answer: SpoolStampAnswer, for milliseconds: Int64
    ) -> [Int64] {
        var times: [Int64] = []
        var seen = subs(member, naming: scope).count
        let end = lab.now.monotonic + milliseconds
        while lab.now.monotonic < end {
            lab.advance(by: ScopeHeal.healFloorMilliseconds)
            while let request = member.pendingMining.first {
                member.failMining(request, with: answer)
            }
            let count = subs(member, naming: scope).count
            times += Array(repeating: lab.now.monotonic, count: count - seen)
            seen = count
        }
        return times
    }

    // MARK: The hint

    /// The park is the spool's hint, the demanding `pow` refusal's clamped `retryMs` (5 min when it named none), never the
    /// miner's own: a 23 h over-budget answer parks the scope for the hint, the demand ends, and the next `sub` carries no
    /// stamp. Catches a demand cleared with no park (nothing parked) and a park with no clear (the scope asks the miner again
    /// and never subscribes).
    @Test(arguments: zip([Int64?.some(1_200_000), nil], [1_200_000, SpoolSession.minParkMilliseconds]))
    func anUnmetAnswerParksForTheRefusalsHintAndTheNextSubIsPlain(retryMs: Int64?, park: Int64) throws {
        let spool = FakeSpool(powBits: 8, now: Fixture.wall)
        spool.powRetryMs = retryMs
        var lab = HealLab([Fixture.alice], spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        let request = try #require(alice.pendingMining.first, "the first pow refusal asked a stamp")
        #expect(alice.heal.state(scope)?.demandPark == park, "the refusal's clamped park is kept with the demand")
        alice.failMining(request, with: .overBudget(parkMilliseconds: 23 * 3_600_000))
        #expect(alice.heal.state(scope)?.parkedUntil == lab.now.monotonic + park, "the spool's hint, never the miner's 23 h")
        #expect(alice.heal.state(scope)?.stampDemanded == false && alice.heal.state(scope)?.demandPark == nil, "the demand ended")
        let sent = Self.subs(alice, naming: scope).count
        lab.advance(by: park - ScopeHeal.healFloorMilliseconds)
        #expect(Self.subs(alice, naming: scope).count == sent, "nothing before the park ends")
        lab.advance(by: ScopeHeal.healFloorMilliseconds)
        let after = Self.subs(alice, naming: scope)
        #expect(after.count == sent + 1, "one sub once the park ends")
        #expect(after.last?.pow == nil, "and it carries no stamp")
        #expect(alice.pendingMining.count == 1 && alice.mineRequests.count == 2, "refused again: a new demand, a new ask")
    }

    // MARK: Every unmet answer

    /// Exhausted: the scope parks for the hint, not until the next UTC day, and while the spool keeps refusing each park
    /// costs one plain `sub` and one ask. Catches a clear in the over-budget arm alone.
    @Test func anExhaustedAnswerEndsTheDemandAndEachParkCostsOneSub() throws {
        var lab = HealLab([Fixture.alice], spool: FakeSpool(powBits: 8, now: Fixture.wall), manualMiner: Fixture.alice)
        let alice = lab.members[0]
        let request = try #require(alice.pendingMining.first)
        alice.failMining(request, with: .exhausted)
        #expect(alice.heal.state(scope)?.parkedUntil == lab.now.monotonic + SpoolSession.minParkMilliseconds)
        #expect(alice.heal.state(scope)?.stampDemanded == false)
        let times = Self.drive(&lab, alice, scope: scope, answer: .exhausted, for: 60 * Self.minute)
        let parks = Int(60 * Self.minute / SpoolSession.minParkMilliseconds)
        #expect(times.count >= parks - 1 && times.count <= parks + 1, "one sub per park: \(times.count)")
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= SpoolSession.minParkMilliseconds }, "never two in a park")
        #expect(Self.subs(alice, naming: scope).allSatisfy { $0.pow == nil }, "none stamped")
        #expect(alice.mineRequests.count == times.count + 1, "one ask per refusal")
    }

    /// The day's two stamps spent: the third demand ends at the cap with no ask, and plain `sub`s follow at the park's
    /// cadence. Catches a clear in the over-budget arm alone, and the old park until the next UTC day.
    @Test func theDaysTwoStampsSpentEndTheDemandAndPlainSubsFollowAtTheParksCadence() {
        let spool = FakeSpool(powBits: 8, now: Fixture.wall)
        spool.refusesEveryStampedSub = true
        var lab = HealLab([Fixture.alice], spool: spool)
        let alice = lab.members[0]
        let times = Self.drive(&lab, alice, scope: scope, answer: .exhausted, for: 60 * Self.minute)
        let sent = Self.subs(alice, naming: scope)
        #expect(alice.mineRequests.count == ScopeHeal.maxStampsPerDay, "two stamps, then the cap")
        #expect(alice.heal.counts.stampsCapped >= 2, "the cap met every later demand")
        #expect(sent.count { $0.pow != nil } == ScopeHeal.maxStampsPerDay)
        let plainAfterCap = sent.drop { $0.pow == nil }.drop { $0.pow != nil }
        #expect(plainAfterCap.count >= 8 && plainAfterCap.allSatisfy { $0.pow == nil }, "plain subs after the cap: \(plainAfterCap.count)")
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= SpoolSession.minParkMilliseconds }, "never two in a park")
        #expect(alice.heal.state(scope)?.stampDemanded == false)
    }

    /// The retiring skip ends the demand too and keeps its own park: after it the scope, still in the table, sends a plain
    /// `sub`; once it has left the table, nothing goes out for it. Catches a clear in the over-budget arm alone.
    @Test func theRetiringSkipEndsTheDemandAndKeepsItsOwnPark() throws {
        let until = Fixture.wall + SpoolPlane.reconcileMilliseconds / 2
        let soon = try #require(
            SpoolScope.of(Fixture.keys(), peer: Fixture.bob.nodeId, retiring: true, retiringUntil: until, resetInit: nil))
        let spool = { FakeSpool(powBits: 8, now: Fixture.wall) }
        var lab = HealLab([Fixture.alice], scopes: { _ in [soon] }, spool: spool(), manualMiner: Fixture.alice)
        let alice = lab.members[0]
        #expect(alice.mineRequests.isEmpty && alice.heal.counts.stampsRetiring == 1)
        #expect(alice.heal.state(soon.id)?.parkedUntil == SpoolSession.minParkMilliseconds, "its own park, at least the shortest")
        #expect(alice.heal.state(soon.id)?.stampDemanded == false, "the demand ended")
        lab.advance(by: SpoolSession.minParkMilliseconds)
        let still = Self.subs(alice, naming: soon.id)
        #expect(still.count == 2 && still.last?.pow == nil, "still in the table: a plain sub after the park")

        var gone = HealLab([Fixture.alice], scopes: { _ in [soon] }, spool: spool(), manualMiner: Fixture.alice)
        let left = gone.members[0]
        left.heal.adopt([])
        gone.run(Int(SpoolSession.minParkMilliseconds / ScopeHeal.healFloorMilliseconds) + 4)
        #expect(Self.subs(left, naming: soon.id).count == 1, "out of the table: nothing after the park")
    }

    // MARK: Where the demand does not end

    /// An answer for a serial the heal no longer waits on clears nothing: the demand of the request that replaced it stands,
    /// nothing parks and no plain `sub` goes, and the current search's stamp goes in the next `sub`. Catches a clear before
    /// the serial guard.
    @Test func aStaleAnswerLeavesTheDemandSet() throws {
        var lab = HealLab([Fixture.alice], spool: FakeSpool(powBits: 8, now: Fixture.wall), manualMiner: Fixture.alice)
        let alice = lab.members[0]
        let stale = try #require(alice.pendingMining.first)
        // The scope leaves the table, which cancels the search, and comes back: a fresh plain sub, a fresh demand.
        alice.heal.adopt([])
        alice.heal.adopt([Fixture.scope(for: Fixture.alice)])
        lab.run(1)
        let current = try #require(alice.heal.mining[scope])
        #expect(current.serial != stale.serial && alice.heal.state(scope)?.stampDemanded == true)
        alice.failMining(stale)
        #expect(alice.heal.state(scope)?.stampDemanded == true, "the stale answer cleared nothing")
        #expect(alice.heal.state(scope)?.parkedUntil == nil && alice.heal.mining[scope] == current)
        alice.forgetSent()
        lab.run(3)
        #expect(Self.subs(alice, naming: scope).isEmpty, "no sub names the scope while its search runs")
        alice.mine(current)
        #expect(Self.subs(alice, naming: scope).first?.pow != nil && alice.anchor(scope) != nil, "the first sub carries the stamp")
    }

    /// A search in flight when the connection drops outlives it: the next connection sends no plain `sub` for the scope
    /// while it is still mined, and the stamp, when it comes, goes in the first.
    @Test func aSearchInFlightAcrossAReconnectSendsNoPlainSub() throws {
        var lab = HealLab([Fixture.alice], spool: FakeSpool(powBits: 8, now: Fixture.wall), manualMiner: Fixture.alice)
        let alice = lab.members[0]
        let request = try #require(alice.pendingMining.first)
        alice.forgetSent()
        alice.reconnect()
        lab.run(3)
        #expect(Self.subs(alice, naming: scope).isEmpty, "no plain sub while the scope is mined")
        alice.mine(request)
        #expect(Self.subs(alice, naming: scope).first?.pow != nil && alice.anchor(scope) != nil)
        #expect(alice.mineRequests.count == 1)
    }

    // MARK: Between connections, and pushes

    /// An unmet answer with no session ends the demand and parks the scope; the next connection sends nothing for it until
    /// the park ends, then a plain `sub`.
    @Test func anUnmetAnswerBetweenConnectionsHoldsItsPark() throws {
        var lab = HealLab([Fixture.alice], spool: FakeSpool(powBits: 8, now: Fixture.wall), manualMiner: Fixture.alice)
        let alice = lab.members[0]
        let request = try #require(alice.pendingMining.first)
        alice.spool.drop(alice.connection)
        alice.session.socketClosed()
        alice.pump()
        var none: SpoolSession?
        #expect(alice.heal.stampMined(request, .overBudget(parkMilliseconds: 6 * 3_600_000), session: &none, now: alice.now))
        #expect(alice.heal.state(scope)?.stampDemanded == false)
        #expect(alice.heal.state(scope)?.parkedUntil == alice.now.monotonic + SpoolSession.minParkMilliseconds)
        alice.forgetSent()
        alice.reconnect()
        lab.advance(by: SpoolSession.minParkMilliseconds - ScopeHeal.healFloorMilliseconds)
        #expect(Self.subs(alice, naming: scope).isEmpty, "nothing for the scope while it is parked")
        lab.advance(by: ScopeHeal.healFloorMilliseconds)
        let sent = Self.subs(alice, naming: scope)
        #expect(sent.count == 1 && sent.first?.pow == nil, "a plain sub once the park ends")
    }

    /// A subscribed scope whose stampless push is refused `pow`, with no stamp to be had: the scope parks for the hint, and
    /// its next push after the park goes stampless.
    @Test func aPushRefusedPowWithNoStampToBeHadGoesStamplessAfterThePark() throws {
        let spool = FakeSpool(powBits: 8, now: Fixture.wall)
        spool.scopes[scope] = FakeSpool.Scope(bounds: ScopeFrames.bounds)
        spool.refusesEveryPushPow = true
        spool.powRetryMs = 10 * Self.minute
        var lab = HealLab([Fixture.alice], spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        #expect(alice.session.isSubscribed(scope), "the spool held the scope: a plain sub")
        alice.hold([Fixture.dm(1)])
        lab.run(2)
        #expect(Self.pushStamps(alice) == [nil], "one stampless push, refused")
        let request = try #require(alice.pendingMining.first)
        alice.failMining(request, with: .overBudget(parkMilliseconds: 20 * 3_600_000))
        #expect(alice.heal.state(scope)?.parkedUntil == lab.now.monotonic + 10 * Self.minute, "the push refusal's hint")
        lab.run(Int(10 * Self.minute / ScopeHeal.healFloorMilliseconds) - 1)
        #expect(Self.pushStamps(alice).count == 1, "nothing pushed while parked")
        lab.run(2)
        #expect(Self.pushStamps(alice) == [nil, nil], "the next push after the park goes stampless")
    }

    /// A `digest` between a push's demand and the miner's unmet answer: the spool holds the scope, so the digest ends the
    /// demand and its kept park, and the answer, whose serial still matches, finds no refusal's park and parks the shortest
    /// one. After it the scope's next push goes stampless.
    @Test func aDigestBeforeAnUnmetAnswerLeavesNoKeptParkAndTheShortestParkHolds() throws {
        let spool = FakeSpool(powBits: 8, now: Fixture.wall)
        spool.scopes[scope] = FakeSpool.Scope(bounds: ScopeFrames.bounds)
        spool.refusesEveryPushPow = true
        spool.powRetryMs = 20 * Self.minute
        var lab = HealLab([Fixture.alice], spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        alice.hold([Fixture.dm(1)])
        lab.run(2)
        let request = try #require(alice.pendingMining.first, "the refused push asked a stamp")
        #expect(alice.heal.state(scope)?.demandPark == 20 * Self.minute)
        // A digest that moved, as one does when another member pushes: the session reports only those.
        spool.inject(SpoolSessionFixture.digest(scope, value: ScopeCrypto.digestBytes(1), count: 1), into: alice.connection)
        alice.pump()
        #expect(alice.heal.state(scope)?.stampDemanded == false && alice.heal.state(scope)?.demandPark == nil, "the digest ended it")
        #expect(alice.heal.mining[scope] == request, "the search is still the one waited on")
        alice.failMining(request, with: .exhausted)
        #expect(alice.heal.state(scope)?.parkedUntil == lab.now.monotonic + SpoolSession.minParkMilliseconds, "the shortest park")
        let pushed = Self.pushStamps(alice).count
        lab.run(Int(SpoolSession.minParkMilliseconds / ScopeHeal.healFloorMilliseconds) - 1)
        #expect(Self.pushStamps(alice).count == pushed, "nothing pushed while parked")
        lab.run(2)
        #expect(Self.pushStamps(alice).count == pushed + 1 && Self.pushStamps(alice).last == .some(nil), "the next push is stampless")
    }

    /// A spool whose hello asks no bits and still refuses a push `pow`: no stamp can meet it, so the scope parks for the
    /// refusal's park, as `scopeRefused` does, and starts no demand; nothing is pushed for it until the park ends.
    @Test func aPushPowFromASpoolAskingNoBitsParksTheScopeAndStartsNoDemand() throws {
        let spool = FakeSpool(powBits: 0, now: Fixture.wall)
        spool.refusesEveryPushPow = true
        spool.powRetryMs = 10 * Self.minute
        var lab = HealLab([Fixture.alice], spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        #expect(alice.session.isSubscribed(scope))
        alice.hold([Fixture.dm(1)])
        lab.run(2)
        #expect(Self.pushStamps(alice) == [nil], "one push, refused")
        let parked = try #require(alice.heal.state(scope)?.parkedUntil, "the refusal parked the scope")
        let now = lab.now.monotonic
        #expect(parked > now + 10 * Self.minute - 2 * ScopeHeal.healFloorMilliseconds && parked <= now + 10 * Self.minute, "its hint")
        #expect(alice.heal.state(scope)?.stampDemanded == false && alice.mineRequests.isEmpty, "no demand, nothing asked")
        lab.run(Int(10 * Self.minute / ScopeHeal.healFloorMilliseconds) - 2)
        #expect(Self.pushStamps(alice).count == 1, "nothing pushed while parked")
        lab.run(2)
        #expect(Self.pushStamps(alice) == [nil, nil], "the next push after the park")
    }

    // MARK: The reset's pair

    /// The pending reset's pair: the new scope's unmet answer parks it, the old one subscribes alone on the next connection,
    /// and after the park the new scope's plain `sub` is taken once the peer has made it at the spool.
    @Test func thePairsNewScopeParksAloneAndIsTakenOnceThePeerMadeIt() throws {
        let eph = Fixture.initEph(1)
        let fresh = Fixture.scope(for: Fixture.alice, seed: 41, resetInit: eph)
        let old = Fixture.scope(for: Fixture.alice, retiring: true, seed: 40, resetInit: eph)
        let spool = FakeSpool(powBits: 8, now: Fixture.wall)
        spool.scopes[old.id] = FakeSpool.Scope(bounds: ScopeFrames.bounds)
        var lab = HealLab([Fixture.alice], scopes: { _ in [fresh, old] }, spool: spool, manualMiner: Fixture.alice)
        let alice = lab.members[0]
        let request = try #require(alice.pendingMining.first)
        #expect(request.scope == fresh.id && alice.session.isSubscribed(old.id))
        alice.failMining(request)
        #expect(alice.heal.isParked(fresh.id, now: lab.now.monotonic) && alice.heal.state(fresh.id)?.stampDemanded == false)
        alice.forgetSent()
        alice.reconnect()
        lab.run(2)
        #expect(alice.session.isSubscribed(old.id) && !alice.session.isSubscribed(fresh.id), "the old scope alone")
        #expect(Self.subs(alice, naming: fresh.id).isEmpty)
        // Bob makes the new scope with his own stamped sub.
        spool.scopes[fresh.id] = FakeSpool.Scope(bounds: ScopeFrames.bounds)
        lab.run(Int(SpoolSession.minParkMilliseconds / ScopeHeal.healFloorMilliseconds))
        let sent = Self.subs(alice, naming: fresh.id)
        #expect(sent.count == 1 && sent.first?.pow == nil, "one plain sub after the park")
        #expect(alice.anchor(fresh.id) != nil && alice.anchor(old.id) != nil, "both of the pair held")
    }
}

// One scope on two relays, here so the suite's body stays inside the lint's length.
extension ScopeHealUnmetDemandTests {
    /// One scope on two relays, both over the peer's share: each heal ends its own demand and parks, each relay costs one
    /// `sub` per park, both asks share one value in the miner, and nothing hashes.
    @Test func twoRelaysOverBudgetEachEndTheirOwnDemandAndNothingHashes() {
        let scoped = Fixture.scope(for: Fixture.alice)
        let start = SpoolNow(monotonic: 0, wall: Fixture.wall)
        var miner = SpoolMiner()
        miner.load(SpoolMinerSnapshot())
        miner.adopt([scoped])
        miner.budget.charge(SpoolMinerBudget.peerCap, relay: SpoolRelayHandle(number: 9), peer: Fixture.bob.nodeId, now: 0)
        let members = [1, 2].map { number in
            let spool = FakeSpool(powBits: 8, now: Fixture.wall)
            let relay = SpoolRelayHandle(number: number)
            let member = HealMember(Fixture.alice, spool: spool, scopes: [], at: start, minesStamps: false, relay: relay)
            // The plane lends every heal one counter, so two heals never share a serial.
            member.heal.nextSerial = Int64(number) * 1000
            member.heal.adopt([scoped])
            return member
        }
        var subTimes: [[Int64]] = [[], []]
        var clock: Int64 = 0
        var firstAnswers = 0
        while clock <= 60 * Self.minute {
            let now = SpoolNow(monotonic: clock, wall: Fixture.wall + clock)
            for member in members {
                member.spool.advance(to: now.wall)
                member.step(at: now)
            }
            let asks = members.flatMap(\.pendingMining)
            let answers = miner.take(asks.map(SpoolPlane.Mining.mine), now: now)
            if clock == 0 {
                firstAnswers = answers.count
            }
            for answer in answers {
                for member in members where member.pendingMining.contains(answer.request) {
                    member.failMining(answer.request, with: answer.answer)
                }
            }
            for (index, member) in members.enumerated() {
                let count = Self.subs(member, naming: scoped.id).count
                subTimes[index] += Array(repeating: clock, count: count - subTimes[index].count)
            }
            clock += ScopeHeal.healFloorMilliseconds
        }
        #expect(firstAnswers == 2 && miner.counts.overPeerShare >= 1, "both asks answered at once, over the peer's share")
        #expect(miner.counts.runs == 0 && miner.requests.isEmpty && miner.values.isEmpty, "nothing hashed, nothing left waiting")
        for (index, member) in members.enumerated() {
            let times = subTimes[index]
            #expect(times.count >= 11 && times.count <= 13, "relay \(index + 1): one sub per park, \(times.count)")
            #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= SpoolSession.minParkMilliseconds })
            #expect(member.heal.state(scoped.id)?.stampDemanded == false && member.heal.isParked(scoped.id, now: clock - 1))
        }
    }
}
