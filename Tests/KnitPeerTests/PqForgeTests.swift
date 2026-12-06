import KnitCrypto
import KnitMesh
import KnitPeer
import KnitStore
import KnitWire
import Testing

/// Trial T6's forges (the `pqxdh` contract, §8; brief 27): a classical init and a v1 DM to a pinned peer, built apart from
/// the engine, and our `pqkeys` under a fresh ML-DSA key, which keeps our KEM prekey's real signature.
@Suite struct PqForgeTests {
    private let me = IdentityKeys.generate()
    private let peer = IdentityKeys.generate()

    private func stores() throws -> MeshStores {
        let stores = MeshStores.inMemory()
        let prekey = try SignedPrekey.mint(id: 1, signedBy: peer, createdAt: 0)
        let record = PeerRecord(
            nodeId: peer.nodeId,
            name: "",
            status: "",
            publicKey: peer.bundle.encoded,
            capabilities: Capabilities.local.rawValue,
            updatedAt: 1,
            prekey: prekey.info
        )
        stores.peers.upsert(record)
        return stores
    }

    @Test func aClassicalInitAndAV1DirectMessageToThePinnedPeer() throws {
        let stores = try stores()
        let classical = try PqForge.classicalInit(
            to: peer.nodeId, content: MessageContent(body: "hi"), identity: me, stores: stores, now: 5)
        let envelope = try RelayEnvelope(decoding: classical.wire.signed)
        let enc = try #require(try ChatContent(decoding: envelope.payload).enc)
        #expect(enc.version == EncEnvelope.Version.ratchet && enc.ratchet?.initial != nil && enc.ratchet?.initial?.pq == nil)
        #expect(envelope.recipientId == peer.nodeId.string && me.bundle.isValidSignature(classical.wire.sig, for: classical.wire.signed))
        let v1 = try PqForge.v1Direct(to: peer.nodeId, content: MessageContent(body: "hi"), identity: me, stores: stores, now: 5)
        #expect(
            try ChatContent(decoding: try RelayEnvelope(decoding: v1.wire.signed).payload).enc?.version == EncEnvelope.Version.staticKeys)
        #expect(throws: PqForge.Refusal.peerNotPinned(me.nodeId)) {
            try PqForge.v1Direct(to: me.nodeId, content: MessageContent(body: "hi"), identity: me, stores: stores, now: 5)
        }
    }

    /// `reset` flags the forged init `FLAG_RESET`, a classical reset (the `pqxdh` contract, revision 41, T6); without it the
    /// init goes unflagged, as before.
    @Test func theResetForgeFlagsItsInitAndThePlainOneDoesNot() throws {
        let stores = try stores()
        for reset in [false, true] {
            let forged = try PqForge.classicalInit(
                to: peer.nodeId, content: MessageContent(body: "hi"), identity: me, stores: stores, now: 5, reset: reset)
            let enc = try #require(try ChatContent(decoding: try RelayEnvelope(decoding: forged.wire.signed).payload).enc)
            let header = try #require(enc.ratchet)
            #expect(header.initial != nil && header.initial?.pq == nil)
            #expect((header.flags & RatchetHeader.resetFlag != 0) == reset)
        }
    }

    /// A peer pinned with no prekey has no classical init to forge; one whose keys X25519 refuses, a low-order point, has
    /// neither, and says why.
    @Test func noForgeTowardAPeerWithoutUsableKeys() throws {
        let stores = MeshStores.inMemory()
        let content = MessageContent(body: "hi")
        let lowOrder = [UInt8](repeating: 0, count: RatchetCrypto.keyByteCount)
        let refusedPrekey = PrekeyInfo(
            id: 1, pub: lowOrder, sig: try peer.signature(for: RatchetCrypto.spkSigningBytes(id: 1, pub: lowOrder)))
        stores.peers.upsert(PeerRecord(nodeId: peer.nodeId, name: "", status: "", publicKey: peer.bundle.encoded, updatedAt: 1))
        #expect(throws: PqForge.Refusal.peerNotPinned(peer.nodeId)) {
            try PqForge.classicalInit(to: peer.nodeId, content: content, identity: me, stores: stores, now: 5)
        }
        stores.peers.upsert(
            PeerRecord(nodeId: peer.nodeId, name: "", status: "", publicKey: peer.bundle.encoded, updatedAt: 2, prekey: refusedPrekey))
        do {
            _ = try PqForge.classicalInit(to: peer.nodeId, content: content, identity: me, stores: stores, now: 5)
            Issue.record("a low-order prekey forges nothing")
        } catch {
            guard case .crypto(let why) = error else {
                Issue.record("expected a crypto refusal, got \(error)")
                return
            }
            #expect(error.description == why && !why.isEmpty)
        }
        let broken = try #require(PublicKeyBundle(signingKey: peer.bundle.signingKey, agreementKey: lowOrder))
        stores.peers.upsert(PeerRecord(nodeId: broken.nodeId, name: "", status: "", publicKey: broken.encoded, updatedAt: 1))
        #expect(throws: PqForge.Refusal.self) {
            try PqForge.v1Direct(to: broken.nodeId, content: content, identity: me, stores: stores, now: 5)
        }
    }

    @Test func forgedPqKeysNeedOurKeptFrame() throws {
        #expect(throws: PqForge.Refusal.noPqKeysKept) {
            try PqForge.pqKeys(identity: me, stores: try stores(), now: 5)
        }
    }
}
