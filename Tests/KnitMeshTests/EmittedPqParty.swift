import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// The encapsulation seam of one seal: the system's, recorded, when `recorded` is `nil`; else the recorded values.
final class EmittedPqEncapsulations: Sendable {
    private let taken = Lock<[EmittedPostQuantum.Draw]>([])
    private let recorded: [EmittedPostQuantum.Draw]?

    init(recorded: [EmittedPostQuantum.Draw]?) {
        self.recorded = recorded
    }

    var draws: [EmittedPostQuantum.Draw] { taken.withLock { $0 } }

    func encapsulate(to key: [UInt8]) throws(PostQuantumError) -> PostQuantumCrypto.Encapsulation {
        let hash = BlobHash(of: key).string
        if let draw = recorded?.first(where: { $0.kind == "kem" }) {
            guard draw.ekSha256 == hash, let kct = draw.kct.flatMap(Hex.decode), let secret = draw.secret.flatMap(Hex.decode) else {
                throw .encapsulation
            }
            taken.withLock { $0.append(draw) }
            return (kct, secret)
        }
        let fresh = try PostQuantumCrypto.encapsulate(to: key)
        taken.withLock { $0.append(.kem(ekSha256: hash, kct: Hex.encode(fresh.kct), secret: Hex.encode(fresh.secret))) }
        return fresh
    }
}

/// One party's session layer over a memory store, its key pairs from `seeds` in order, ready toward its peer with
/// `peerKem` when given.
final class EmittedPqParty {
    let keys: IdentityKeys
    let sessions: RatchetSessions
    let encapsulations: EmittedPqEncapsulations

    init(_ keys: IdentityKeys, seeds: [Int], recorded: [EmittedPostQuantum.Draw]?, peerKem: RatchetEngine.PeerKemKey?) throws {
        self.keys = keys
        let pairs = Lock(try seeds.map { try RatchetCrypto.KeyPair(privateKey: fixtureBytes(32, seed: $0)) })
        let seam = EmittedPqEncapsulations(recorded: recorded)
        encapsulations = seam
        let engine = RatchetEngine(
            keyPair: { pairs.withLock { $0.isEmpty ? RatchetCrypto.generateKeyPair() : $0.removeFirst() } },
            iv: { RatchetCrypto.randomNonce() },
            encapsulate: { key throws(PostQuantumError) in try seam.encapsulate(to: key) }
        )
        let store = MemoryRatchetStore()
        let target: (NodeId, Int64) -> PostQuantumTarget = { _, _ in peerKem.map { .ready($0) } ?? .classical }
        sessions = RatchetSessions(
            identity: keys, store: store, transactor: MemoryTransactor(stores: [store]), engine: engine, pqTarget: target)
    }

    /// A DM sealed to `peer` against `prekey`, as a signed chat frame.
    func seal(
        _ body: String, id: String, at sentAt: Int64, to peer: IdentityKeys, prekey: PeerPrekey
    ) throws -> (frame: WireEnvelope, envelope: EncEnvelope) {
        let content = MessageContent(body: body)
        let aad = MessageCrypto.header(id: id, senderId: keys.nodeId.string, sentAt: sentAt, thread: peer.nodeId.string)
        let plaintext = SealPlaintext(named: content.encoded, compact: MessageContentV2.encode(content))
        let answer = sessions.sealDm(to: peer.bundle, prekey: prekey, plaintext: plaintext, aad: aad, now: sentAt)
        guard case .settled(.sealed(let envelope, rootTag: _)) = answer else {
            Issue.record("expected a sealed DM, got \(answer)")
            throw EmittedPqUnsealed()
        }
        let relay = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: keys.nodeId.string,
            sentAt: sentAt,
            recipientId: peer.nodeId.string,
            payload: ChatContent(enc: envelope).encoded
        )
        let signed = relay.encoded
        return (WireEnvelope(sig: try keys.signature(for: signed), signed: signed), envelope)
    }

    /// What a DM `frame` from `peer` opens to, as `prekey` and `kem` answer its init.
    func open(_ frame: WireEnvelope, from peer: IdentityKeys, prekey: SignedPrekey, kem: KemPrekey) throws -> [UInt8]? {
        let relay = try RelayEnvelope(decoding: frame.signed)
        let enc = try #require(try ChatContent(decoding: relay.payload).enc)
        let header = try #require(enc.ratchet)
        let scheme = try #require(DmScheme(envelopeVersion: enc.version))
        let aad = MessageCrypto.header(id: relay.id, senderId: relay.senderId, sentAt: relay.sentAt, thread: keys.nodeId.string)
        let opened = sessions.open(
            RatchetSessions.Frame(header: header, scheme: scheme, nonce: scheme == .named ? enc.nonce : nil, ct: enc.ct, aad: aad),
            from: peer.bundle,
            now: relay.sentAt + 1000,
            sentAt: relay.sentAt,
            prekeys: { $0 == prekey.id ? prekey : nil },
            kemPrekeys: { $0 == kem.id ? kem : nil },
            alongside: { _ in () }
        )
        guard case .settled(.opened(let plaintext, _)) = opened else {
            return nil
        }
        return plaintext
    }
}

/// A seal that answered no sealed DM.
struct EmittedPqUnsealed: Error {}
