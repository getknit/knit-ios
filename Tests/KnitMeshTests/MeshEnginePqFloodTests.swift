import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our `pqkeys` flood waits for a link (the `pqxdh` contract, §4, revision 9): the frame is kept pending first, floods at
/// once while a neighbour is linked, and otherwise once at the first link-up, the same frame under the same id, a restart
/// in between included; the flag clears when it goes out, and the bytes are never signed again.
@Suite struct MeshEnginePqFloodTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)

    @Test func aPublishWithNothingLinkedFloodsOnceAtTheFirstLinkUp() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let kept = try alices.ownPqKeys()
        #expect(alices.transport.written(.pqkeys).isEmpty && alices.stores.ownProfile.pqKeysFloodPending())
        alices.link(bob)
        alices.link(carol)
        alices.advance(MeshConfiguration().healMilliseconds)
        let sent = alices.transport.written(.pqkeys)
        #expect(sent.count == 1 && sent.first?.wire.signed == kept.wire.signed && sent.first?.wire.sig == kept.wire.sig)
        #expect(sent.first?.envelope.id == kept.envelope.id && !alices.stores.ownProfile.pqKeysFloodPending())
    }

    @Test func aRestartBeforeTheFloodStillFloodsAtTheNextLinkUp() throws {
        let keychain = KeptSecretStore(alice.keys.storedForm)
        let alices = try EngineFixture.postQuantum(alice, keychain: keychain, seed: 7)
        let kept = try alices.ownPqKeys()
        let again = try EngineFixture.postQuantum(alice, stores: alices.stores, keychain: keychain, seed: 9)
        #expect(again.transport.written(.pqkeys).isEmpty && again.stores.ownProfile.pqKeysFloodPending())
        again.link(bob)
        again.link(carol)
        #expect(again.transport.written(.pqkeys).map(\.envelope.id) == [kept.envelope.id], "once, the same id")
        #expect(!again.stores.ownProfile.pqKeysFloodPending())
    }

    @Test func aPublishWhileLinkedFloodsAtOnceAndClearsTheFlag() throws {
        let ring = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm))
        let alices = EngineFixture(alice, configuration: .postQuantumOn, prekeys: ring, started: false)
        alices.transport.neighbors.append(Neighbor(nodeId: bob.nodeId, capabilities: .local))
        alices.engine.start()
        let kept = try alices.ownPqKeys()
        #expect(alices.transport.written(.pqkeys).map(\.envelope.id) == [kept.envelope.id])
        #expect(!alices.stores.ownProfile.pqKeysFloodPending())
    }
}
