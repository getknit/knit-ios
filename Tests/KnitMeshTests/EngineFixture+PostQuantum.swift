import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

extension MeshConfiguration {
    /// The ratchet and post-quantum on, under a gate a test holds open, as a Debug iPhone on iOS 26 with `-pq on` runs.
    static let postQuantumOn = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: PostQuantumGate { true })
}

extension TestPeer {
    /// A `pqkeys` frame from this peer at `version` (the `pqxdh` contract, §4): its KEM prekey `kemId`, `kemPub` or the key
    /// the fixed seed `kemSeed` makes, signed by this peer's Ed25519 key, and the ML-DSA key `identity` holds, this peer's own
    /// unless a test forges another, signing the contract's bytes for this peer's node id and bundle. `edit` changes the
    /// content after every signature, as a defect a test plants.
    func pqKeys(
        version: Int64,
        id: String,
        sentAt: Int64,
        kemId: Int = 1,
        kemSeed: Int = 1,
        kemPub: [UInt8]? = nil,
        identity: PostQuantumIdentity? = nil,
        edit: (inout PqKeysContent) -> Void = { _ in
            // As signed.
        }
    ) throws -> TestFrame {
        let pub = try kemPub ?? PostQuantumCrypto.kemPublicKey(seed: fixtureBytes(PostQuantumCrypto.kemSeedByteCount, seed: kemSeed))
        let kemSignature = try keys.signature(for: RatchetCrypto.kemPrekeySigningBytes(id: kemId, pub: pub))
        let key = try identity ?? PostQuantumIdentity(of: keys)
        let signed = RatchetCrypto.pqKeysSigningBytes(nodeId: nodeId, bundle: keys.bundle, version: version, kemId: kemId, kemPub: pub)
        var content = PqKeysContent(
            version: version,
            kem: PqPrekey(id: kemId, pub: pub, sig: kemSignature),
            idk: PqIdentity(pub: key.publicKey, sig: try key.signature(for: signed))
        )
        edit(&content)
        return try self.signed(RelayEnvelope(type: .pqkeys, id: id, senderId: nodeId.string, sentAt: sentAt, payload: content.encoded))
    }

    /// This peer's ML-DSA-87 public key, derived from its Ed25519 seed.
    func pqIdentityKey() throws -> [UInt8] {
        try PostQuantumIdentity(of: keys).publicKey
    }
}

extension EngineFixture {
    /// An engine for `me` with the ratchet and post-quantum on over the ring `keychain` keeps (``ratcheting(_:stores:keychain:wall:configuration:seed:deviceTag:)``).
    static func postQuantum(
        _ me: TestPeer,
        stores: MeshStores = .inMemory(),
        keychain: KeptSecretStore,
        configuration: MeshConfiguration = .postQuantumOn,
        seed: UInt64 = 7
    ) throws -> EngineFixture {
        try ratcheting(me, stores: stores, keychain: keychain, configuration: configuration, seed: seed)
    }

    /// Our `pqkeys` frame as it is kept and went out, flooded.
    func ownPqKeys() throws -> TestFrame {
        guard case .kept(let kept, _) = stores.ownProfile.keptPqKeys() else {
            throw PqFixtureError.nothingKept
        }
        let wire = WireEnvelope(relay: true, sig: kept.sig, signed: kept.signed)
        return TestFrame(wire: wire, envelope: try RelayEnvelope(decoding: kept.signed))
    }

    /// Our profile frame for the current stamp, as a link-up pushes it.
    func ownProfileFrame() throws -> TestFrame {
        guard let frame = engine.ownProfile() else {
            throw PqFixtureError.nothingKept
        }
        return TestFrame(wire: frame.wire, envelope: frame.envelope)
    }

    /// What our profile carries now.
    func ownProfileContent() throws -> ProfileContent {
        try ProfileContent(decoding: try ownProfileFrame().envelope.payload)
    }

    /// What the peer store holds of `peer`'s post-quantum keys, or `nil` without a row.
    func postQuantum(of peer: TestPeer) -> PeerPostQuantum? {
        guard case .row(let held) = stores.peers.postQuantum(of: peer.nodeId) else {
            return nil
        }
        return held
    }

    /// Pins `other`'s profile and then its `pqkeys` frame, as their flood would bring them, `other` being another engine.
    func pinPostQuantum(of other: EngineFixture) throws {
        deliver(try other.ownProfileFrame(), from: other.me)
        deliver(try other.ownPqKeys(), from: other.me)
    }
}

enum PqFixtureError: Error {
    case nothingKept
}
