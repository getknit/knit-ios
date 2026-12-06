public import KnitCrypto
public import KnitMesh
import KnitStore
public import KnitWire

/// knit-peer's trial T6 forges (the `pqxdh` contract, §8, "Interop run, flip and trials"; brief 27): frames a downgrading or
/// forging peer would send, built here from our identity and the stores, never through the engine's send paths, so no app
/// build reaches them and nothing we hold moves. The caller injects the signed bytes on every link (``LyingRadio``).
///
/// - ``classicalInit(to:content:identity:stores:now:reset:)``: a DM to a peer that has locked us, sealed under a fresh
///   classical init, as a build that lost the peer's `pqkeys` would, flagged `FLAG_RESET` as a classical reset when asked;
///   the session we hold with it is left as it is.
/// - ``v1Direct(to:content:identity:stores:now:)``: the same DM in the v1 form.
/// - ``pqKeys(identity:stores:now:)``: our `pqkeys` frame at the next version, its KEM prekey's real signature kept, its
///   ML-DSA key a fresh one, which a peer that pinned ours refuses (`pqPinRefused`).
public enum PqForge {
    /// Why nothing was forged.
    public enum Refusal: Error, Equatable, CustomStringConvertible {
        /// The peer has no pinned bundle, or no verified prekey for a ratchet init.
        case peerNotPinned(NodeId)
        /// We keep no `pqkeys` frame of our own to forge from.
        case noPqKeysKept
        /// A key or a seal refused.
        case crypto(String)

        public var description: String {
            switch self {
            case .peerNotPinned(let peer):
                "\(peer) has no pinned bundle and prekey"
            case .noPqKeysKept:
                "no pqkeys frame of ours is kept"
            case .crypto(let why):
                why
            }
        }
    }

    /// A signed frame and its id.
    public struct Forged: Sendable, Equatable {
        public let wire: WireEnvelope
        public let id: String
    }

    /// `content` to `peer` under a fresh classical X3DH init, v2, signed and flooded as a DM, under a fresh id at `now`. With
    /// `reset`, the header carries `FLAG_RESET`, as the app's reset seal sets it (`RatchetSessions+Commit.swift`'s
    /// `resetFlag: stamp != nil`): on the init, before the AEAD, so a classical reset (the `pqxdh` contract, revision 41, T6).
    public static func classicalInit(
        to peer: NodeId, content: MessageContent, identity: IdentityKeys, stores: MeshStores, now: Int64, reset: Bool = false
    ) throws(Refusal) -> Forged {
        guard let record = stores.peers.peer(peer), let bundle = PublicKeyBundle(encoded: record.publicKey),
            let prekey = record.prekey.flatMap({ PeerPrekey(verifying: $0, signedBy: bundle) })
        else {
            throw .peerNotPinned(peer)
        }
        let id = newId()
        let aad = MessageCrypto.header(id: id, senderId: identity.nodeId.string, sentAt: now, thread: peer.string)
        let engine = RatchetEngine()
        do {
            let initiation = try engine.initiate(peerId: peer, identity: identity, peerIdentity: bundle, peerPrekey: prekey, now: now)
            guard
                let sealed = try engine.seal(
                    initiation.session,
                    plaintext: SealPlaintext(named: content.encoded),
                    aad: aad,
                    peerPrekey: prekey,
                    now: now,
                    resetFlag: reset
                )
            else {
                throw Refusal.crypto("the classical init would not seal")
            }
            let enc = EncEnvelope(
                version: sealed.scheme.envelopeVersion, nonce: sealed.nonce ?? [], ct: sealed.ct, keys: [], ratchet: sealed.header)
            return try signed(dm: enc, id: id, to: peer, identity: identity, now: now)
        } catch let refusal as Refusal {
            throw refusal
        } catch {
            throw .crypto("\(error)")
        }
    }

    /// `content` to `peer` in the v1 form, signed and flooded as a DM under a fresh id at `now`.
    public static func v1Direct(
        to peer: NodeId, content: MessageContent, identity: IdentityKeys, stores: MeshStores, now: Int64
    ) throws(Refusal) -> Forged {
        guard let record = stores.peers.peer(peer), let bundle = PublicKeyBundle(encoded: record.publicKey) else {
            throw .peerNotPinned(peer)
        }
        let id = newId()
        let aad = MessageCrypto.header(id: id, senderId: identity.nodeId.string, sentAt: now, thread: peer.string)
        let sealed: EncEnvelope?
        do {
            sealed = try MessageCrypto.seal(content.encoded, header: aad, to: [peer: bundle])
        } catch {
            throw .crypto("\(error)")
        }
        guard let sealed else {
            throw .crypto("v1 refused the peer's key")
        }
        return try signed(dm: sealed, id: id, to: peer, identity: identity, now: now)
    }

    /// Our kept `pqkeys` frame forged at the next version under a fresh ML-DSA-87 key: the KEM prekey and its Ed25519
    /// signature are our own, the identity key and its signature are not. Never kept as ours.
    public static func pqKeys(identity: IdentityKeys, stores: MeshStores, now: Int64) throws(Refusal) -> Forged {
        guard case .kept(let kept, _) = stores.ownProfile.keptPqKeys(), let envelope = try? RelayEnvelope(decoding: kept.signed),
            let content = try? PqKeysContent(decoding: envelope.payload)
        else {
            throw .noPqKeysKept
        }
        let version = max(now, content.version + 1)
        let seed = Array(PostQuantumCrypto.newKemSeed().prefix(PostQuantumCrypto.identitySeedByteCount))
        let forged: PqKeysContent
        do {
            let publicKey = try PostQuantumCrypto.identityPublicKey(seed: seed)
            let bytes = RatchetCrypto.pqKeysSigningBytes(
                nodeId: identity.nodeId, bundle: identity.bundle, version: version, kemId: content.kem.id, kemPub: content.kem.pub)
            let signature = try PostQuantumCrypto.identitySignature(for: bytes, seed: seed)
            forged = PqKeysContent(version: version, kem: content.kem, idk: PqIdentity(pub: publicKey, sig: signature))
        } catch {
            throw .crypto("\(error)")
        }
        let id = newId()
        let frame = RelayEnvelope(type: .pqkeys, id: id, senderId: identity.nodeId.string, sentAt: now, payload: forged.encoded)
        return try sign(frame, identity: identity)
    }

    private static func signed(
        dm enc: EncEnvelope, id: String, to peer: NodeId, identity: IdentityKeys, now: Int64
    ) throws(Refusal) -> Forged {
        let envelope = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: identity.nodeId.string,
            sentAt: now,
            recipientId: peer.string,
            payload: ChatContent(enc: enc).encoded
        )
        return try sign(envelope, identity: identity)
    }

    private static func sign(_ envelope: RelayEnvelope, identity: IdentityKeys) throws(Refusal) -> Forged {
        let signed = envelope.encoded
        guard let sig = try? identity.signature(for: signed) else {
            throw .crypto("the identity refused to sign")
        }
        return Forged(wire: WireEnvelope(relay: true, sig: sig, signed: signed), id: envelope.id)
    }

    private static func newId() -> String {
        var generator = SystemRandomNumberGenerator()
        return FrameId.generate(using: &generator)
    }
}
