import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// What a holder serves for a `keyreq`'s `pq` (the `pqxdh` contract, §5, "The answer", revisions 1 and 10; ADR
/// 2026-12.w2fp, phase 2b): in every mode, only at the version asked, and to a stranger only its own frame.
@Suite struct MeshEnginePqKeyServeTests {
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let paul = TestPeer(seed: 5)
    private let minute: Int64 = 60_000

    /// A post-quantum engine for `peer` that accepts every one of `contacts`.
    private func engine(_ peer: TestPeer, seed: UInt64, accepting contacts: [TestPeer]) throws -> EngineFixture {
        let fixture = try EngineFixture.postQuantum(peer, keychain: KeptSecretStore(peer.keys.storedForm), seed: seed)
        for contact in contacts {
            fixture.stores.conversations.accept(contact.nodeId.string)
        }
        return fixture
    }

    /// The `pqkeys` frames `fixture` wrote to `peer`, point to point.
    private func answers(_ fixture: EngineFixture, to peer: TestPeer) -> [Written] {
        fixture.transport.written.filter { $0.envelope.type == .pqkeys && $0.to == peer.nodeId && !$0.wire.relay }
    }

    /// The `keyreq`s with `pqkeys` wants `fixture` wrote.
    private func pqAsks(_ fixture: EngineFixture) -> [PqWant] {
        fixture.transport.written.flatMap { written -> [PqWant] in
            guard written.envelope.type == .keyRequest, let request = try? KeyRequestContent(decoding: written.envelope.payload) else {
                return []
            }
            return request.pq ?? []
        }
    }

    /// Post-quantum off: nothing is wanted or asked, and a `pq` ask is still answered from what is kept.
    @Test func anOffBuildAsksNothingAndStillServes() throws {
        let shut = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable)
        let bobs = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), configuration: shut, seed: 8)
        bobs.stores.conversations.accept(paul.nodeId.string)
        bobs.stores.conversations.accept(carol.nodeId.string)
        let version = EngineFixture.start - minute
        bobs.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        let frame = try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version)
        bobs.deliver(frame, from: paul)
        try bobs.pin(carol)
        bobs.link(carol)
        bobs.transport.clear()
        bobs.advance(PqKeyWants.graceMilliseconds + minute)
        #expect(pqAsks(bobs).isEmpty && bobs.engine.keyExchange.pqWants.peers.isEmpty)
        let ask = try carol.signed(
            RelayEnvelope(
                type: .keyRequest,
                id: frameIdOf("carol-ask"),
                senderId: carol.nodeId.string,
                payload: KeyRequestContent(nodeIds: [], pq: [PqWant(nodeId: paul.nodeId.string, version: version)]).encoded
            ),
            relay: false)
        bobs.deliver(ask, from: carol)
        let served = answers(bobs, to: carol)
        #expect(served.count == 1 && served.first?.wire.signed == frame.wire.signed && served.first?.wire.sig == frame.wire.sig)
        let higher = try carol.signed(
            RelayEnvelope(
                type: .keyRequest,
                id: frameIdOf("carol-ask-2"),
                senderId: carol.nodeId.string,
                payload: KeyRequestContent(nodeIds: [], pq: [PqWant(nodeId: paul.nodeId.string, version: version + 1)]).encoded
            ),
            relay: false)
        bobs.transport.clear()
        bobs.deliver(higher, from: carol)
        #expect(bobs.transport.written.isEmpty, "nothing good enough: nothing served, nothing asked onward")
    }

    /// Revision 10: a holder answers an asker outside its keep set for its own id alone, never a third party's.
    @Test func aStrangerIsAnsweredForTheHoldersOwnIdAlone() throws {
        let bobs = try engine(bob, seed: 8, accepting: [paul])
        let version = EngineFixture.start - minute
        bobs.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        bobs.deliver(try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version), from: paul)
        #expect(bobs.stores.peers.pqKeysFrame(of: paul.nodeId) != nil, "bob holds paul's frame")
        try bobs.pin(carol)
        bobs.link(carol)
        bobs.transport.clear()
        let ask = try carol.signed(
            RelayEnvelope(
                type: .keyRequest,
                id: frameIdOf("carol-probe"),
                senderId: carol.nodeId.string,
                payload: KeyRequestContent(
                    nodeIds: [], pq: [PqWant(nodeId: paul.nodeId.string, version: 0), PqWant(nodeId: bob.nodeId.string, version: 0)]
                ).encoded
            ),
            relay: false)
        bobs.deliver(ask, from: carol)
        let own = try bobs.ownPqKeys()
        let served = answers(bobs, to: carol)
        #expect(served.map(\.envelope.id) == [own.envelope.id], "bob's own frame alone, never paul's")
    }

    /// A `keyreq` from `asker` for Paul's frame and the holder's own, at any version.
    private func probe(from asker: TestPeer, label: String, holder: TestPeer) throws -> TestFrame {
        try asker.signed(
            RelayEnvelope(
                type: .keyRequest,
                id: frameIdOf(label),
                senderId: asker.nodeId.string,
                payload: KeyRequestContent(
                    nodeIds: [], pq: [PqWant(nodeId: paul.nodeId.string, version: 0), PqWant(nodeId: holder.nodeId.string, version: 0)]
                ).encoded
            ),
            relay: false)
    }

    /// Revision 12: an asker whose link never proved its id is a stranger, whatever contact its HELLO claims to be; once
    /// the link proves it, the contact is served the frames it asks for.
    @Test func anUnprovenAskerIsAStrangerAndAProvenContactIsServed() throws {
        let bobs = try engine(bob, seed: 8, accepting: [paul, carol])
        let version = EngineFixture.start - minute
        bobs.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        let pauls = try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version)
        bobs.deliver(pauls, from: paul)
        try bobs.pin(carol)
        bobs.link(carol)
        bobs.transport.unproven.insert(carol.nodeId)
        bobs.transport.clear()
        bobs.deliver(try probe(from: carol, label: "claimed", holder: bob), from: carol)
        let own = try bobs.ownPqKeys()
        #expect(answers(bobs, to: carol).map(\.envelope.id) == [own.envelope.id], "the holder's own frame alone")
        bobs.transport.unproven.remove(carol.nodeId)
        bobs.advance(10 * minute + 1000) // Past the link's memo of the frame it already carried.
        bobs.transport.clear()
        bobs.deliver(try probe(from: carol, label: "proven", holder: bob), from: carol)
        let served = answers(bobs, to: carol).map(\.envelope.id)
        #expect(served.contains(pauls.envelope.id), "a proven contact gets paul's frame: \(served)")
    }

    /// The blobs review: Alice's only linked holder is a stranger to whom she is a stranger too. It serves nothing for
    /// Paul, the want stands, and it asks Paul himself once he links.
    @Test func aStrangerHolderServesNothingAndTheWantAsksPaulOnceHeLinks() throws {
        let alices = try engine(TestPeer(seed: 1), seed: 7, accepting: [paul])
        let daves = try engine(TestPeer(seed: 4), seed: 10, accepting: [paul])
        let version = EngineFixture.start - minute
        let profile = try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version)
        let frame = try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version)
        daves.deliver(profile, from: paul)
        daves.deliver(frame, from: paul)
        #expect(daves.stores.peers.pqKeysFrame(of: paul.nodeId) != nil, "dave holds paul's frame")
        alices.deliver(profile, from: paul)
        for fixture in [alices, daves] {
            fixture.advance(1000)
            fixture.transport.clear()
        }
        let lab = EngineLab([alices, daves])
        lab.link(0, 1)
        for _ in 0..<10 {
            lab.advance(minute)
        }
        let asked = alices.transport.written.contains { written in
            written.to == daves.me.nodeId && written.envelope.type == .keyRequest
                && ((try? KeyRequestContent(decoding: written.envelope.payload))?.pq ?? []).contains { $0.nodeId == paul.nodeId.string }
        }
        #expect(asked, "dave, the only holder linked, was asked")
        #expect(!daves.transport.written.contains { $0.envelope.type == .pqkeys && $0.envelope.senderId == paul.nodeId.string })
        #expect(alices.engine.keyExchange.pqWants.peers.contains(paul.nodeId), "the want stands")
        alices.transport.clear()
        alices.link(paul)
        for _ in 0..<16 {
            lab.advance(minute)
        }
        #expect(pqAsks(alices).contains { $0.nodeId == paul.nodeId.string }, "and asks paul once he links")
        let toPaul = alices.transport.written.contains { $0.to == paul.nodeId && $0.envelope.type == .keyRequest }
        #expect(toPaul)
    }
}
