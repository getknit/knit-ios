import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// An unmet stamp demand through the plane, its miner and two engines (ADR 2026-11.adrq, amended after the 2026-11-28
/// trial): the trial's case, where a peer makes the scope while this phone is over its share, a spool that refuses every
/// `sub` for hours, the day's two stamps spent, and a miner whose load never commits. Each scope costs one `sub` per park,
/// the miner answers every later ask from its cache or its budget, and nothing hashes twice.
@Suite struct SpoolUnmetDemandLabTests {
    private static let alice = SpoolEngineLabTests.alice
    private static let bob = SpoolEngineLabTests.bob
    private static let minute = SpoolEngineLabTests.minute

    private static func subs(_ lab: SpoolLab, _ index: Int, naming scope: SpoolID) -> [ScopeSub] {
        lab.sent[index].flatMap { record -> [ScopeSub] in
            guard case .sub(let sub) = record else {
                return []
            }
            return sub.subs.filter { $0.scope == scope.bytes }
        }
    }

    /// Notes the instant each `sub` naming `scope` that node `index` sent since the last note went out, on its monotonic
    /// clock.
    private static func note(_ lab: SpoolLab, _ index: Int, _ scope: SpoolID, _ times: inout [Int64], _ seen: inout Int) {
        let count = subs(lab, index, naming: scope).count
        times += Array(repeating: lab[index].clock.monotonicMilliseconds(), count: count - seen)
        seen = count
    }

    /// Whether consecutive instants in `times` are never closer than `gap`.
    private static func spaced(_ times: [Int64], by gap: Int64) -> Bool {
        zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= gap }
    }

    /// The trial (2026-11-28): Bob is over his share for Alice (a killed run's reservation, planted), so the spool's `pow`
    /// for his `sub` is answered over budget; Alice, who can mine, makes the scope with her stamped `sub` and leaves a DM.
    /// Bob parks at most an hour, and after the park his `sub`, with no `pow` on the wire, is taken and he pulls her DM, with
    /// no search of his own.
    @Test func aPeerMakesTheScopeWhileWeAreOverBudgetAndOurPlainSubTakesItAfterThePark() throws {
        let lab = try SpoolEngineLabTests.greeted(spool: FakeSpool(powBits: 8, now: EngineFixture.start))
        let bobEngine = lab[1].engine
        lab.planes[1].loadMiner(engine: bobEngine, now: bobEngine.spoolNow)
        lab.planes[1].miner.budget.charge(
            SpoolMinerBudget.peerCap, relay: lab.relay, peer: Self.alice.nodeId, now: bobEngine.spoolNow.monotonic)
        lab.connect(1)
        lab.run(2)
        let scope = try #require(lab.scopes(1).first)
        let miner = { lab.planes[1].miner }
        #expect(miner().counts.overPeerShare >= 1 && lab.spool.scopes[scope.id] == nil, "refused pow, answered over budget")
        let now = lab[1].clock.monotonicMilliseconds()
        let parked = try #require(lab.heal(1)?.state(scope.id)?.parkedUntil)
        #expect(parked <= now + SpoolSession.maxParkMilliseconds, "at most an hour, never the share's day")

        let text = try SpoolEngineLabTests.send(lab, 0, 1, "made the scope")
        lab.connect(0)
        lab.run(4)
        #expect(lab.spool.scopes[scope.id] != nil && Self.subs(lab, 0, naming: scope.id).contains { $0.pow != nil }, "Alice made it")
        #expect(lab[1].stores.messages.message(text) == nil)

        lab.forgetSent(1)
        lab.run(Int((parked - lab[1].clock.monotonicMilliseconds()) / ScopeHeal.healFloorMilliseconds) + 6)
        let after = Self.subs(lab, 1, naming: scope.id)
        #expect(after.count == 1 && after.first?.pow == nil, "one sub after the park, with no pow on the wire")
        #expect(lab[1].stores.messages.message(text)?.body == "made the scope", "Bob pulled Alice's DM")
        #expect(miner().counts.runs == 0, "Bob never hashed")
        #expect(lab.heal(1)?.state(scope.id)?.stampDemanded == false)
    }

    /// Hours against a hostile spool: every `sub` and push refused `pow`, stamp or not, while the connection comes back
    /// asking 20, 22, 24 and 20 bits, the tick every 5 s for 3 h. Each node's `sub`s for the scope are one per park, never
    /// two inside the shortest park; one search per node, every later ask answered from the cache; the spend within the
    /// peer's and the relay's shares. A demand cleared with no park would send one per heal floor.
    @Test func aSpoolRefusingEverySubForHoursCostsOneSubPerParkAndOneSearch() throws {
        let spool = FakeSpool(powBits: 20, now: EngineFixture.start)
        spool.refusesEveryStampedSub = true
        spool.refusesEveryPushPow = true
        let lab = try SpoolEngineLabTests.greeted(spool: spool)
        lab.holdsRuns = true
        let nodes = [0, 1]
        let scopes = try nodes.map { node in try #require(lab.scopes(node).first?.id) }
        let start = lab[0].clock.monotonicMilliseconds()
        var times: [[Int64]] = [[], []]
        var seen = [0, 0]
        let phase = 45 * Self.minute
        for (index, bits) in [20, 22, 24, 20].enumerated() {
            spool.powBits = bits
            for node in nodes {
                if index > 0 {
                    lab.disconnect(node)
                }
                lab.connect(node)
                Self.note(lab, node, scopes[node], &times[node], &seen[node])
            }
            let end = lab[0].clock.monotonicMilliseconds() + phase
            while lab[0].clock.monotonicMilliseconds() < end {
                for node in nodes {
                    while lab.endRun(node, .exhausted(tried: SpoolPow.maxTries)) != nil {
                        // Every run comes up empty: the value is settled for the day.
                    }
                }
                lab.advance(ScopeHeal.healFloorMilliseconds)
                for node in nodes {
                    Self.note(lab, node, scopes[node], &times[node], &seen[node])
                }
            }
        }
        let elapsed = lab[0].clock.monotonicMilliseconds() - start
        let park = SpoolSession.minParkMilliseconds
        for node in nodes {
            let scope = scopes[node]
            let peer = (node == 0 ? Self.bob : Self.alice).nodeId
            let miner = lab.planes[node].miner
            let now = lab[node].clock.monotonicMilliseconds()
            let count = times[node].count
            #expect(count <= Int(elapsed / park) + 1, "node \(node): at most one sub per park, \(count)")
            #expect(count >= Int(elapsed / (park + 2 * ScopeHeal.healFloorMilliseconds)) - 2, "node \(node): never dark, \(count)")
            #expect(Self.spaced(times[node], by: park), "node \(node): never two inside the shortest park")
            #expect(Self.subs(lab, node, naming: scope).allSatisfy { $0.pow == nil })
            #expect(miner.counts.runs == 1 && miner.counts.fromCache >= count - 2, "node \(node): one search, then the cache")
            #expect(miner.budget.spent(peer: peer, now: now) <= SpoolMinerBudget.peerCap)
            #expect(miner.budget.spent(relay: lab.relay, now: now) <= SpoolMinerBudget.relayCap)
        }
    }

    /// A phase the budget checks can fail (security's review): every stamped `sub` is refused `pow` while the spool comes
    /// back asking one bit more than the stamp in hand meets, so each change of bits is a cache miss. The first change runs
    /// a second search; the next meets the day's two stamps and runs none. Then the cap ends the demand and plain `sub`s follow
    /// at the park's cadence. The bits are low so that each run hashes for real: one past what the last stamp met is a sure
    /// miss at any depth, and 22 and 24 bits would cost a debug test 2^22 and 2^24 hashes.
    @Test func deeperBitsAfterARefusedStampMineOncePerMissAndNeverPastTheDaysTwo() throws {
        let spool = FakeSpool(powBits: 8, now: EngineFixture.start)
        spool.refusesEveryStampedSub = true
        let lab = try SpoolEngineLabTests.greeted(spool: spool)
        lab.connect(1)
        let scope = try #require(lab.scopes(1).first).id
        let miner = { lab.planes[1].miner }
        let met = { () -> Int in miner().cache.entries.values.compactMap(\.found).map(\.bits).max() ?? 0 }
        #expect(miner().counts.runs == 1 && met() >= 8, "the first search found one")
        var asked: [Int] = []
        for _ in 0..<2 {
            asked.append(met() + 1)
            lab.disconnect(1)
            spool.powBits = asked[asked.count - 1]
            lab.connect(1)
            lab.run(Int(SpoolSession.minParkMilliseconds / ScopeHeal.healFloorMilliseconds) + 2)
        }
        let heal = try #require(lab.heal(1))
        #expect(miner().counts.runs == 2, "one more run for the first miss, none past the day's two: \(asked)")
        #expect(heal.state(scope)?.minedToday == ScopeHeal.maxStampsPerDay && heal.counts.stampsCapped >= 1)
        #expect(Self.subs(lab, 1, naming: scope).count { $0.pow != nil } == ScopeHeal.maxStampsPerDay)
        let now = lab[1].clock.monotonicMilliseconds()
        let spent = miner().budget.spent(peer: Self.alice.nodeId, now: now)
        #expect(spent > 0 && spent <= SpoolMinerBudget.peerCap && spent == miner().budget.spent(relay: lab.relay, now: now))

        var times: [Int64] = []
        var seen = Self.subs(lab, 1, naming: scope).count
        for _ in 0..<(60 * Self.minute / ScopeHeal.healFloorMilliseconds) {
            lab.advance(ScopeHeal.healFloorMilliseconds)
            Self.note(lab, 1, scope, &times, &seen)
        }
        let parks = Int(60 * Self.minute / SpoolSession.minParkMilliseconds)
        #expect(times.count >= parks - 1 && times.count <= parks + 1, "one plain sub per park after the cap: \(times.count)")
        #expect(Self.spaced(times, by: SpoolSession.minParkMilliseconds))
        #expect(Self.subs(lab, 1, naming: scope).count { $0.pow != nil } == ScopeHeal.maxStampsPerDay, "no stamp after the cap")
        #expect(miner().counts.runs == 2 && lab.heal(1)?.state(scope)?.minedToday == ScopeHeal.maxStampsPerDay)
    }

    /// A refused stamp to the cap: the stamped `sub` refused `pow` parks for its refusal's park, the re-ask is answered from
    /// the cache and counts toward the day's two, refused again, and the third demand meets the cap with no search. The cap
    /// ends the demand, and plain `sub`s follow at the park's cadence.
    @Test func aRefusedStampToTheCapEndsTheDemandAndPlainSubsFollow() throws {
        let spool = FakeSpool(powBits: 8, now: EngineFixture.start)
        spool.refusesEveryStampedSub = true
        spool.powRetryMs = 10 * Self.minute
        let lab = try SpoolEngineLabTests.greeted(spool: spool)
        lab.connect(1)
        let scope = try #require(lab.scopes(1).first)
        var times: [Int64] = []
        // The first stamp goes in the same instant as the plain sub it answers.
        var seen = Self.subs(lab, 1, naming: scope.id).count
        for _ in 0..<(120 * Self.minute / ScopeHeal.healFloorMilliseconds) {
            lab.advance(ScopeHeal.healFloorMilliseconds)
            Self.note(lab, 1, scope.id, &times, &seen)
        }
        let sent = Self.subs(lab, 1, naming: scope.id)
        let miner = lab.planes[1].miner
        #expect(sent.count { $0.pow != nil } == ScopeHeal.maxStampsPerDay, "two stamps a day")
        #expect(miner.counts.runs == 1 && miner.counts.fromCache == 1, "one search; the re-ask came from the cache")
        let heal = try #require(lab.heal(1))
        #expect(heal.counts.stampsCapped >= 2 && heal.state(scope.id)?.stampDemanded == false, "the cap ended the demand")
        let plain = sent.drop { $0.pow == nil }.drop { $0.pow != nil }
        #expect(plain.count >= 8 && plain.allSatisfy { $0.pow == nil }, "plain subs after the cap: \(plain.count)")
        #expect(times.count >= 9 && Self.spaced(times, by: 10 * Self.minute), "every later sub waits out the refusal's 10 min")
    }

    /// A miner whose load never commits answers every ask over budget with the shortest park: the scope costs one plain
    /// `sub` per park, the load is tried at most once per 300 s, and nothing hashes.
    @Test func anUnloadedMinerWhoseLoadKeepsFailingCostsOnePlainSubPerPark() throws {
        let memory = MeshStores.inMemory()
        let refusing = RefusingMinerLoads(memory.spoolMiner, refusals: 1000, unit: memory.transactor)
        let lab = try SpoolEngineLabTests.greeted(
            spool: FakeSpool(powBits: 8, now: EngineFixture.start), bobStores: memory.replacing(spoolMiner: refusing))
        lab.connect(1)
        let scope = try #require(lab.scopes(1).first)
        var times: [Int64] = []
        var seen = 0
        Self.note(lab, 1, scope.id, &times, &seen)
        let hour = 60 * Self.minute
        for _ in 0..<(hour / ScopeHeal.healFloorMilliseconds) {
            lab.advance(ScopeHeal.healFloorMilliseconds)
            Self.note(lab, 1, scope.id, &times, &seen)
        }
        let parks = Int(hour / SpoolSession.minParkMilliseconds)
        let miner = lab.planes[1].miner
        #expect(times.count >= parks && times.count <= parks + 2, "the first, then one sub per park: \(times.count)")
        #expect(Self.spaced(times, by: SpoolSession.minParkMilliseconds))
        #expect(Self.subs(lab, 1, naming: scope.id).allSatisfy { $0.pow == nil })
        #expect(refusing.loads >= 2 && refusing.loads <= parks + 2, "a load per 300 s at most: \(refusing.loads)")
        #expect(miner.counts.runs == 0 && !miner.loaded && miner.counts.unloaded >= parks - 1)
    }
}
