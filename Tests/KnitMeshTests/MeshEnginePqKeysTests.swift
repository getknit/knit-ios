import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Two engines publish and pin each other's `pqkeys` (the `pqxdh` contract, §3, §4 and §5; ADR 2026-12.w2fp): each publishes
/// once and names the version in its profile beside `CAP_PQ`, each pins the other's, a restart signs nothing again, a
/// reinstall publishes a higher version under the same pin, and every receive step refuses what it must.
@Suite struct MeshEnginePqKeysTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let minute: Int64 = 60_000

    @Test func eachPublishesOnceNamesItInItsProfileAndPinsTheOther() throws {
        let aliceKeys = KeptSecretStore(alice.keys.storedForm)
        let alices = try EngineFixture.postQuantum(alice, keychain: aliceKeys, seed: 7)
        let bobs = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 8)
        for (fixture, peer) in [(alices, alice), (bobs, bob)] {
            #expect(fixture.transport.written(.pqkeys).isEmpty && fixture.stores.ownProfile.pqKeysFloodPending(), "kept, pending a link")
            let frame = try fixture.ownPqKeys()
            let content = try PqKeysContent(decoding: frame.envelope.payload)
            let identityKey = try peer.pqIdentityKey()
            #expect(content.version == EngineFixture.start && content.kem.id == 1 && content.idk.pub == identityKey)
            #expect(!fixture.stores.custody.contains(frame.envelope.id), "custody refuses it by its type")
            let profile = try fixture.ownProfileContent()
            #expect(profile.pqv == content.version)
            #expect(Capabilities(rawValue: profile.capabilities ?? 0).isSuperset(of: [.pq, .ratchet]) && profile.prekey != nil)
        }
        try alices.pinPostQuantum(of: bobs)
        try bobs.pinPostQuantum(of: alices)
        for (fixture, other) in [(alices, bob), (bobs, alice)] {
            let held = try #require(fixture.postQuantum(of: other))
            #expect(held.capable && held.pqv == EngineFixture.start && held.version == EngineFixture.start)
            let identityKey = try other.pqIdentityKey()
            #expect(held.identityKey == identityKey && held.kem?.id == 1 && held.pinnedAt == EngineFixture.start)
            #expect(fixture.engine.postQuantumCounts.pqKeysPinned == 1 && fixture.stores.peers.pqKeysFrame(of: other.nodeId) != nil)
        }
        // A restart over the same stores and keychain signs nothing again: the kept frame and the profile already name it.
        let kept = try alices.ownPqKeys()
        let again = try EngineFixture.postQuantum(alice, stores: alices.stores, keychain: aliceKeys, seed: 9)
        #expect(again.transport.written(.pqkeys).isEmpty)
        #expect(try again.ownPqKeys() == kept)
        #expect(again.engine.postQuantum == .on)
    }

    /// A phone below iOS 26 (trial T5's stand-in): no bit, no frame, no pin; it still relays an upgraded phone's `pqkeys`,
    /// and keeps it to serve on its Ed25519 signature and the KEM checks alone (contract §2).
    @Test func aShutGateRelaysAndKeepsButNeitherPublishesNorPins() throws {
        let shut = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable)
        let bobs = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), configuration: shut, seed: 8)
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        #expect(bobs.engine.postQuantum == .off && bobs.transport.written(.pqkeys).isEmpty)
        let profile = try bobs.ownProfileContent()
        #expect(profile.pqv == nil && !Capabilities(rawValue: profile.capabilities ?? 0).contains(.pq) && profile.prekey != nil)
        bobs.link(carol)
        bobs.transport.clear()
        try bobs.pinPostQuantum(of: alices)
        bobs.advance(1000)
        #expect(bobs.transport.written(.pqkeys).map(\.to) == [carol.nodeId], "relayed on")
        #expect(bobs.stores.peers.pqKeysFrame(of: alice.nodeId)?.version == EngineFixture.start, "kept to serve")
        #expect(bobs.postQuantum(of: alice)?.identityKey == nil && bobs.engine.postQuantumCounts.pqKeysPinned == 0)
        #expect(bobs.postQuantum(of: alice)?.capable == true, "the sticky bit is recorded in every mode")
    }

    /// Trial T7's shape: the database goes, the keychain stays. The start rotates the prekeys, a reinstall's, and publishes
    /// the new KEM prekey at a version past the one the keychain says went out, which peers take under the same pin.
    @Test func aReinstallPublishesAHigherVersionPeersTakeUnderTheSamePin() throws {
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let bobs = try EngineFixture.postQuantum(bob, keychain: bobKeys, seed: 8)
        bobs.engine.updateProfile(name: "Bob", status: "", openToChat: false)
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        alices.stores.conversations.accept(bob.nodeId.string) // In the keep set, so the churn limit leaves the second alone.
        try alices.pinPostQuantum(of: bobs)
        let reinstalled = try EngineFixture.postQuantum(bob, keychain: bobKeys, seed: 9)
        let content = try PqKeysContent(decoding: try reinstalled.ownPqKeys().envelope.payload)
        #expect(content.version == EngineFixture.start + 1 && content.kem.id == 2, "past the version the keychain kept, a new KEM prekey")
        try alices.pinPostQuantum(of: reinstalled)
        let held = try #require(alices.postQuantum(of: bob))
        let identityKey = try bob.pqIdentityKey()
        #expect(held.version == EngineFixture.start + 1 && held.kem?.id == 2 && held.identityKey == identityKey)
        #expect(alices.engine.postQuantumCounts.pqKeysPinned == 1 && alices.engine.postQuantumCounts.pqPinRefused == 0)
    }

    @Test func aForgedIdentityKeyIsRefusedAndThePinStays() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        alices.stores.conversations.accept(bob.nodeId.string) // In the keep set, so no churn limit stands in the way.
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("real"), sentAt: now), from: bob)
        let pinned = try #require(alices.postQuantum(of: bob))
        let forger = try PostQuantumIdentity(of: carol.keys)
        alices.deliver(try bob.pqKeys(version: now + 1, id: frameIdOf("forged"), sentAt: now, kemSeed: 5, identity: forger), from: bob)
        #expect(alices.engine.postQuantumCounts.pqPinRefused == 1)
        #expect(alices.postQuantum(of: bob) == pinned && alices.stores.peers.pqKeysFrame(of: bob.nodeId)?.version == now)
    }

    /// Step 1: an unpinned sender's frame asks nobody for its key and parks nothing (security #24), on and off alike.
    @Test(arguments: [MeshConfiguration.postQuantumOn, MeshConfiguration(ratchet: true)])
    func anUnpinnedSendersFrameAsksForNoKey(configuration: MeshConfiguration) throws {
        let alices = try EngineFixture.postQuantum(
            alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: configuration, seed: 7)
        alices.link(bob)
        alices.transport.clear()
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try carol.pqKeys(version: now, id: frameIdOf("stranger"), sentAt: now), from: bob)
        alices.advance(1000)
        #expect(alices.transport.written(.keyRequest).isEmpty && alices.engine.footprint.parked == 0)
        #expect(alices.engine.dropped[.noSenderKey] == 1 && alices.stores.peers.pqKeysFrame(of: carol.nodeId) == nil)
    }

    /// The door: `signed` over 10,240 bytes is refused before anything reads it, and still relayed (contract §4).
    @Test func anOversizedFrameIsRefusedAtTheDoorAndStillRelayed() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        alices.link(carol)
        alices.transport.clear()
        let now = alices.clock.wallMilliseconds()
        let padded = PqKeysContent(
            version: now,
            kem: PqPrekey(id: 1, pub: fixtureBytes(PqKeysContent.maxSignedBytes, seed: 1), sig: fixtureBytes(64, seed: 2)),
            idk: PqIdentity(pub: [], sig: []))
        let id = frameIdOf("oversized")
        alices.deliver(
            try bob.signed(RelayEnvelope(type: .pqkeys, id: id, senderId: bob.nodeId.string, sentAt: now, payload: padded.encoded)),
            from: bob)
        alices.advance(1000)
        #expect(alices.engine.postQuantumCounts.pqKeysDoorRefused == 1)
        #expect(alices.transport.written(.pqkeys).map(\.to) == [carol.nodeId])
        #expect(alices.stores.peers.pqKeysFrame(of: bob.nodeId) == nil && alices.postQuantum(of: bob)?.identityKey == nil)
    }

    /// Step 4: a version more than 5 minutes past our clock is refused, never clamped, so it can never roll a later frame
    /// back; one inside the skew is taken.
    @Test(arguments: [false, true])
    func aFarFutureVersionIsNeitherKeptNorPinned(on: Bool) throws {
        let configuration = on ? MeshConfiguration.postQuantumOn : MeshConfiguration(ratchet: true)
        let alices = try EngineFixture.postQuantum(
            alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: configuration, seed: 7)
        try alices.pin(bob)
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now + 5 * minute + 1, id: frameIdOf("ahead"), sentAt: now), from: bob)
        #expect(alices.stores.peers.pqKeysFrame(of: bob.nodeId) == nil && alices.postQuantum(of: bob)?.version == 0)
        alices.deliver(try bob.pqKeys(version: now + 5 * minute, id: frameIdOf("skew"), sentAt: now), from: bob)
        #expect(alices.stores.peers.pqKeysFrame(of: bob.nodeId)?.version == now + 5 * minute)
        #expect(alices.postQuantum(of: bob)?.version == (on ? now + 5 * minute : 0))
    }

    /// Outside the keep set, one version per sender per 10 minutes passes the cheap checks: 100 versions in a burst buy one
    /// pin, and a replay of the pinned one is ignored before any signature (the security design pass; security #26).
    @Test func aStrangersVersionChurnBuysOnePinPerInterval() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        let key = try PostQuantumIdentity(of: bob.keys)
        let now = alices.clock.wallMilliseconds()
        for index in 0..<100 {
            let frame = try bob.pqKeys(version: now - 1000 + Int64(index), id: frameIdOf("churn-\(index)"), sentAt: now, identity: key)
            alices.deliver(frame, from: bob)
        }
        #expect(alices.postQuantum(of: bob)?.version == now - 1000, "the first alone")
        #expect(alices.engine.postQuantumCounts.pqKeysChurnRefused == 99 && alices.engine.postQuantumCounts.pqKeysPinned == 1)
        alices.advance(10 * minute)
        let later = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: later, id: frameIdOf("later"), sentAt: later, identity: key), from: bob)
        #expect(alices.postQuantum(of: bob)?.version == later, "the next interval takes the next")
    }

    /// The crypto design pass's B2: once Alice has published and pinned, a restart with both switches off keeps post-quantum
    /// on and with it the ratchet, so her profile still carries the bits, `CAP_PQ` and the prekey, Bob's DMs open, and her
    /// DM to Bob goes sealed, never as v1.
    @Test func aRestartWithTheRatchetOffAfterPinningKeepsTheRatchetOn() throws {
        let aliceKeys = KeptSecretStore(alice.keys.storedForm)
        let alices = try EngineFixture.postQuantum(alice, keychain: aliceKeys, seed: 7)
        let bobs = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 8)
        try alices.pinPostQuantum(of: bobs)
        try bobs.pinPostQuantum(of: alices)
        let restarted = try EngineFixture.ratcheting(
            alice, stores: alices.stores, keychain: aliceKeys, configuration: MeshConfiguration(), seed: 9)
        #expect(restarted.engine.postQuantum == .kept(.published(EngineFixture.start)) && restarted.engine.configuration.ratchet)
        let profile = try restarted.ownProfileContent()
        #expect(Capabilities(rawValue: profile.capabilities ?? 0).isSuperset(of: Capabilities.ratchetSuite.union(.pq)))
        #expect(profile.prekey != nil && profile.pqv == EngineFixture.start)
        let sent = try #require(bobs.engine.sendDirectMessage("still here", to: alice.nodeId))
        let dm = try #require(bobs.transport.written(.chat).last { $0.envelope.id == sent.id })
        restarted.deliver(TestFrame(wire: dm.wire, envelope: dm.envelope), from: bob)
        #expect(restarted.stores.messages.message(sent.id)?.body == "still here")
        #expect(restarted.engine.sendDirectMessage("and you", to: bob.nodeId) != nil)
        #expect(restarted.engine.seals.dmSealedV2 == 1 && restarted.engine.seals.dmSealedV1Fallback == 0)
    }

    /// The pins are read from the store at start: a phone that pinned a peer's ML-DSA key and never published keeps
    /// post-quantum and the ratchet on with both switches off, and one whose store cannot say is undecided, which keeps the
    /// ratchet on too (contract §2).
    @Test func thePinsComeFromTheStoreAndAFailedReadKeepsTheRatchetOn() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        stores.peers.upsert(PeerRecord(nodeId: bob.nodeId, name: "", status: "", publicKey: bob.keys.bundle.encoded, updatedAt: 1))
        let kem = PeerKemPrekey(id: 1, pub: fixtureBytes(1568, seed: 1))
        #expect(stores.peers.pinPostQuantum(bob.nodeId, identityKey: try bob.pqIdentityKey(), kem: kem, version: 1, at: 1) == .firstPin)
        let ring = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm))
        let open = MeshConfiguration(postQuantumGate: PostQuantumGate { true })
        let pinned = EngineFixture(alice, stores: stores, configuration: open, prekeys: ring, started: false)
        #expect(pinned.engine.postQuantum == .kept(.pinned) && pinned.engine.configuration.ratchet)
        peers.failsPostQuantumReads = true
        let unread = EngineFixture(alice, stores: stores, configuration: open, prekeys: ring, started: false)
        #expect(unread.engine.postQuantum == .undecided && unread.engine.configuration.ratchet)
        #expect(unread.log.all.contains { $0.contains("mesh could not read whether post-quantum must stay on") })
        let fresh = EngineFixture(alice, stores: .inMemory(), configuration: open, prekeys: ring, started: false)
        #expect(fresh.engine.postQuantum == .off && !fresh.engine.configuration.ratchet, "nothing pinned or published: as before")
    }
}
