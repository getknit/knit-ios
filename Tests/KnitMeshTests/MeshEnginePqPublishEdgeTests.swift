import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our `pqkeys` publish when a step cannot go on (the `pqxdh` contract, §3 and §4; ADR 2026-12.w2fp): a KEM prekey minted
/// alone when post-quantum comes on after the X25519 prekey, and a gate, a store, a keychain or a signer that fails at each
/// step airs nothing, never signs an id twice, and leaves our profile's `pqv` as it was.
@Suite struct MeshEnginePqPublishEdgeTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let open = PostQuantumGate { true }

    /// A gate a test shuts after the engine decided its mode, as no phone's does: the decision is the engine's once, so
    /// every later step must still meet a shut gate without airing anything.
    private final class GateSwitch: Sendable {
        private let state = Lock(true)
        var isOpen: Bool {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    /// Stores whose profile was published before, so a start over a ring that holds prekeys is no reinstall.
    private func publishedStores() -> MeshStores {
        .inMemory(ownProfileStore: MemoryOwnProfileStore(OwnProfile(publishedAt: EngineFixture.start - 1000)))
    }

    /// A ring holding an X25519 prekey and a KEM prekey minted now, neither due.
    private func mintedRing(_ keychain: KeptSecretStore) throws -> PrekeyRing {
        var ring = try PrekeyRing.load(for: alice.keys, from: keychain, postQuantumGate: open)
        try ring.rotate(now: EngineFixture.start)
        #expect(try ring.mintKemPrekeyIfNone(now: EngineFixture.start) != nil)
        return ring
    }

    @Test func postQuantumTurnedOnMintsTheKemPrekeyAloneAndPublishesIt() throws {
        let keychain = KeptSecretStore(alice.keys.storedForm)
        let classical = try EngineFixture.postQuantum(alice, keychain: keychain, configuration: MeshConfiguration(ratchet: true))
        let prekey = try #require(classical.engine.prekeyRing?.newest?.id)
        #expect(classical.engine.prekeyRing?.newestKemPrekey == nil && classical.stores.ownProfile.keptPqKeys() == .absent)
        let upgraded = try EngineFixture.postQuantum(alice, stores: classical.stores, keychain: keychain, seed: 9)
        #expect(upgraded.engine.prekeyRing?.newest?.id == prekey, "the X25519 prekey was not due")
        let content = try PqKeysContent(decoding: try upgraded.ownPqKeys().envelope.payload)
        #expect(content.kem.id == 1 && upgraded.engine.prekeyRing?.newestKemPrekey?.id == 1)
        #expect(try upgraded.ownProfileContent().pqv == content.version)
    }

    /// The gate shuts between the decision and the start: the X25519 prekey rotates alone, no KEM prekey is minted, and
    /// nothing is published.
    @Test func aGateShutAfterTheDecisionRotatesTheX25519PrekeyAlone() throws {
        let gate = GateSwitch()
        let configuration = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: PostQuantumGate { gate.isOpen })
        let ring = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm), postQuantumGate: open)
        let alices = EngineFixture(alice, configuration: configuration, prekeys: ring, started: false)
        #expect(alices.engine.postQuantum == .on)
        gate.isOpen = false
        alices.engine.start()
        #expect(alices.engine.prekeyRing?.newest != nil && alices.engine.prekeyRing?.newestKemPrekey == nil)
        #expect(alices.stores.ownProfile.keptPqKeys() == .absent && alices.engine.prekeyRing?.pqPublished == .never)
        #expect(try alices.ownProfileContent().pqv == nil)
    }

    /// A KEM prekey held from before, and a gate shut since the decision: the ML-DSA key cannot be derived, so nothing is
    /// reserved or signed.
    @Test func noIdentityKeyPublishesNothing() throws {
        let gate = GateSwitch()
        let configuration = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: PostQuantumGate { gate.isOpen })
        let ring = try mintedRing(KeptSecretStore(alice.keys.storedForm))
        let alices = EngineFixture(alice, stores: publishedStores(), configuration: configuration, prekeys: ring, started: false)
        gate.isOpen = false
        alices.engine.start()
        #expect(alices.engine.prekeyRing?.newestKemPrekey != nil && alices.engine.prekeyRing?.pqPublished == .never)
        #expect(alices.stores.ownProfile.keptPqKeys() == .absent && alices.engine.postQuantumState.identityKey == nil)
    }

    /// A keychain that refuses the version's reservation signs nothing: no version goes out it does not record.
    @Test func aRefusedReservationSignsNothing() throws {
        let keychain = KeptSecretStore(alice.keys.storedForm)
        let ring = try mintedRing(keychain)
        keychain.refusesWrites = true
        let alices = EngineFixture(alice, stores: publishedStores(), configuration: .postQuantumOn, prekeys: ring)
        #expect(alices.stores.ownProfile.keptPqKeys() == .absent && alices.engine.prekeyRing?.pqPublished == .never)
        #expect(try alices.ownProfileContent().pqv == nil)
    }

    /// An ML-DSA signer that fails keeps nothing, after the version was reserved, so the next publish signs the next one.
    @Test func aSignerThatFailsKeepsNothing() throws {
        let ring = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm), postQuantumGate: open)
        let alices = EngineFixture(alice, configuration: .postQuantumOn, prekeys: ring, started: false)
        let refuses: @Sendable ([UInt8]) throws(PostQuantumError) -> [UInt8] = { _ in
            throw .unavailable
        }
        alices.engine.postQuantumState.identityKey = PostQuantumIdentity(publicKey: try alice.pqIdentityKey(), sign: refuses)
        alices.engine.start()
        #expect(alices.stores.ownProfile.keptPqKeys() == .absent && alices.engine.prekeyRing?.pqPublished == .version(EngineFixture.start))
        #expect(try alices.ownProfileContent().pqv == nil)
    }

    /// A kept frame the store cannot read now is never a reason to sign a new one.
    @Test func anUnreadableKeptFrameSignsNothing() throws {
        let (stores, profiles) = MeshStores.refusingOwnProfile()
        profiles.failsPqKeysReads = true
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm))
        #expect(profiles.held.keptPqKeys() == .absent && alices.engine.prekeyRing?.pqPublished == .never)
    }

    /// A kept frame whose bytes do not read as ours, at the last version there is, has no successor: nothing is signed.
    @Test func aKeptFrameAtTheLastVersionHasNoSuccessor() throws {
        let keychain = KeptSecretStore(alice.keys.storedForm)
        var ring = try PrekeyRing.load(for: alice.keys, from: keychain, postQuantumGate: open)
        try ring.recordPqPublished(Int64.max)
        let stores = MeshStores.inMemory()
        let junk = WireEnvelope(sig: fixtureBytes(64, seed: 1), signed: [0xFF] + fixtureBytes(40, seed: 2))
        stores.ownProfile.keepPqKeys(junk, version: Int64.max)
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: keychain)
        #expect(alices.engine.prekeyRing?.newestKemPrekey != nil)
        #expect(stores.ownProfile.keptPqKeys() == .kept(junk, version: Int64.max), "kept as it was, nothing signed")
        #expect(try alices.ownProfileContent().pqv == nil)
    }

    /// A frame the store refuses to keep never airs: a frame that goes out is one a retry can send again.
    @Test func aFrameTheStoreRefusesNeverAirs() throws {
        let (stores, profiles) = MeshStores.refusingOwnProfile()
        profiles.refusesPqKeysKeeps = true
        let ring = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm), postQuantumGate: open)
        let alices = EngineFixture(alice, stores: stores, configuration: .postQuantumOn, prekeys: ring, started: false)
        alices.transport.neighbors.append(Neighbor(nodeId: bob.nodeId, capabilities: .local))
        alices.engine.start()
        #expect(alices.transport.written(.pqkeys).isEmpty && stores.ownProfile.keptPqKeys() == .absent)
        #expect(alices.engine.prekeyRing?.pqPublished == .version(EngineFixture.start), "the version stays reserved")
        #expect(try alices.ownProfileContent().pqv == nil)
    }

    /// A pending flag whose clear fails floods once in this process all the same: the next link-up sends nothing again.
    @Test func aFloodWhoseFlagCannotClearGoesOncePerProcess() throws {
        let (stores, profiles) = MeshStores.refusingOwnProfile()
        profiles.refusesPqKeysFloodClears = true
        let ring = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm), postQuantumGate: open)
        let alices = EngineFixture(alice, stores: stores, configuration: .postQuantumOn, prekeys: ring, started: false)
        alices.transport.neighbors.append(Neighbor(nodeId: bob.nodeId, capabilities: .local))
        alices.engine.start()
        let kept = try alices.ownPqKeys()
        #expect(alices.transport.written(.pqkeys).map(\.envelope.id) == [kept.envelope.id])
        #expect(stores.ownProfile.pqKeysFloodPending(), "the flag stays set")
        alices.link(carol)
        #expect(alices.transport.written(.pqkeys).count == 1, "not again in this process")
    }
}
