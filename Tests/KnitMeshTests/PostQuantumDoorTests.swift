import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The unsigned door on post-quantum (the `pqxdh` contract, §6, revision 10), across two engines: no unsigned frame carrying
/// a KEM half reaches any key work.
@Suite struct PostQuantumDoorTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)

    /// An unsigned v3 carrying a copied v4 init (the `pqxdh` contract, §6, revision 10): refused at the door as `.unsigned`,
    /// before any key work, with no session row.
    @Test func anUnsignedV3CarryingACopiedV4InitIsRefusedAtTheDoorWithNoKeyWork() throws {
        let decapsulations = Lock(0)
        let counting: PostQuantumCrypto.Decapsulate = { kct, seed throws(PostQuantumError) in
            decapsulations.withLock { $0 += 1 }
            return try PostQuantumCrypto.decapsulate(kct, seed: seed)
        }
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let bobs = EngineFixture(
            bob,
            configuration: .postQuantumOn,
            prekeys: try PrekeyRing.load(for: bob.keys, from: bobKeys),
            seed: 12,
            ratchetEngine: RatchetEngine(decapsulate: counting)
        )
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11)
        try alices.pinPostQuantum(of: bobs)
        bobs.deliver(try alices.ownProfileFrame(), from: alice)
        #expect(alices.postQuantum(of: bob)?.kem != nil)
        _ = try #require(alices.engine.sendDirectMessage("hello", to: bob.nodeId))
        let sent = try #require(alices.transport.written(.chat).last)
        let v4 = try #require(try ChatContent(decoding: sent.envelope.payload).enc)
        #expect(v4.version == EncEnvelope.Version.pqInit)
        let copied = EncEnvelope(version: EncEnvelope.Version.compactRatchet, nonce: [], ct: v4.ct, keys: [], ratchet: v4.ratchet)
        let envelope = RelayEnvelope(
            type: .chat,
            id: frameIdOf("unsigned-copy"),
            senderId: alice.nodeId.string,
            sentAt: sent.envelope.sentAt,
            recipientId: bob.nodeId.string,
            payload: ChatContent(enc: copied).encoded
        )
        let unsigned = TestFrame(wire: WireEnvelope(relay: false, sig: [], signed: envelope.encoded), envelope: envelope)
        let refused = bobs.engine.dropped[.unsigned] ?? 0
        bobs.deliver(unsigned, from: alice)
        #expect(bobs.engine.dropped[.unsigned] == refused + 1)
        #expect(bobs.ratchetRecords(of: alice).session == nil)
        #expect(decapsulations.withLock { $0 } == 0)
    }
}
