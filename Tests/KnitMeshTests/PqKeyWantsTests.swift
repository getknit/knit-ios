import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The `pqkeys` want table (the `pqxdh` contract, §5, revisions 1, 6 and 8; ADR 2026-12.w2fp, phase 2b): its cap, which
/// refuses and evicts nothing, the grace and the cooldown, who is asked, widening one neighbour at a time, and how a want
/// ends.
@Suite struct PqKeyWantsTests {
    private let me = fixtureNodeId(1)
    private let author = fixtureNodeId(2)
    private let holders = (10..<14).map { fixtureNodeId($0) }
    private let grace = PqKeyWants.graceMilliseconds
    private let cooldown = PqKeyWants.cooldownMilliseconds

    /// The `n`th of many distinct node ids.
    private func nodeId(_ n: Int) -> NodeId {
        guard let id = NodeId(bytes: [0xCD, UInt8(n >> 8), UInt8(n & 0xFF)] + Array(repeating: 0, count: 13)) else {
            fatalError("any 16 bytes are a node id")
        }
        return id
    }

    @Test func aFullTableRefusesANewWantAndEvictsNone() {
        var wants = PqKeyWants()
        for n in 0..<PqKeyWants.maxWants {
            let result1 = wants.want(nodeId(n), atLeast: 5, reason: .keepSet, now: 0)
            #expect(result1 == .added)
        }
        let result2 = wants.want(nodeId(999), atLeast: 5, reason: .keepSet, now: 1)
        #expect(result2 == .refused)
        #expect(wants.refused == 1 && wants.peers.count == PqKeyWants.maxWants && !wants.peers.contains(nodeId(999)))
        #expect(wants.peers.first == nodeId(0), "the oldest, still inside its cooldown, stays")
        let result3 = wants.want(nodeId(0), atLeast: 9, reason: .keepSet, now: 2)
        #expect(result3 == .refreshed, "one already held is renewed")
        #expect(wants.version(of: nodeId(0)) == 9)
    }

    @Test func strangersTakeAShareOfTheTableAlone() {
        var wants = PqKeyWants()
        for n in 0..<PqKeyWants.maxStrangerWants {
            let result4 = wants.want(nodeId(n), atLeast: 1, reason: .refusedClassicalInit, now: 0)
            #expect(result4 == .added)
        }
        let result5 = wants.want(nodeId(500), atLeast: 1, reason: .refusedClassicalInit, now: 0)
        #expect(result5 == .refused)
        let result6 = wants.want(nodeId(501), atLeast: 1, reason: .keepSet, now: 0)
        #expect(result6 == .added, "a contact still has room")
        // A keep-set raise of a stranger's want makes it the keep set's, which frees a stranger's place.
        let result7 = wants.want(nodeId(0), atLeast: 1, reason: .keepSet, now: 0)
        #expect(result7 == .refreshed)
        let result8 = wants.want(nodeId(500), atLeast: 1, reason: .refusedClassicalInit, now: 0)
        #expect(result8 == .added)
    }

    /// Revision 8: a refused classical init raises one want for a locked stranger, asked under the same rules.
    @Test func aRefusedInitRaisesOneWantAskedAsAnyOther() {
        var wants = PqKeyWants()
        let result9 = wants.want(author, atLeast: 7, reason: .refusedClassicalInit, now: 0)
        #expect(result9 == .added)
        let result10 = wants.want(author, atLeast: 7, reason: .refusedClassicalInit, now: 10)
        #expect(result10 == .refreshed, "one want, never two")
        #expect(wants.peers == [author])
        let result11 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace)
        #expect(result11[author] == [PqWant(nodeId: author.string, version: 7)])
        let result12 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + cooldown - 1)
        #expect(result12.isEmpty, "the same cooldown")
        wants.sweep(now: PqKeyWants.expiryMilliseconds + 11, owed: [])
        #expect(wants.peers.isEmpty, "the same expiry")
    }

    @Test func theFirstAskWaitsOutTheGraceAndEachNextTheCooldown() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        let result13 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace - 1)
        #expect(result13.isEmpty, "the flood's time")
        let result14 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace)
        #expect(result14.keys.sorted() == [author])
        // A raise renews the life but not the cooldown, and an ask renews neither.
        wants.want(author, atLeast: 3, reason: .keepSet, now: grace + 1)
        let result15 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + cooldown - 1)
        #expect(result15.isEmpty)
        let result16 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + cooldown)
        #expect(result16.keys.sorted() == [author])
    }

    /// Revision 6: a linked author is asked alone twice, then one `CAP_PQ` neighbour joins each ask, a different one each
    /// time, never all of them at once.
    @Test func aLinkedAuthorIsAskedAloneTwiceThenOneHolderMorePerAsk() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        let linked = Set([author] + holders)
        var asked: [[NodeId]] = []
        for round in 0..<6 {
            let now = grace + Int64(round) * PqKeyWants.maxCooldownMilliseconds
            let plan = wants.plan(me: me, linked: linked, kept: holders + [author], others: [], keepSet: [author], now: now)
            asked.append(plan.keys.sorted())
        }
        #expect(asked[0] == [author] && asked[1] == [author], "the author alone for its first two")
        var joined: [NodeId] = []
        for round in asked.dropFirst(2) {
            #expect(round.count == 2 && round.contains(author), "the author and one holder: \(round)")
            joined += round.filter { $0 != author }
        }
        #expect(Set(joined).count == holders.count, "a different holder each ask until every one was asked once")
    }

    @Test func anUnlinkedAuthorsWantGoesToOneHolderPerAskAndTheCycleStartsAgain() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        var asked: [NodeId] = []
        for round in 0..<(holders.count * 2) {
            let now = grace + Int64(round) * PqKeyWants.maxCooldownMilliseconds
            let plan = wants.plan(me: me, linked: Set(holders), kept: holders, others: [], keepSet: [author], now: now)
            #expect(plan.count == 1, "one neighbour an ask")
            asked += plan.keys
        }
        #expect(Set(asked.prefix(holders.count)) == Set(holders))
        #expect(Array(asked.suffix(holders.count)) == Array(asked.prefix(holders.count)), "the same order the second time round")
    }

    @Test func theHoldersOrderIsSpreadByAskerSoAskersAroundOneHolderDoNotAllPickIt() {
        let firsts = Set(
            (20..<28).map { n -> NodeId? in
                var wants = PqKeyWants()
                wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
                return wants.plan(me: fixtureNodeId(n), linked: Set(holders), kept: holders, others: [], keepSet: [author], now: grace).keys
                    .first
            })
        #expect(firsts.count > 1, "eight askers pick more than one first holder: \(firsts)")
    }

    @Test func aWantWithNobodyToAskIsNotAskedAndKeepsItsTurn() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        let result17 = wants.plan(me: me, linked: [], kept: [], others: [], keepSet: [author], now: grace)
        #expect(result17.isEmpty)
        let result18 = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + 1)
        #expect(result18.keys.sorted() == [author], "asked once someone is")
    }

    @Test func aWantEndsWhenAFrameAtItsVersionPinsAndNotBelow() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 10, reason: .keepSet, now: 0)
        wants.satisfied(author, version: 9)
        #expect(wants.peers == [author], "a lower version leaves it")
        wants.satisfied(author, version: 10)
        #expect(wants.peers.isEmpty)
    }

    @Test func askingNeverEndsAWantOnlyItsExpiryDoes() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        var now = grace
        while now < PqKeyWants.expiryMilliseconds {
            _ = wants.plan(me: me, linked: [author], kept: holders, others: [], keepSet: [author], now: now)
            now += cooldown
        }
        #expect(wants.peers == [author], "asked all along, and still wanted")
        let result19 = wants.sweep(now: PqKeyWants.expiryMilliseconds, owed: [])
        #expect(result19 == 0)
        let result20 = wants.sweep(now: PqKeyWants.expiryMilliseconds + 1, owed: [])
        #expect(result20 == 1, "nothing raised it again")
    }

    @Test func aRequestCarriesTheWantsVersionAndTheOldestFirst() {
        var wants = PqKeyWants()
        let other = fixtureNodeId(3)
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        wants.want(other, atLeast: 4, reason: .keepSet, now: 0)
        let plan = wants.plan(me: me, linked: [], kept: [holders[0]], others: [], keepSet: [author, other], now: grace)
        #expect(plan[holders[0]] == [PqWant(nodeId: author.string, version: 3), PqWant(nodeId: other.string, version: 4)])
    }

    /// An unanswerable want asked at every 60 s pass for an hour: the cooldown doubles from 30 s to its 15 minutes, so
    /// about seven asks, the gaps never shrinking and never past 15 minutes and a pass.
    @Test func anUnanswerableWantBacksOffToItsCeiling() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        var asked: [Int64] = []
        var now: Int64 = 0
        while now <= 3_600_000 {
            if !wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: now).isEmpty {
                asked.append(now)
            }
            // The heal's re-raise every 15 minutes renews the life and never the cooldown.
            if now.isMultiple(of: 900_000) {
                wants.want(author, atLeast: 3, reason: .keepSet, now: now)
            }
            now += 60_000
        }
        let gaps = zip(asked.dropFirst(), asked).map { $0 - $1 }
        #expect(asked.count <= 9, "within the backoff: \(asked)")
        #expect(zip(gaps.dropFirst(), gaps).allSatisfy { $0 >= $1 }, "the gaps never shrink: \(gaps)")
        #expect(gaps.allSatisfy { $0 <= PqKeyWants.maxCooldownMilliseconds + 60_000 }, "and never pass 15 minutes and a pass")
        #expect(3_600_000 - (asked.last ?? 0) <= PqKeyWants.maxCooldownMilliseconds + 60_000, "still asked, at the ceiling")
    }

    @Test func aHigherVersionStartsTheCooldownOverAndAnEqualRaiseDoesNot() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        for step in [grace, grace + cooldown, grace + 3 * cooldown] {
            let asked = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: step)
            #expect(!asked.isEmpty, "asked at \(step)")
        }
        // The next is due 4 cooldowns on; an equal raise leaves it there.
        wants.want(author, atLeast: 3, reason: .keepSet, now: grace + 3 * cooldown + 1)
        let early = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + 4 * cooldown)
        #expect(early.isEmpty)
        wants.want(author, atLeast: 4, reason: .keepSet, now: grace + 4 * cooldown)
        let reset = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + 4 * cooldown)
        #expect(reset[author] == [PqWant(nodeId: author.string, version: 4)], "a higher version is asked one cooldown on")
    }

    @Test func keepSetHoldersAreAskedBeforeAnyStranger() {
        var wants = PqKeyWants()
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        let kept = Array(holders.prefix(2))
        let strangers = Array(holders.suffix(2))
        var asked: [NodeId] = []
        for round in 0..<4 {
            let now = grace + Int64(round) * PqKeyWants.maxCooldownMilliseconds
            asked += wants.plan(me: me, linked: Set(holders), kept: kept, others: strangers, keepSet: [author], now: now).keys
        }
        #expect(Set(asked.prefix(2)) == Set(kept), "the keep set's first: \(asked)")
        #expect(Set(asked.suffix(2)) == Set(strangers), "a stranger only once they are used up")
    }

    @Test func aWantGoesOnlyWhenNoneOfItsReasonsHolds() {
        var wants = PqKeyWants()
        let other = fixtureNodeId(3)
        wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        wants.want(author, atLeast: 3, reason: .refusedClassicalInit, now: 0)
        wants.want(other, atLeast: 3, reason: .keepSet, now: 0)
        // An un-accept of both: the keep set's reason goes; revision 8's stands for the author.
        wants.prune { _, reason in reason == .refusedClassicalInit }
        #expect(wants.peers == [author])
        // A block: nothing holds.
        wants.prune { _, _ in false }
        #expect(wants.peers.isEmpty)
    }
}
