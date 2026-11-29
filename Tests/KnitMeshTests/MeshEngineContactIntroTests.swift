import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Add contact's intro, with the switch on (ADR 2026-11.a25p; the `one-sided-adds` contract §2 and §3): an add by link or
/// scan, and the profile's scan, register an intro, marked as a request to add us back, sent once the peer's profile
/// carries the ratchet and a prekey, re-sent no sooner than 20 hours, and withdrawn for a ratchetless or blocked peer.
/// The pins themselves are ``MeshEngineContactTests``'.
@Suite struct MeshEngineContactIntroTests {
    private let me = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private var now: Int64 { EngineFixture.start }

    /// `peer`'s card as their own engine would sign it, with `name`.
    private func card(of peer: TestPeer, name: String = "Bob") throws -> ContactCard.Card {
        let links = try #require(ContactCard.encode(peer.keys, name: name, issuedAt: now))
        return try #require(ContactCard.parse(links.url).card)
    }

    /// Bob's profile with the ratchet's bits and prekey 1, published at `at`.
    private func ratchetProfile(at stamp: Int64) throws -> TestFrame {
        try bob.profile(name: "Bob", publishedAt: stamp, capabilities: AndroidPeer.capabilities, prekey: try bob.prekey(id: 1))
    }

    /// With the switch on, a scan and a link each register the intro (ADR 2026-11.a25p): sent at once when Bob's profile
    /// already carries the ratchet and a prekey, marked as a request to add us back, its init riding. Bob's key is pinned, so
    /// no key request goes.
    @Test(arguments: [ContactSource.scan, .link])
    func anAddRegistersAMarkedIntroAndAsksForTheKey(source: ContactSource) throws {
        let fixture = try EngineFixture.ratcheting(me)
        fixture.deliver(try ratchetProfile(at: now), from: bob)
        fixture.transport.clear()
        #expect(fixture.engine.addContact(try card(of: bob), from: source, unblock: false) == .added(bob.nodeId))
        let pending = try #require(fixture.stores.intros.intro(to: bob.nodeId))
        #expect(pending.sentAt == now, "sent at once")
        let intro = try #require(fixture.transport.written(.chat).first { $0.envelope.recipientId == bob.nodeId.string })
        #expect(try ChatContent(decoding: intro.envelope.payload).enc?.ratchet?.initial != nil, "our init rides it")

        fixture.transport.clear()
        fixture.advance(MeshConfiguration().healMilliseconds)
        #expect(fixture.transport.written(.chat).isEmpty, "the 20-hour floor holds the re-send")
    }

    /// With the switch on and no profile pinned, the intro waits for the profile that carries the prekey, and goes as it pins.
    @Test func anIntroWaitsForTheProfileThenGoes() throws {
        let fixture = try EngineFixture.ratcheting(me)
        #expect(fixture.engine.addContact(try card(of: bob), from: .link, unblock: false) == .added(bob.nodeId))
        #expect(fixture.stores.intros.intro(to: bob.nodeId)?.sentAt == nil)
        #expect(fixture.transport.written(.chat).isEmpty)
        fixture.deliver(try ratchetProfile(at: now), from: bob)
        #expect(fixture.stores.intros.intro(to: bob.nodeId)?.sentAt == now)
        #expect(fixture.transport.written(.chat).contains { $0.envelope.recipientId == bob.nodeId.string })
    }

    /// A profile without the ratchet withdraws a pending intro (ADR 042's 2026-10 amendment), and a block does too; a
    /// blocked peer is never registered (the security pass's rule).
    @Test func aRatchetlessProfileOrABlockWithdrawsTheIntro() throws {
        let fixture = try EngineFixture.ratcheting(me)
        #expect(fixture.engine.addContact(try card(of: bob), from: .link, unblock: false) == .added(bob.nodeId))
        #expect(fixture.stores.intros.intro(to: bob.nodeId) != nil)
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: 0x9), from: bob)
        #expect(fixture.stores.intros.intro(to: bob.nodeId) == nil, "a profile without the ratchet withdraws it")

        #expect(fixture.engine.addContact(try card(of: carol, name: "Carol"), from: .link, unblock: false) == .added(carol.nodeId))
        #expect(fixture.stores.intros.intro(to: carol.nodeId) != nil)
        fixture.engine.block(carol.nodeId)
        #expect(fixture.stores.intros.intro(to: carol.nodeId) == nil, "a block withdraws it")
        #expect(fixture.engine.addContact(try card(of: carol, name: "Carol"), from: .scan, unblock: false) == .added(carol.nodeId))
        #expect(fixture.stores.intros.intro(to: carol.nodeId) == nil, "and a blocked peer is never registered")
    }

    /// The profile's scan (``MeshEngine/verifyFromScan(_:)``) verifies and registers the intro, sent at once to a profile
    /// carrying the ratchet and a prekey.
    @Test func aScanOnTheProfileVerifiesAndRegistersTheIntro() throws {
        let fixture = try EngineFixture.ratcheting(me)
        fixture.deliver(try ratchetProfile(at: now), from: bob)
        fixture.transport.clear()
        fixture.engine.verifyFromScan(bob.nodeId)
        #expect(fixture.stores.peers.peer(bob.nodeId)?.verified == true)
        #expect(fixture.stores.intros.intro(to: bob.nodeId)?.sentAt == now)
    }
}
