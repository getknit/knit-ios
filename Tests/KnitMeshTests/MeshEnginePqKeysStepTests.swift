import KnitCrypto
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh
@testable import KnitStore

/// Each receive step that can refuse a `pqkeys` frame, one defect at a time, with post-quantum on and off (the `pqxdh`
/// contract, §4; the phase 2a crypto review); our own frame coming back; and the bounds on what frames cost: the churn
/// limit's shared bucket, an off build's watermark past the pool's eviction, a failed unit's handed-back admission, and
/// one re-send of our kept frame per process.
@Suite struct MeshEnginePqKeysStepTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)

    /// One defect a frame can carry, and the step that refuses it.
    enum Defect: CaseIterable, Sendable {
        /// Step 3: `kem.pub` a byte short.
        case shortKemKey
        /// Step 3: `kem.id` 0.
        case kemIdZero
        /// Step 5: `kem.sig` with a bit flipped.
        case flippedKemSignature
        /// Step 6: every coefficient 0xFFF, `kem.sig` and `idk.sig` made over it, so only the modulus check refuses it.
        case everyCoefficientOutOfRange
        /// Step 6: one coefficient at q = 3329, signed over the same way.
        case oneCoefficientAtQ
        /// Step 8: `idk.sig` with a bit flipped, on a first pin.
        case flippedIdentitySignature
    }

    private func frame(_ defect: Defect, now: Int64) throws -> TestFrame {
        let id = frameIdOf("defect-\(defect)")
        let valid = try PostQuantumCrypto.kemPublicKey(seed: fixtureBytes(PostQuantumCrypto.kemSeedByteCount, seed: 1))
        switch defect {
        case .shortKemKey:
            return try bob.pqKeys(version: now, id: id, sentAt: now) { $0.kem.pub.removeLast() }
        case .kemIdZero:
            return try bob.pqKeys(version: now, id: id, sentAt: now, kemId: 0)
        case .flippedKemSignature:
            return try bob.pqKeys(version: now, id: id, sentAt: now) { $0.kem.sig[0] ^= 1 }
        case .everyCoefficientOutOfRange:
            return try bob.pqKeys(version: now, id: id, sentAt: now, kemPub: [UInt8](repeating: 0xFF, count: valid.count))
        case .oneCoefficientAtQ:
            // ByteEncode12: the first coefficient is byte 0 and the low nibble of byte 1; 3329 is 0xD01.
            var key = valid
            key[0] = 0x01
            key[1] = (key[1] & 0xF0) | 0x0D
            return try bob.pqKeys(version: now, id: id, sentAt: now, kemPub: key)
        case .flippedIdentitySignature:
            return try bob.pqKeys(version: now, id: id, sentAt: now) { $0.idk.sig[0] ^= 1 }
        }
    }

    @Test(arguments: Defect.allCases, [true, false])
    func eachStepRefusesItsDefect(defect: Defect, on: Bool) throws {
        let configuration = on ? MeshConfiguration.postQuantumOn : MeshConfiguration(ratchet: true)
        let alices = try EngineFixture.postQuantum(
            alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: configuration, seed: 7)
        try alices.pin(bob)
        let before = alices.postQuantum(of: bob)
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try frame(defect, now: now), from: bob)
        #expect(alices.postQuantum(of: bob) == before && alices.engine.postQuantumCounts.pqKeysPinned == 0)
        // An off build checks neither the ML-DSA signature nor anything after it (contract §2): it keeps that frame alone.
        let keptByOffBuild = !on && defect == .flippedIdentitySignature
        #expect((alices.stores.peers.pqKeysFrame(of: bob.nodeId) != nil) == keptByOffBuild)
    }

    @Test func ourOwnFrameComingBackIsSkipped() throws {
        let keychain = KeptSecretStore(alice.keys.storedForm)
        let alices = try EngineFixture.postQuantum(alice, keychain: keychain, seed: 7)
        let own = try alices.ownPqKeys()
        // A restart, whose router has never seen the id, as a re-serve hours later finds it.
        let again = try EngineFixture.postQuantum(alice, stores: alices.stores, keychain: keychain, seed: 9)
        again.deliver(own, from: bob)
        #expect(again.engine.postQuantumCounts == PostQuantumCounts())
        #expect(again.stores.peers.pqKeysFrame(of: alice.nodeId) == nil && again.postQuantum(of: alice) == nil)
    }

    /// 300 identities outside the keep set, two versions each, cost at most the shared bucket's admissions (the security
    /// review): every other frame is refused before its first signature check.
    @Test func aSwarmOfIdentitiesBuysAtMostTheBucketsChecks() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let kem = try PostQuantumCrypto.kemPublicKey(seed: fixtureBytes(PostQuantumCrypto.kemSeedByteCount, seed: 1))
        let forged = PostQuantumIdentity(publicKey: fixtureBytes(2592, seed: 3)) { _ in fixtureBytes(4627, seed: 4) }
        let now = alices.clock.wallMilliseconds()
        let swarm = (0..<300).map { _ in TestPeer(keys: IdentityKeys.generate()) } // Fixed seeds repeat past 256.
        for peer in swarm {
            try alices.pin(peer)
        }
        for (index, peer) in swarm.enumerated() {
            for version in [now - 2, now - 1] {
                let frame = try peer.pqKeys(
                    version: version, id: frameIdOf("s\(index)-\(now - version)"), sentAt: now, kemPub: kem, identity: forged)
                alices.deliver(frame, from: peer)
            }
        }
        let counts = alices.engine.postQuantumCounts
        #expect(counts.pqKeysChecked == PqKeysChurn.burst)
        #expect(counts.pqKeysChurnRefused == 600 - PqKeysChurn.burst)
    }

    /// An off build's watermark outlives the pool: a replay of the version it kept, after the frame was evicted, is neither
    /// kept nor checked again.
    @Test func anOffBuildIgnoresAnOlderVersionAfterItsFrameWasEvicted() throws {
        let alices = try EngineFixture.postQuantum(
            alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: MeshConfiguration(ratchet: true), seed: 7)
        try alices.pin(bob)
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("kept"), sentAt: now), from: bob)
        #expect(alices.stores.peers.pqKeysFrame(of: bob.nodeId) != nil && alices.engine.postQuantumCounts.pqKeysChecked == 1)
        alices.stores.peers.deletePqKeysFrames(of: [bob.nodeId])
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("replayed"), sentAt: now), from: bob)
        alices.deliver(try bob.pqKeys(version: now - 1, id: frameIdOf("older"), sentAt: now), from: bob)
        #expect(alices.stores.peers.pqKeysFrame(of: bob.nodeId) == nil)
        #expect(alices.engine.postQuantumCounts.pqKeysChecked == 1 && alices.engine.postQuantumCounts.pqKeysChurnRefused == 0)
    }

    /// A pin whose unit failed hands its churn admission back, so the next copy is taken at once (the crypto review).
    @Test func aFailedPinHandsItsAdmissionBack() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        let now = alices.clock.wallMilliseconds()
        peers.failsPins = true
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("failed"), sentAt: now), from: bob)
        #expect(alices.postQuantum(of: bob)?.identityKey == nil)
        peers.failsPins = false
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("again"), sentAt: now), from: bob)
        #expect(alices.postQuantum(of: bob)?.isPinned == true && alices.engine.postQuantumCounts.pqKeysChurnRefused == 0)
    }

    /// A lock the store reads as unreadable is never taken for none: the profile writes nothing (the security review).
    @Test func aProfileWhoseLockReadsUnreadableWritesNothing() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        let before = try #require(stores.peers.peer(bob.nodeId))
        peers.answersUnreadableLocks = true
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.profile(name: "Changed", version: now + 10, publishedAt: now + 10, capabilities: 0xF), from: bob)
        peers.answersUnreadableLocks = false
        #expect(stores.peers.peer(bob.nodeId) == before)
    }

    /// Step 4's age bound (revision 8), both sides of 28 days, and of the 5-minute skew.
    @Test func theVersionMustLieWithinTheSkewAndTheMaxAge() {
        let now = EngineFixture.start
        let age = PqKeyWants.prekeyMaxAgeMilliseconds
        #expect(MeshEngine.versionInRange(now - age, now: now) && !MeshEngine.versionInRange(now - age - 1, now: now))
        let skew = WireProtocol.maxFutureSkewMilliseconds
        #expect(MeshEngine.versionInRange(now + skew, now: now) && !MeshEngine.versionInRange(now + skew + 1, now: now))
        #expect(MeshEngine.versionInRange(Int64.min, now: Int64.min) && MeshEngine.versionInRange(Int64.max, now: Int64.max))
    }

    /// A frame older than 28 days, from a peer whose clock runs slow, is refused in every mode: never pinned or kept, and it
    /// raises no want, so no ask for the next version loops (revision 8).
    @Test(arguments: [true, false])
    func anAgedFrameNeitherPinsNorRaisesAWant(on: Bool) throws {
        let configuration = on ? MeshConfiguration.postQuantumOn : MeshConfiguration(ratchet: true)
        let alices = try EngineFixture.postQuantum(
            alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: configuration, seed: 7)
        try alices.pin(bob)
        alices.stores.conversations.accept(bob.nodeId.string)
        alices.link(bob)
        let now = alices.clock.wallMilliseconds()
        let aged = now - PqKeyWants.prekeyMaxAgeMilliseconds - 1
        alices.deliver(try bob.pqKeys(version: aged, id: frameIdOf("aged"), sentAt: now), from: bob)
        alices.advance(PqKeyWants.cooldownMilliseconds * 4)
        let counts = alices.engine.postQuantumCounts
        #expect(counts.pqKeysVersionRefused == 1 && counts.pqKeysPinned == 0 && counts.pqKeysChecked == 0 && counts.pqKeysAsked == 0)
        #expect(alices.stores.peers.pqKeysFrame(of: bob.nodeId) == nil && alices.postQuantum(of: bob)?.version == 0)
    }

    /// Step 4's re-pin (revision 10): a frame at the watermark is taken when no KEM prekey is held for the sender, and still
    /// ignored when one is.
    @Test func aFrameAtTheWatermarkRepinsOnlyWithNoKemPrekeyHeld() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        alices.stores.conversations.accept(bob.nodeId.string) // In the keep set, so no churn limit stands in the way.
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("first"), sentAt: now), from: bob)
        let checked = alices.engine.postQuantumCounts.pqKeysChecked
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("equal"), sentAt: now, kemSeed: 5), from: bob)
        #expect(alices.engine.postQuantumCounts.pqKeysChecked == checked && alices.postQuantum(of: bob)?.kem?.id == 1, "ignored")
        let memory = try #require(alices.stores.peers as? MemoryPeerStore)
        memory.postQuantum.withLock { $0.rows[bob.nodeId]?.kem = nil } // A row that holds no KEM prekey for Bob.
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("repin"), sentAt: now, kemId: 2, kemSeed: 5), from: bob)
        let held = try #require(alices.postQuantum(of: bob))
        #expect(held.kem?.id == 2 && held.version == now, "re-pinned at the same version")
    }
}
