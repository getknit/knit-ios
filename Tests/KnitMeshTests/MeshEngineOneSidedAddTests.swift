import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A one-sided add between two iPhones, each its own engine with the switch on (ADR 2026-11.a25p; the `one-sided-adds`
/// contract §2-§5): A adds B, B sees a request and stays silent, A's session waits, and B's add answers it, whether B's
/// phone kept the debt in memory, restarted, or lost the session. Beside it, the receipt check the contract asks for: a
/// stranger's DM still confirms its sender through B's sealed receipt, so holding the answer wedges no conversation.
@Suite struct MeshEngineOneSidedAddTests {
    private let aPeer = TestPeer(seed: 1)
    private let bPeer = TestPeer(seed: 2)
    private static let hour: Int64 = 3_600_000
    private var now: Int64 { EngineFixture.start }

    /// A and B, each with its profile at version 3, each holding the other's cleartext profile, prekey and bits: they met on
    /// the mesh and neither has added the other.
    private func pair(
        _ first: TestPeer? = nil, _ second: TestPeer? = nil, bStores: MeshStores? = nil, bKeychain: KeptSecretStore? = nil
    ) throws -> (EngineFixture, EngineFixture) {
        let (aSide, bSide) = (first ?? aPeer, second ?? bPeer)
        let adder = try EngineFixture.ratcheting(aSide, stores: .inMemory(ownProfile: OwnProfile(name: "A", version: 3)), seed: 7)
        let added = try EngineFixture.ratcheting(
            bSide, stores: bStores ?? .inMemory(ownProfile: OwnProfile(name: "B", version: 3)), keychain: bKeychain, seed: 11)
        let aProfile = try #require(adder.engine.ownProfile())
        let bProfile = try #require(added.engine.ownProfile())
        added.deliver(TestFrame(wire: aProfile.wire, envelope: aProfile.envelope), from: aSide)
        adder.deliver(TestFrame(wire: bProfile.wire, envelope: bProfile.envelope), from: bSide)
        for fixture in [adder, added] {
            fixture.transport.clear()
            _ = fixture.engine.drainEvents()
        }
        return (adder, added)
    }

    /// Hands `to` every signed DM-form frame `from` wrote to it, each once, and clears what `from` wrote. Answers how many.
    @discardableResult
    private func carry(_ from: EngineFixture, to: EngineFixture) -> Int {
        let frames = EngineFixture.once(from.transport.written(.chat)).filter { written in
            written.envelope.recipientId == to.me.nodeId.string && !written.wire.sig.isEmpty
        }
        for frame in frames {
            to.deliver(TestFrame(wire: frame.wire, envelope: frame.envelope), from: from.me)
        }
        from.transport.clear()
        return frames.count
    }

    private func confirmed(_ fixture: EngineFixture, with peer: TestPeer) -> Bool {
        fixture.ratchetRecords(of: peer).session?.confirmed == true
    }

    /// A's link of B (`MeshEngineContactTests`, the order's two-engine case): B records a request and sends nothing back,
    /// its heal included, so A stays unconfirmed; B's Add answers, A confirms, A's intro settles and B's request clears.
    @Test func aOneSidedLinkAddRaisesARequestAndBsAddConfirmsBoth() throws {
        let (adder, added) = try pair()
        #expect(adder.engine.addContact(try card(of: added), from: .link, unblock: false) == .added(bPeer.nodeId))
        #expect(carry(adder, to: added) == 1, "one intro")
        #expect(added.stores.contactRequests.request(of: aPeer.nodeId) != nil)
        #expect(added.engine.drainEvents().contains(.contactRequested(aPeer.nodeId)))
        #expect(carry(added, to: adder) == 0, "no answer")
        added.advance(MeshConfiguration().healMilliseconds)
        #expect(carry(added, to: adder) == 0, "nor from the heal's fan-out")
        #expect(!confirmed(adder, with: bPeer) && adder.stores.intros.intro(to: bPeer.nodeId) != nil)

        added.engine.accept(aPeer.nodeId.string)
        #expect(added.stores.contactRequests.request(of: aPeer.nodeId) == nil)
        #expect(carry(added, to: adder) == 1, "the answer")
        #expect(confirmed(adder, with: bPeer) && confirmed(added, with: aPeer), "both confirmed")
        #expect(adder.stores.intros.intro(to: bPeer.nodeId) == nil, "A's intro settled")
        #expect(adder.stores.contactRequests.requests().isEmpty, "B's answer is no request")

        // The intro left the fan-out's dedupe alone, as Kotlin's does: A's next heal seals its profile to B once, which
        // carries the photo B's request held back.
        adder.advance(MeshConfiguration().healMilliseconds)
        #expect(carry(adder, to: added) == 1, "one sealed profile after the confirm")
        adder.advance(MeshConfiguration().healMilliseconds)
        #expect(carry(adder, to: added) == 0, "and no more")
    }

    /// B's phone restarts between the intro and the Add: the debt in memory is gone, the request kept, and B's Add answers on
    /// the session it holds.
    @Test func afterARestartBsAddAnswersOnTheHeldSession() throws {
        let bStores = MeshStores.inMemory(ownProfile: OwnProfile(name: "B", version: 3))
        let keychain = KeptSecretStore(bPeer.keys.storedForm)
        let (adder, added) = try pair(bStores: bStores, bKeychain: keychain)
        #expect(adder.engine.addContact(try card(of: added), from: .link, unblock: false) == .added(bPeer.nodeId))
        carry(adder, to: added)
        #expect(bStores.contactRequests.request(of: aPeer.nodeId) != nil)

        let restarted = try EngineFixture.ratcheting(bPeer, stores: bStores, keychain: keychain, wall: now + 60_000, seed: 13)
        restarted.transport.clear()
        restarted.engine.accept(aPeer.nodeId.string)
        #expect(carry(restarted, to: adder) == 1)
        #expect(confirmed(adder, with: bPeer))
    }

    /// B lost the session with A and the answer it owed (the session forgotten, then a restart, the identity item kept),
    /// while A's request stood. A records no request from B, and carried both ways the pair confirm on one root in either
    /// node-id order: B's quiet responder session never kept A's init in the identity's item, so A's copies under it are
    /// not read as a lost session's (ADR 2026-10.wcex, amended by ADR 2026-11.a25p). Before the amendment, A winning the
    /// race deadlocked the pair.
    @Test(arguments: [false, true])
    func withNoSessionBsAddRegistersAnIntroAndBothConvergeOnOneRoot(swapped: Bool) throws {
        let (aSide, bSide) = swapped ? (bPeer, aPeer) : (aPeer, bPeer)
        let bStores = MeshStores.inMemory(ownProfile: OwnProfile(name: "B", version: 3))
        let keychain = KeptSecretStore(bSide.keys.storedForm)
        let (adder, added) = try pair(aSide, bSide, bStores: bStores, bKeychain: keychain)
        #expect(adder.engine.addContact(try card(of: added), from: .link, unblock: false) == .added(bSide.nodeId))
        carry(adder, to: added)
        #expect(bStores.contactRequests.request(of: aSide.nodeId) != nil)
        guard case .settled(true) = added.engine.ratchet.forget(aSide.nodeId) else {
            Issue.record("the session was forgotten")
            return
        }

        let restored = try EngineFixture.ratcheting(bSide, stores: bStores, keychain: keychain, wall: now + 60_000, seed: 13)
        // B's start replayed A's intro out of its own custody and, its init never kept as a lost session's, rebuilt the
        // session as A's responder: B's Add answers on it.
        #expect(restored.ratchetRecords(of: aSide).session?.weAreInitiator == false)
        restored.transport.clear()
        restored.engine.accept(aSide.nodeId.string)
        _ = adder.engine.drainEvents()
        for _ in 0..<8 {
            carry(restored, to: adder)
            carry(adder, to: restored)
            adder.advance(2 * 60_000)
            restored.advance(2 * 60_000)
        }
        #expect(adder.stores.contactRequests.requests().isEmpty && !adder.engine.drainEvents().contains(.contactRequested(bSide.nodeId)))
        let mine = try #require(adder.ratchetRecords(of: bSide).session)
        let theirs = try #require(restored.ratchetRecords(of: aSide).session)
        #expect(mine.confirmed && theirs.confirmed, "both confirmed")
        #expect(mine.root == theirs.root && mine.establishedAt == theirs.establishedAt, "on one root, one era")
        #expect(mine.weAreInitiator != theirs.weAreInitiator, "opposite roles")
    }

    /// With no session and no request, a verify sends nothing: nobody added us, so no intro goes (Android's `mayRegister`).
    @Test func aVerifyWithNoSessionAndNoRequestSendsNothing() throws {
        let (adder, added) = try pair()
        added.engine.setVerified(aPeer.nodeId, true)
        added.engine.accept(aPeer.nodeId.string)
        #expect(added.stores.intros.pending().isEmpty)
        #expect(carry(added, to: adder) == 0)
    }

    /// A group with a co-member who has not accepted its author stays quiet until the co-member accepts the group
    /// (knit-ios #66, the `quiet-ticks` contract §3): B reads the message, its tick goes in the clear, and it sends no ack of
    /// the seed, which would answer the session the seed began; neither side raises a request, the seed being unmarked. B's
    /// accept of the group acks the seed it holds at once, with no wait for A's next copy (revision 6), and the ack confirms A.
    @Test func aGroupCoMemberWhoIsNotAcceptedStaysQuietUntilItAcceptsTheGroup() throws {
        let lab = EngineLab([
            try EngineFixture.ratcheting(aPeer, seed: 21), try EngineFixture.ratcheting(bPeer, seed: 22),
        ])
        let hop = Router.Configuration().jitterWindowMilliseconds + 1
        lab.link(0, 1)
        lab.advance(hop)
        let group = try #require(lab[0].engine.createGroup(with: [bPeer.nodeId])).id
        let message = try #require(lab[0].engine.sendGroupMessage("hello", to: group))
        lab.advance(hop)
        lab.advance(hop)
        #expect(lab[1].stores.messages.message(message.id)?.body == "hello", "B opens it after the seed")
        #expect(lab[0].stores.messages.message(message.id)?.delivered == true, "B's tick reached A, in the clear")
        #expect(lab[0].stores.groupRatchet.keySend(group, member: bPeer.nodeId)?.ackedEpoch == 0, "no ack")
        #expect(!confirmed(lab[0], with: bPeer), "nothing confirmed A")
        #expect(lab[1].ratchetRecords(of: aPeer).session?.sendEpoch == 0, "B never sealed on A's session")
        #expect(!lab[1].engine.mayAnswer(aPeer.nodeId))
        #expect(lab[1].stores.contactRequests.requests().isEmpty && lab[0].stores.contactRequests.requests().isEmpty)

        let copies = lab[0].chats(to: bPeer).count
        lab[1].engine.accept(group)
        lab.advance(hop)
        #expect(lab[0].stores.groupRatchet.keySend(group, member: bPeer.nodeId)?.ackedEpoch == 1, "the accept's ack moved the outbox")
        #expect(lab[0].chats(to: bPeer).count == copies, "with no copy of A's in between")
        #expect(confirmed(lab[0], with: bPeer), "and confirmed A")
        #expect(lab[1].engine.mayAnswer(aPeer.nodeId))
        #expect(lab.sessionsAgree(0, 1))
    }

    /// knit-ios #66's case (the `quiet-ticks` contract §2): after A's intro, B, linked to A, delivers one of A's room posts.
    /// Its tick goes as the cleartext receipt, since a sealed one would answer A's init under the session the intro began:
    /// A's post still shows B's tick, nothing in the session moves, A's intro still waits, and B still holds its answer.
    /// B's Add then converges the pair on one root.
    @Test func aTickToTheAdderGoesInTheClearAndAnswersNothing() throws {
        let (adder, added) = try pair()
        #expect(adder.engine.addContact(try card(of: added), from: .link, unblock: false) == .added(bPeer.nodeId))
        #expect(carry(adder, to: added) == 1, "one intro")
        let before = added.ratchetRecords(of: aPeer)
        #expect(before.session?.weAreInitiator == false && before.session?.sendEpoch == 0, "B is A's quiet responder")
        let post = try #require(adder.engine.postToRoom("hello, room"))
        let posted = try #require(adder.transport.written(.chat).first { $0.envelope.id == post.id })
        added.link(aPeer)
        added.transport.clear()
        added.deliver(TestFrame(wire: posted.wire, envelope: posted.envelope), from: aPeer)
        #expect(added.stores.messages.message(post.id)?.body == "hello, room")
        let ticks = added.transport.written(.receipt).filter { $0.to == aPeer.nodeId }
        let tick = try #require(ticks.first)
        let acked = try ReceiptContent(decoding: tick.envelope.payload).ackId
        #expect(ticks.count == 1 && acked == post.id, "one cleartext tick")
        #expect(added.ratchetRecords(of: aPeer) == before, "nothing in the session moved")
        #expect(added.engine.receipts.receiptsSealed == 0 && added.engine.receipts.receiptsSealedFallback == 0)
        #expect(carry(added, to: adder) == 0, "nothing sealed")
        #expect(!added.engine.mayAnswer(aPeer.nodeId), "the gate still holds")

        adder.deliver(TestFrame(wire: tick.wire, envelope: tick.envelope), from: bPeer)
        #expect(adder.stores.messages.message(post.id)?.delivered == true, "A's post shows B's tick")
        #expect(!confirmed(adder, with: bPeer) && adder.stores.intros.intro(to: bPeer.nodeId) != nil, "A's intro still waits")

        added.engine.accept(aPeer.nodeId.string)
        #expect(carry(added, to: adder) == 1, "the answer")
        let mine = try #require(adder.ratchetRecords(of: bPeer).session)
        let theirs = try #require(added.ratchetRecords(of: aPeer).session)
        #expect(mine.confirmed && theirs.confirmed, "both confirmed")
        #expect(mine.root == theirs.root && mine.establishedAt == theirs.establishedAt, "on one root, one era")
        #expect(adder.stores.intros.intro(to: bPeer.nodeId) == nil, "A's intro settled")
    }

    /// The contract's receipt check (§4): a stranger's DM to B, whom B has not accepted, still confirms its sender through
    /// B's sealed receipt, so holding the answer wedges no conversation. It raises no contact request: it is unmarked.
    @Test func aStrangersDmStillConfirmsItsSenderThroughBsReceipt() throws {
        let (adder, added) = try pair()
        let sent = try #require(adder.engine.sendDirectMessage("hello", to: bPeer.nodeId))
        #expect(!confirmed(adder, with: bPeer))
        carry(adder, to: added)
        #expect(added.stores.messages.message(sent.id)?.body == "hello")
        #expect(added.stores.contactRequests.requests().isEmpty)
        #expect(carry(added, to: adder) >= 1, "B's sealed receipt")
        #expect(confirmed(adder, with: bPeer), "the receipt confirmed A")
        #expect(adder.stores.messages.message(sent.id)?.delivered == true)
    }

    /// The intro's last send is kept (a deliberate difference from Kotlin): A restarted inside the 20 hours sends nothing at
    /// its heal; past them, one copy, carrying the same init.
    @Test func aRestartInsideTheFloorSendsNoIntroAndOnePastIt() throws {
        let aStores = MeshStores.inMemory(ownProfile: OwnProfile(name: "A", version: 3))
        let keychain = KeptSecretStore(aPeer.keys.storedForm)
        let first = try EngineFixture.ratcheting(aPeer, stores: aStores, keychain: keychain, seed: 7)
        let added = try EngineFixture.ratcheting(bPeer, seed: 11)
        let bProfile = try #require(added.engine.ownProfile())
        first.deliver(TestFrame(wire: bProfile.wire, envelope: bProfile.envelope), from: bPeer)
        #expect(first.engine.addContact(try card(of: added), from: .link, unblock: false) == .added(bPeer.nodeId))
        let initial = try #require(try introInit(first))

        let restarted = try EngineFixture.ratcheting(aPeer, stores: aStores, keychain: keychain, wall: now + Self.hour, seed: 9)
        restarted.transport.clear()
        restarted.advance(MeshConfiguration().healMilliseconds)
        #expect(try introInit(restarted) == nil, "inside the floor, nothing")
        restarted.advance(20 * Self.hour)
        #expect(try introInit(restarted) == initial, "past it, one copy with the same init")
    }

    /// The init of the intro `fixture` wrote to B last, if one went.
    private func introInit(_ fixture: EngineFixture) throws -> [UInt8]? {
        let frames = fixture.transport.written(.chat).filter { $0.envelope.recipientId == bPeer.nodeId.string }
        return try frames.last.flatMap { try ChatContent(decoding: $0.envelope.payload).enc?.ratchet?.initial?.eph }
    }

    private func card(of fixture: EngineFixture) throws -> ContactCard.Card {
        let links = try #require(fixture.engine.ownContactLink())
        return try #require(ContactCard.parse(links.url).card)
    }
}
