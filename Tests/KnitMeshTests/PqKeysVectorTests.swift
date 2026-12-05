import KnitCrypto
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh
@testable import KnitStore

/// knit-next's `pqkeys` vectors (`keyed-v1.json`'s `pqkeysRejects` and `pqkeysAccepts`, the `pqxdh` contract, "Vectors",
/// revisions 8 and 20, and `ratchet-v1.json`'s `negative.malformedEncapsulationKey`) delivered to Bob's engine with
/// post-quantum on, as `InboundPipelineTest` delivers them: Bob holds the sender pinned and in his keep set, his clock at
/// the case's fixed `now`, and a case that names `after` comes after that frame pinned. A reject leaves what Bob held as
/// it was, counted where this port counts it; an accept pins the frame's version and KEM prekey under the one ML-DSA key.
@Suite(.enabled(if: PostQuantumGate.system.isAvailable(), "ML-DSA needs iOS 26 or macOS 26"))
struct PqKeysVectorTests {
    private let keyed = KeyedVectors.file
    private let pq = KeyedVectors.postQuantum

    static let rejects = KeyedVectors.postQuantum.pqkeysRejects.keys.sorted()
    static let accepts = KeyedVectors.postQuantum.pqkeysAccepts.keys.sorted()

    /// What each drop the file names is in this port: the counter that moves, `nil` for one that moves none, and whether
    /// the frame got as far as the signature checks (`pqKeysChecked`); `nil` for a drop this port does not know.
    private static func rule(_ drop: String) -> (counter: KeyPath<PostQuantumCounts, Int>?, checked: Bool)? {
        switch drop {
        case "PQKEYS_IDK_SIG_INVALID", "PQKEYS_KEM_SIG_INVALID", "PQKEYS_KEM_INVALID":
            (nil, true)
        case "PQKEYS_PIN_REFUSED":
            (\.pqPinRefused, true)
        case "PQKEYS_STALE":
            (nil, false)
        case "PQKEYS_OVERSIZE":
            (\.pqKeysDoorRefused, false)
        case "PQKEYS_FUTURE", "PQKEYS_AGED":
            (\.pqKeysVersionRefused, false)
        default:
            nil
        }
    }

    private func bytes(_ hex: String) throws -> [UInt8] {
        try RatchetVectorReplay.bytes(hex)
    }

    private func identity(_ name: String) throws -> IdentityKeys {
        let entry = try #require(keyed.identities[name])
        return try #require(IdentityKeys(signingSeed: bytes(entry.signingSeed), agreementScalar: bytes(entry.agreementScalar)))
    }

    /// Bob's engine at `now`, post-quantum on, holding `sender` pinned and in his keep set.
    private func receiver(at now: Int64, holding sender: IdentityKeys) throws -> EngineFixture {
        let bob = TestPeer(keys: try identity("bob"))
        let fixture = try EngineFixture.ratcheting(
            bob, keychain: KeptSecretStore(bob.keys.storedForm), wall: now, configuration: .postQuantumOn, seed: 11)
        fixture.stores.peers.upsert(
            PeerRecord(
                nodeId: sender.nodeId, name: "", status: "", publicKey: sender.bundle.encoded, capabilities: 0x1000159, updatedAt: 1)
        )
        fixture.stores.conversations.accept(sender.nodeId.string)
        return fixture
    }

    private func deliver(_ hex: String, to fixture: EngineFixture, from sender: IdentityKeys) throws {
        let wire = try WireEnvelope(decoding: bytes(hex))
        let envelope = try RelayEnvelope(decoding: wire.signed)
        fixture.engine.receiveAdmitted(InboundFrame(wire: wire, envelope: envelope, from: sender.nodeId))
    }

    private func held(_ fixture: EngineFixture, of sender: IdentityKeys) -> PeerPostQuantum? {
        guard case .row(let row) = fixture.stores.peers.postQuantum(of: sender.nodeId) else {
            return nil
        }
        return row
    }

    /// Delivers `after`, the frame a case comes after, and checks it pinned; then evicts its frame and KEM prekey when the
    /// case says so, the pin and its version staying, as the pool's eviction leaves them.
    private func pinFirst(_ after: String?, evicted: Bool, in fixture: EngineFixture, sender: IdentityKeys) throws {
        guard let after else {
            return
        }
        #expect(after == "alicePqKeys")
        let frame = pq.frames.alicePqKeys
        let now = fixture.clock.wallMilliseconds()
        fixture.clock.setWall(frame.version)
        try deliver(frame.wire, to: fixture, from: sender)
        #expect(held(fixture, of: sender)?.version == frame.version, "\(after) pinned first")
        if evicted {
            fixture.stores.peers.deletePqKeysFrames(of: [sender.nodeId])
            let memory = try #require(fixture.stores.peers as? MemoryPeerStore)
            memory.postQuantum.withLock { $0.rows[sender.nodeId]?.kem = nil }
        }
        fixture.clock.setWall(now)
    }

    /// Alice's `pqkeys` frame: 9,013 signed bytes under the cap, decoding to exactly what it was signed as, her Ed25519
    /// signature, her KEM prekey 1 from its seed with her Ed25519 signature over it, and her ML-DSA-87 signature over the
    /// bytes rebuilt from her pinned bundle and node id; and this port's encoder writes the same content byte for byte.
    @Test func alicesPqKeysFrameReencodesExactlyAndBothSignaturesVerify() throws {
        let frame = pq.frames.alicePqKeys
        let alice = try identity(frame.sender)
        let pinned = try bytes(frame.wire)
        let wire = try WireEnvelope(decoding: pinned)
        #expect(wire.encoded == pinned)
        #expect(wire.signed.count == frame.signedBytes && frame.signedBytes == 9013)
        #expect(frame.maxSignedBytes == PqKeysContent.maxSignedBytes)
        #expect(alice.bundle.isValidSignature(wire.sig, for: wire.signed))
        let relay = try RelayEnvelope(decoding: wire.signed)
        #expect(relay.encoded == wire.signed && relay.type == .pqkeys && relay.senderId == alice.nodeId.string)
        #expect(FrameId.admits(relay), "a canonical 22-character id, which every shipped build admits")
        #expect(relay.sentAt == frame.version && relay.recipientId == nil)
        let content = try PqKeysContent(decoding: relay.payload)
        #expect(content.encoded == relay.payload)
        #expect(content.version == frame.version && content.kem.id == frame.kemId)
        let kemPub = try PostQuantumCrypto.kemPublicKey(seed: bytes(frame.kemSeed))
        #expect(content.kem.pub == kemPub && PostQuantumCrypto.acceptsEncapsulationKey(kemPub))
        #expect(alice.bundle.isValidSignature(content.kem.sig, for: RatchetCrypto.kemPrekeySigningBytes(id: frame.kemId, pub: kemPub)))
        let identityKey = try PostQuantumIdentity(of: alice).publicKey
        #expect(try content.idk.pub == bytes(frame.idkPub) && content.idk.pub == identityKey)
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: alice.nodeId, bundle: alice.bundle, version: content.version, kemId: content.kem.id, kemPub: content.kem.pub)
        #expect(PostQuantumCrypto.isValidIdentitySignature(content.idk.sig, for: signed, publicKey: identityKey))
        let rebuilt = PqKeysContent(
            version: content.version, kem: PqPrekey(id: content.kem.id, pub: kemPub, sig: content.kem.sig), idk: content.idk)
        #expect(rebuilt.encoded == relay.payload, "this port's encoder writes kotlinx's bytes")
    }

    /// Alice's profile with `CAP_PQ` and `pqv`: it re-encodes exactly, verifies, and a receiver that pins it records the bit
    /// and the version it names.
    @Test func alicesProfileWithTheBitNamesHerVersionAndPins() throws {
        let frame = pq.frames.aliceProfilePq
        let alice = try identity(frame.sender)
        let pinned = try bytes(frame.wire)
        let wire = try WireEnvelope(decoding: pinned)
        #expect(wire.encoded == pinned)
        #expect(alice.bundle.isValidSignature(wire.sig, for: wire.signed))
        let relay = try RelayEnvelope(decoding: wire.signed)
        let profile = try ProfileContent(decoding: relay.payload)
        #expect(profile.encoded == relay.payload)
        #expect(profile.capabilities == frame.capabilities && Capabilities(rawValue: frame.capabilities).contains(.pq))
        #expect(profile.pqv == frame.pqv && frame.pqv == pq.frames.alicePqKeys.version)
        #expect(profile.pubKey == alice.bundle.encoded)

        let bob = TestPeer(keys: try identity("bob"))
        let fixture = try EngineFixture.ratcheting(
            bob, keychain: KeptSecretStore(bob.keys.storedForm), wall: relay.sentAt, configuration: .postQuantumOn, seed: 11)
        fixture.engine.receiveAdmitted(InboundFrame(wire: wire, envelope: relay, from: alice.nodeId))
        #expect(fixture.stores.peers.peer(alice.nodeId)?.capabilities == frame.capabilities, "pinned")
        let row = try #require(held(fixture, of: alice))
        #expect(row.capable && row.pqv == frame.pqv && !row.isPinned)
    }

    @Test(arguments: rejects)
    func bobRefusesAlicesPqKeysFrame(name: String) throws {
        let entry = try #require(pq.pqkeysRejects[name])
        #expect(entry.pipelineReplay)
        let sender = try identity(entry.sender)
        let wire = try WireEnvelope(decoding: bytes(entry.wire))
        #expect(wire.signed.count == entry.signedBytes)
        let fixture = try receiver(at: entry.now, holding: sender)
        try pinFirst(entry.after, evicted: entry.prekeyEvicted == true, in: fixture, sender: sender)
        let before = (held(fixture, of: sender), fixture.stores.peers.pqKeysFrame(of: sender.nodeId), fixture.engine.postQuantumCounts)

        try deliver(entry.wire, to: fixture, from: sender)

        let drop = try #require(entry.drop)
        let rule = try #require(Self.rule(drop), "a drop this port knows: \(drop)")
        let counts = fixture.engine.postQuantumCounts
        #expect(held(fixture, of: sender) == before.0, "\(name): the pin, its version and KEM prekey as they were")
        #expect(fixture.stores.peers.pqKeysFrame(of: sender.nodeId) == before.1, "\(name): no frame kept")
        #expect(counts.pqKeysPinned == before.2.pqKeysPinned, "\(name): nothing pinned")
        #expect(counts.pqKeysChecked == before.2.pqKeysChecked + (rule.checked ? 1 : 0), "\(name): \(drop) at its step")
        if let counter = rule.counter {
            #expect(counts[keyPath: counter] == before.2[keyPath: counter] + 1, "\(name): counted as \(drop)")
        }
        try expectTheStepThatRefuses(drop, in: wire, from: sender, name)
    }

    /// The three drops this port counts alike, told apart by the frame itself: each fails its own step and passes those
    /// before it, so the engine's refusal is the step the file names (contract §4, steps 5, 6 and 8).
    private func expectTheStepThatRefuses(_ drop: String, in wire: WireEnvelope, from sender: IdentityKeys, _ name: String) throws {
        guard ["PQKEYS_IDK_SIG_INVALID", "PQKEYS_KEM_SIG_INVALID", "PQKEYS_KEM_INVALID"].contains(drop) else {
            return
        }
        #expect(sender.bundle.isValidSignature(wire.sig, for: wire.signed), "\(name): the frame's own signature holds")
        let content = try PqKeysContent(decoding: try RelayEnvelope(decoding: wire.signed).payload)
        let kemSigned = sender.bundle.isValidSignature(
            content.kem.sig, for: RatchetCrypto.kemPrekeySigningBytes(id: content.kem.id, pub: content.kem.pub))
        let modulus = PostQuantumCrypto.acceptsEncapsulationKey(content.kem.pub)
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: sender.nodeId, bundle: sender.bundle, version: content.version, kemId: content.kem.id, kemPub: content.kem.pub)
        let identitySigned = PostQuantumCrypto.isValidIdentitySignature(content.idk.sig, for: signed, publicKey: content.idk.pub)
        switch drop {
        case "PQKEYS_KEM_SIG_INVALID":
            #expect(!kemSigned, "\(name): step 5 refuses it")
        case "PQKEYS_KEM_INVALID":
            #expect(kemSigned && !modulus, "\(name): step 6 refuses it")
        default:
            #expect(kemSigned && modulus && !identitySigned, "\(name): step 8 refuses it")
        }
    }

    @Test(arguments: accepts)
    func bobPinsAlicesPqKeysFrame(name: String) throws {
        let entry = try #require(pq.pqkeysAccepts[name])
        #expect(entry.pipelineReplay && entry.expect == "PINNED")
        let sender = try identity(entry.sender)
        let wire = try WireEnvelope(decoding: bytes(entry.wire))
        #expect(wire.signed.count == entry.signedBytes)
        let content = try PqKeysContent(decoding: try RelayEnvelope(decoding: wire.signed).payload)
        let fixture = try receiver(at: entry.now, holding: sender)
        try pinFirst(entry.after, evicted: entry.prekeyEvicted == true, in: fixture, sender: sender)
        let before = fixture.engine.postQuantumCounts

        try deliver(entry.wire, to: fixture, from: sender)

        let row = try #require(held(fixture, of: sender))
        #expect(row.version == content.version && row.kem == PeerKemPrekey(id: content.kem.id, pub: content.kem.pub), "\(name): pinned")
        #expect(row.identityKey == (try PostQuantumIdentity(of: sender)).publicKey)
        #expect(fixture.stores.peers.pqKeysFrame(of: sender.nodeId)?.version == content.version, "\(name): kept to serve")
        let counts = fixture.engine.postQuantumCounts
        #expect(counts.pqKeysVersionRefused == before.pqKeysVersionRefused && counts.pqPinRefused == before.pqPinRefused)
        #expect(counts.pqKeysPinned == before.pqKeysPinned + (entry.after == nil ? 1 : 0), "\(name): a first pin counts once")
    }

    /// The two clock edges sit exactly on the window at the fixed now, and their rejects one millisecond past it (revision 20).
    @Test func theClockEdgesAreOneMillisecondInsideTheirRejects() throws {
        func version(_ hex: String) throws -> Int64 {
            try PqKeysContent(decoding: try RelayEnvelope(decoding: try WireEnvelope(decoding: bytes(hex)).signed).payload).version
        }
        let now: Int64 = 1_756_100_005_000
        let future = try #require(pq.pqkeysAccepts["futureVersionEdge"])
        let aged = try #require(pq.pqkeysAccepts["agedVersionEdge"])
        #expect(future.now == now && aged.now == now)
        #expect(try version(future.wire) == now + WireProtocol.maxFutureSkewMilliseconds)
        #expect(try version(aged.wire) == now - PqKeyWants.prekeyMaxAgeMilliseconds)
        let tooFar = try #require(pq.pqkeysRejects["futureVersion"])
        let tooOld = try #require(pq.pqkeysRejects["agedVersion"])
        #expect(tooFar.now == now && tooOld.now == now)
        #expect(try version(tooFar.wire) == now + WireProtocol.maxFutureSkewMilliseconds + 1)
        #expect(try version(tooOld.wire) == now - PqKeyWants.prekeyMaxAgeMilliseconds - 1)
        #expect(MeshEngine.versionInRange(now + WireProtocol.maxFutureSkewMilliseconds, now: now))
        #expect(!MeshEngine.versionInRange(now + WireProtocol.maxFutureSkewMilliseconds + 1, now: now))
    }

    /// `negative.malformedEncapsulationKey`'s `pqkeys` frame: Bob's, every signature good, its KEM prekey failing only the
    /// modulus check, is refused before its pin (`PQKEYS_KEM_INVALID`) by a receiver that holds Bob pinned and keeps him.
    @Test func aPqKeysFrameWhoseKeyFailsTheModulusCheckIsNotPinned() throws {
        let negative = try #require(RatchetVectors.file.negative.first { $0.kind == "encapsulationKey" })
        let entry = try #require(negative.encapsulationKey)
        let delivery = entry.pqkeys
        #expect(delivery.drop == "PQKEYS_KEM_INVALID")
        let bobKeys = try identity(delivery.sender)
        let alice = TestPeer(keys: try identity("alice"))
        let fixture = try EngineFixture.ratcheting(
            alice, keychain: KeptSecretStore(alice.keys.storedForm), wall: delivery.now, configuration: .postQuantumOn, seed: 12)
        fixture.stores.peers.upsert(
            PeerRecord(
                nodeId: bobKeys.nodeId, name: "", status: "", publicKey: bobKeys.bundle.encoded, capabilities: 0x1000159, updatedAt: 1)
        )
        fixture.stores.conversations.accept(bobKeys.nodeId.string)
        let before = fixture.engine.postQuantumCounts
        try deliver(delivery.wire, to: fixture, from: bobKeys)
        #expect(held(fixture, of: bobKeys)?.isPinned != true && held(fixture, of: bobKeys)?.kem == nil, "refused before its pin")
        #expect(fixture.stores.peers.pqKeysFrame(of: bobKeys.nodeId) == nil, "nor kept to serve")
        #expect(fixture.engine.postQuantumCounts.pqKeysChecked == before.pqKeysChecked + 1)
        #expect(fixture.engine.postQuantumCounts.pqKeysPinned == before.pqKeysPinned)
    }
}
