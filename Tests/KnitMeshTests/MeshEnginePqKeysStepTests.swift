import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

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
        #expect(alices.postQuantum(of: bob)?.isLocked == true && alices.engine.postQuantumCounts.pqKeysChurnRefused == 0)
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

    /// Our kept frame goes out again at most once per process while our profile cannot be saved to name it (the blobs
    /// review): a persistent write fault never floods 9 kB at every heal.
    @Test func ourKeptFrameIsSentAgainOncePerProcess() throws {
        let (stores, profiles) = MeshStores.refusingOwnProfile()
        profiles.refusesSaves = true
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        #expect(alices.transport.written(.pqkeys).count == 1 && stores.ownProfile.load().pqv == nil)
        let heal = MeshConfiguration().healMilliseconds
        alices.advance(heal)
        alices.advance(heal)
        let sent = alices.transport.written(.pqkeys)
        #expect(sent.count == 2 && sent[1].wire.signed == sent[0].wire.signed, "the stored bytes once more, and no more")
    }
}
