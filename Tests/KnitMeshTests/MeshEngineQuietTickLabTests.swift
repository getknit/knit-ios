import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// A one-sided add whose adder then writes, as two engines with the switch on (the `quiet-ticks` contract §2-§3; knit-ios
/// #66, knit-next #377): A adds B, and B, who has not accepted A, holds A's session as its quiet responder. B's ticks for
/// A's posts go in the clear, point to point once linked, its seed ack and key request wait, and nothing B sends confirms
/// A until B's user accepts the group.
@Suite struct MeshEngineQuietTickLabTests {
    private let aPeer = TestPeer(seed: 1)
    private let carol = TestPeer(seed: 3)
    private let bPeer = TestPeer(seed: 2)
    private var hop: Int64 { Router.Configuration().jitterWindowMilliseconds + 1 }

    /// A adds B by link: its intro reaches B through whatever links the lab holds.
    private func add(_ lab: EngineLab, adder: Int, added: Int) throws {
        let links = try #require(lab[added].engine.ownContactLink())
        let card = try #require(ContactCard.parse(links.url).card)
        #expect(lab[adder].engine.addContact(card, from: .link, unblock: false) == .added(bPeer.nodeId))
        lab.advance(hop)
        lab.advance(hop)
        let session = try #require(lab[added].ratchetRecords(of: aPeer).session, "the intro opened")
        #expect(!session.weAreInitiator && session.sendEpoch == 0)
        #expect(lab[added].stores.contactRequests.request(of: aPeer.nodeId) != nil)
    }

    /// B's DM-form chats to A, which is every sealed frame of B's toward A.
    private func sealedFromB(_ lab: EngineLab, _ index: Int) -> [Written] {
        lab[index].transport.written(.chat).filter { written in
            ExactKey(written.envelope.senderId) == ExactKey(bPeer.nodeId.string)
                && written.envelope.recipientId.map(ExactKey.init) == ExactKey(aPeer.nodeId.string)
        }
    }

    /// The line A (0), Carol (1), B (2), with A and B apart: B owes A a room tick, which waits for a ride, and a group tick,
    /// which batches. The batch's escalation finds B quiet toward A, so nothing is originated: the room tick goes back to
    /// its ride hold and the group tick stays owed in the clear. Linked to A, both go as cleartext ticks, point to point,
    /// and A's posts show B's ticks with nothing confirmed.
    @Test func anEscalatedBatchToAQuietAuthorGoesPointToPointInTheClear() throws {
        let lab = EngineLab([
            try EngineFixture.ratcheting(aPeer, seed: 21), EngineFixture(carol, seed: 22), try EngineFixture.ratcheting(bPeer, seed: 23),
        ])
        lab.link(0, 1)
        lab.link(1, 2)
        lab.link(0, 2)
        lab.unlink(0, 2)
        lab.look(5)
        try add(lab, adder: 0, added: 2)
        let post = try #require(lab[0].engine.postToRoom("hello, room"))
        let group = try #require(lab[0].engine.createGroup(with: [bPeer.nodeId])).id
        let message = try #require(lab[0].engine.sendGroupMessage("hello, group", to: group))
        lab.advance(hop)
        lab.advance(hop)
        #expect(lab[2].stores.messages.message(post.id) != nil && lab[2].stores.messages.message(message.id)?.body == "hello, group")
        #expect(lab[2].engine.ackSync.holds(.ride, aPeer.nodeId, ExactKey(post.id)), "the room tick waits for a ride")
        #expect(lab[2].engine.ackSync.holds(.batch, aPeer.nodeId, ExactKey(message.id)), "the group tick batches")

        lab.advance(AckSync.batchDebounceMilliseconds)
        lab.advance(hop)
        #expect(sealedFromB(lab, 2).isEmpty, "nothing sealed, the seed's ack included")
        #expect(lab[2].engine.receipts.receiptsCustodied == 0 && lab[2].engine.receipts.receiptsSealed == 0)
        let ours = lab[2].stores.custody.liveFrames(now: lab[2].clock.wallMilliseconds()).filter { carried in
            ExactKey(carried.envelope.senderId) == ExactKey(bPeer.nodeId.string) && carried.envelope.isDirect
        }
        #expect(ours.isEmpty, "our custody gained no tick")
        #expect(lab[2].engine.ackSync.holds(.ride, aPeer.nodeId, ExactKey(post.id)), "the rider went back to its hold")
        #expect(!lab[2].engine.ackSync.holds(.batch, aPeer.nodeId, ExactKey(message.id)) && lab[2].engine.ackSync.count == 2)
        #expect(lab[0].stores.messages.message(message.id)?.delivered == false)

        lab.link(0, 2)
        let ticks = try lab[2].transport.written(.receipt).filter { $0.to == aPeer.nodeId }.map { written in
            try ReceiptContent(decoding: written.envelope.payload).ackId
        }
        #expect(ticks.sorted() == [post.id, message.id].sorted(), "both in the clear, point to point, each once")
        #expect(lab[0].stores.messages.message(post.id)?.delivered == true)
        #expect(lab[0].stores.messages.message(message.id)?.delivered == true)
        #expect(sealedFromB(lab, 2).isEmpty && lab[2].ratchetRecords(of: aPeer).session?.sendEpoch == 0)
        #expect(lab[0].ratchetRecords(of: bPeer).session?.confirmed == false, "nothing confirmed A")
        #expect(lab[0].stores.intros.intro(to: bPeer.nodeId) != nil, "A's intro still waits")
        #expect(!lab[2].engine.mayAnswer(aPeer.nodeId))
    }

    /// B misses A's seed: its keyless frames from A ask nothing while B is quiet toward A, and spend none of the budget, so
    /// the first one after B accepts the group asks, and A's answer opens every frame.
    @Test func aQuietMemberAsksForNoKeyUntilItAcceptsTheGroup() throws {
        let lab = EngineLab([try EngineFixture.ratcheting(aPeer, seed: 21), try EngineFixture.ratcheting(bPeer, seed: 22)])
        lab.link(0, 1)
        lab.advance(hop)
        try add(lab, adder: 0, added: 1)
        lab.hold(from: 0, to: 1)
        let group = try #require(lab[0].engine.createGroup(with: [bPeer.nodeId])).id
        var ids = try (1...3).map { try #require(lab[0].engine.sendGroupMessage("message \($0)", to: group)).id }
        // The seed is lost on the link: only the group frames reach B.
        lab.release(from: 0, to: 1) { carried in
            carried.filter { item in
                guard case .frame(let written) = item else {
                    return false
                }
                return written.envelope.group != nil
            }
        }
        lab.advance(hop)
        #expect(lab[1].engine.dropped[.groupRatchetNoKey] == 3)
        let now = lab[1].clock.wallMilliseconds()
        let floors = lab[1].engine.groupRatchet.floors(in: group, for: aPeer.nodeId, now: now)
        #expect(lab[1].engine.groupCounts.groupKeyRequestsSent == 0 && sealedFromB(lab, 1).isEmpty, "no request")
        #expect(floors.lastKeyRequestAt == nil && floors.undecryptableIds == 3, "and none of the budget spent")
        #expect(lab[1].ratchetRecords(of: aPeer).session?.sendEpoch == 0)
        #expect(lab[0].ratchetRecords(of: bPeer).session?.confirmed == false, "nothing confirmed A")
        #expect(lab[0].stores.intros.intro(to: bPeer.nodeId) != nil, "A's intro still waits")
        #expect(lab[1].stores.groups.group(group) != nil)

        lab[1].engine.accept(group)
        ids.append(try #require(lab[0].engine.sendGroupMessage("message 4", to: group)).id)
        lab.advance(hop)
        lab.advance(hop)
        #expect(lab[1].engine.groupCounts.groupKeyRequestsSent == 1, "the next frame asks")
        #expect(ids.map { lab[1].stores.messages.message($0)?.body } == ["message 1", "message 2", "message 3", "message 4"])
        #expect(lab[0].ratchetRecords(of: bPeer).session?.confirmed == true, "the request, a seal of B's, confirmed A")
    }

    /// A's seed re-sends to a quiet B back off (the contract §3, revision 4; ADR 2026-12.a4f2): A and B stay linked for 16
    /// hours, A's 60-second re-offer asking each time, and B never acknowledges. After the mint's copy and the first
    /// re-send, each copy waits out the floor the last one set, 15, 30, 60, 120, 240 and then 480 minutes, where a flat floor
    /// sent one every 15 minutes, so A's custody holds eight copies, not sixty-odd. Once B accepts the group, B acks the
    /// seed it holds at once (revision 6), A confirms, and the copies stop.
    @Test func seedReSendsToAQuietMemberBackOffAndStopOnceItAcks() throws {
        let lab = EngineLab([try EngineFixture.ratcheting(aPeer, seed: 21), try EngineFixture.ratcheting(bPeer, seed: 22)])
        lab.link(0, 1)
        lab.advance(hop)
        let group = try #require(lab[0].engine.createGroup(with: [bPeer.nodeId])).id
        _ = try #require(lab[0].engine.sendGroupMessage("hello", to: group))
        lab.advance(hop)
        let minute: Int64 = 60_000
        var copies: [Int64] = []
        func step(_ milliseconds: Int64) {
            let before = lab[0].chats(to: bPeer).count
            lab.advance(milliseconds)
            copies += Array(repeating: lab[0].clock.wallMilliseconds(), count: lab[0].chats(to: bPeer).count - before)
        }
        copies = Array(repeating: lab[0].clock.wallMilliseconds(), count: lab[0].chats(to: bPeer).count)
        #expect(copies.count == 1, "the mint's seed")
        for _ in 0..<(16 * 60) {
            step(minute)
        }
        #expect(sealedFromB(lab, 1).isEmpty && lab[1].ratchetRecords(of: aPeer).session?.sendEpoch == 0, "B stayed quiet")
        #expect(copies.count == 8, "the mint's copy and seven re-sends in 16 hours")
        let gaps = zip(copies.dropFirst(2), copies.dropFirst()).map { ($0 - $1) / minute }
        // Each gap is its floor, or up to the re-offer's minute past it.
        let floors: [Int64] = [15, 30, 60, 120, 240, 480]
        #expect(zip(gaps, floors).allSatisfy { gap, floor in gap >= floor && gap <= floor + 1 }, "gaps \(gaps)")
        let live = lab[0].stores.custody.liveFrames(now: lab[0].clock.wallMilliseconds()).filter { carried in
            carried.envelope.recipientId.map(ExactKey.init) == ExactKey(bPeer.nodeId.string)
        }
        #expect(live.count == copies.count, "A's custody holds each copy, and no more")

        lab[1].engine.accept(group)
        let accepted = copies.count
        step(hop)
        #expect(copies.count == accepted, "no copy of A's needed")
        #expect(lab[0].stores.groupRatchet.keySend(group, member: bPeer.nodeId)?.ackedEpoch == 1, "acknowledged at the accept")
        #expect(lab[0].ratchetRecords(of: bPeer).session?.confirmed == true)
        #expect(lab[0].engine.groupFloors.seeds[GroupSendFloors.Key(group, bPeer.nodeId)]?.sends == 1, "the ack dropped the back-off")
        for _ in 0..<(16 * 6) {
            step(10 * minute)
        }
        #expect(copies.count == accepted, "and the copies stopped")
    }
}
