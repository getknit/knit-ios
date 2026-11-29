import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The intro and the accept hook at their edges (ADR 2026-11.a25p): a peer already confirmed, one without the ratchet or
/// already pending gets no second intro; a session or block read that fails decides nothing; a block or an unreadable
/// profile of ours withdraws or defers; a seal whose store fails is left for the next cue; and the start's answers
/// skip a pass whose read fails.
@Suite struct MeshEngineIntroEdgeTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private let bob = TestPeer(seed: 3)
    private var now: Int64 { EngineFixture.start }
    private static let heal = MeshConfiguration().healMilliseconds

    private static let intro = MessageContent(
        body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Alice", status: "", contactRequest: true))

    private func card(of peer: TestPeer) throws -> ContactCard.Card {
        let links = try #require(ContactCard.encode(peer.keys, name: "Peer", issuedAt: now))
        return try #require(ContactCard.parse(links.url).card)
    }

    private func toward(_ peer: TestPeer, in fixture: EngineFixture) -> [Written] {
        fixture.transport.written(.chat).filter { $0.envelope.recipientId == peer.nodeId.string }
    }

    /// A peer whose session is confirmed, one whose profile lacks the ratchet, and one already pending get no new intro.
    @Test func aConfirmedRatchetlessOrPendingPeerGetsNoNewIntro() throws {
        let fixture = try EngineFixture.ratcheting(me)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.deliver(try android.dm("hi", to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("dm-1"), sentAt: now), from: android)
        #expect(fixture.engine.addContact(try card(of: alice), from: .link, unblock: false) == .added(alice.nodeId))
        #expect(fixture.stores.intros.intro(to: alice.nodeId) == nil, "confirmed already")

        fixture.deliver(try bob.profile(publishedAt: now, capabilities: 0x9), from: bob)
        #expect(fixture.engine.addContact(try card(of: bob), from: .link, unblock: false) == .added(bob.nodeId))
        #expect(fixture.stores.intros.intro(to: bob.nodeId) == nil, "no ratchet")

        let carol = TestPeer(seed: 4)
        #expect(fixture.engine.addContact(try card(of: carol), from: .link, unblock: false) == .added(carol.nodeId))
        let first = try #require(fixture.stores.intros.intro(to: carol.nodeId))
        fixture.clock.advance(1000)
        #expect(fixture.engine.addContact(try card(of: carol), from: .scan, unblock: false) == .added(carol.nodeId))
        #expect(fixture.stores.intros.intro(to: carol.nodeId) == first, "registered once")
        fixture.engine.accept(me.nodeId.string)
        #expect(fixture.stores.contactRequests.requests().isEmpty, "our own id accepts nothing")
        let stranger = TestPeer(seed: 5)
        fixture.engine.verifyFromScan(stranger.nodeId)
        fixture.engine.verifyFromScan(me.nodeId)
        #expect(fixture.stores.intros.intro(to: stranger.nodeId) == nil, "no key pinned, nothing to verify")
        #expect(fixture.stores.peers.peer(stranger.nodeId) == nil)
    }

    /// A session read that fails decides nothing: no intro, no answer, no hook, and the gate holds.
    @Test func aSessionReadThatFailsRegistersAndAnswersNothing() throws {
        let failable = FailableStores()
        let fixture = try EngineFixture.ratcheting(me, stores: failable.stores)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.transport.clear()
        failable.ratchet.failsSessions = true
        #expect(fixture.engine.addContact(try card(of: alice), from: .link, unblock: false) == .added(alice.nodeId))
        #expect(fixture.stores.intros.intro(to: alice.nodeId) == nil && toward(alice, in: fixture).isEmpty)
        #expect(!fixture.engine.mayAnswer(alice.nodeId), "the gate holds")
        failable.ratchet.failsSessions = false
        failable.blocks.failsReads = true
        #expect(!fixture.engine.mayAnswer(alice.nodeId), "and holds on a failed block read")
    }

    /// The heal withdraws an intro to a peer blocked past the engine (a restore, the debug bridge).
    @Test func theHealWithdrawsAnIntroToAPeerBlockedSince() throws {
        let fixture = try EngineFixture.ratcheting(me)
        #expect(fixture.engine.addContact(try card(of: bob), from: .link, unblock: false) == .added(bob.nodeId))
        #expect(fixture.stores.intros.intro(to: bob.nodeId) != nil)
        fixture.stores.blocks.block(bob.nodeId, deviceTag: nil)
        fixture.advance(Self.heal)
        #expect(fixture.stores.intros.intro(to: bob.nodeId) == nil)
    }

    /// Our profile unreadable, the intro waits, and so does an answer on accept; once readable, the heal sends the intro.
    @Test func anUnreadableProfileOfOursDefersTheIntroAndTheAnswer() throws {
        let profiles = LockedOwnProfileStore(OwnProfile(name: "Me", version: 3))
        profiles.locked = false
        let stores = MeshStores.inMemory(ownProfileStore: profiles)
        let keychain = KeptSecretStore(me.keys.storedForm)
        let fixture = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: AndroidPeer.capabilities, prekey: try bob.prekey(id: 1)), from: bob)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + 60_000)
        restarted.transport.clear()
        profiles.locked = true
        #expect(restarted.engine.addContact(try card(of: bob), from: .link, unblock: false) == .added(bob.nodeId))
        #expect(stores.intros.intro(to: bob.nodeId)?.sentAt == nil && toward(bob, in: restarted).isEmpty)
        restarted.engine.accept(alice.nodeId.string)
        #expect(restarted.answers(to: android).isEmpty, "the answer waits for our profile")
        profiles.locked = false
        restarted.advance(Self.heal)
        #expect(stores.intros.intro(to: bob.nodeId)?.sentAt != nil && toward(bob, in: restarted).count == 1)
    }

    /// A seal whose store fails sends nothing and is tried again: the intro at the next heal, the answer at the next accept.
    @Test func aSealWhoseStoreFailsIsLeftForTheNextCue() throws {
        let directory = scratchDirectory("intro-refused")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try StoreKind.memory.storesRefusingOpens(blobs: directory, failures: ReportedFailures().record)
        let keychain = KeptSecretStore(me.keys.storedForm)
        let fixture = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: AndroidPeer.capabilities, prekey: try bob.prekey(id: 1)), from: bob)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + 60_000)
        restarted.transport.clear()
        refusing.refusesWrites = true
        #expect(restarted.engine.addContact(try card(of: bob), from: .link, unblock: false) == .added(bob.nodeId))
        #expect(stores.intros.intro(to: bob.nodeId)?.sentAt == nil)
        restarted.engine.accept(alice.nodeId.string)
        #expect(restarted.answers(to: android).isEmpty)
        refusing.refusesWrites = false
        restarted.advance(Self.heal)
        #expect(stores.intros.intro(to: bob.nodeId)?.sentAt != nil, "the heal sent it")
        restarted.engine.setVerified(alice.nodeId, true)
        #expect(restarted.answers(to: android).count == 1, "the next accept answered")
    }

    /// An accepted peer who is blocked too gets no answer on accept, and the start's pass skips a read that fails.
    @Test func aBlockedPeerOrAFailedReadGetsNoAnswerOnAcceptOrAtStart() throws {
        let failable = FailableStores()
        let keychain = KeptSecretStore(me.keys.storedForm)
        let fixture = try EngineFixture.ratcheting(me, stores: failable.stores, keychain: keychain)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        failable.stores.conversations.accept(alice.nodeId.string)
        failable.blocks.failsReads = true
        let failed = try EngineFixture.ratcheting(me, stores: failable.stores, keychain: keychain, wall: now + 60_000)
        #expect(failed.answers(to: android).isEmpty, "the start's read failed")
        failable.blocks.failsReads = false

        failable.stores.blocks.block(alice.nodeId, deviceTag: nil)
        let blocked = try EngineFixture.ratcheting(me, stores: failable.stores, keychain: keychain, wall: now + 120_000)
        blocked.engine.setVerified(alice.nodeId, true)
        #expect(blocked.answers(to: android).isEmpty, "a blocked peer is never answered")
    }

    /// The intro driver forgets the floor of an intro the cap evicted, and an owed init already owed is kept.
    @Test func theDriverForgetsAnEvictedFloorAndAnOwedInitStays() {
        var driver = IntroDriver()
        let pending = PendingIntro(peer: alice.nodeId, registeredAt: 0, sentAt: nil)
        driver.sent(to: alice.nodeId, at: 10)
        #expect(!driver.isDue(pending, now: 20))
        driver.keep([bob.nodeId])
        #expect(driver.isDue(pending, now: 20), "the evicted floor went")

        var answers = RatchetAnswers()
        let first = RatchetAnswers.Init(eph: [1], resetFlagged: false)
        answers.oweIfAbsent(first, to: alice.nodeId, now: 1)
        answers.oweIfAbsent(RatchetAnswers.Init(eph: [2], resetFlagged: false), to: alice.nodeId, now: 2)
        #expect(answers.takeDebt(of: alice.nodeId) == first)
    }
}
