import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A `pqkeys` want withdrawn once none of its reasons holds (the `pqxdh` contract, §5; ADR 2026-12.w2fp, phase 2b, the 2b
/// reviews): a block drops it, a group left drops a co-member's, and revision 8's refused-init want outlives an
/// un-accept but never a block.
@Suite struct MeshEnginePqWantWithdrawalTests {
    private let alice = TestPeer(seed: 1)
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

    /// The `pqkeys` wants in every `keyreq` `fixture` wrote.
    private func pqAsks(_ fixture: EngineFixture) -> [PqWant] {
        fixture.transport.written.flatMap { written -> [PqWant] in
            guard written.envelope.type == .keyRequest, let request = try? KeyRequestContent(decoding: written.envelope.payload) else {
                return []
            }
            return request.pq ?? []
        }
    }

    /// Alice wants Paul's frame, linked to him, as a contact or as a co-member of a group she made; then `drop` takes the
    /// reason away. No `keyreq` names Paul from then on.
    private func expectWithdrawn(byContact: Bool, _ drop: (EngineFixture) -> Void) throws {
        let alices = try engine(alice, seed: 7, accepting: byContact ? [paul] : [])
        let version = EngineFixture.start - minute
        alices.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        if !byContact {
            _ = try #require(alices.engine.createGroup(with: [paul.nodeId, carol.nodeId]))
            alices.engine.wantPqKeys(of: paul.nodeId)
        }
        alices.link(paul)
        alices.advance(PqKeyWants.graceMilliseconds + minute)
        #expect(pqAsks(alices).contains { $0.nodeId == paul.nodeId.string }, "asked before")
        drop(alices)
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty, "withdrawn at once")
        alices.transport.clear()
        alices.advance(PqKeyWants.graceMilliseconds + 1000)
        alices.advance(PqKeyWants.maxCooldownMilliseconds)
        alices.engine.wantPqKeys(of: paul.nodeId)
        alices.advance(PqKeyWants.maxCooldownMilliseconds)
        #expect(!pqAsks(alices).contains { $0.nodeId == paul.nodeId.string }, "never asked again")
    }

    @Test func aBlockWithdrawsTheWantAndNothingAsksAgain() throws {
        try expectWithdrawn(byContact: true) { $0.engine.block(paul.nodeId) }
    }

    @Test func leavingTheGroupWithdrawsACoMembersWant() throws {
        try expectWithdrawn(byContact: false) { fixture in
            let group = fixture.stores.groups.groups().first { !$0.hasLeft }
            _ = group.map { fixture.engine.leaveGroup($0.id) }
        }
    }

    @Test func aRefusedInitRaisesNothingForABlockedPeerAndOutlivesAnUnaccept() throws {
        let alices = try engine(alice, seed: 7, accepting: [paul])
        let version = EngineFixture.start - minute
        alices.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        alices.deliver(try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version), from: paul)
        alices.deliver(
            try paul.profile(publishedAt: EngineFixture.start, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: EngineFixture.start),
            from: paul)
        #expect(alices.engine.keyExchange.pqWants.peers == [paul.nodeId], "a keep-set want for the newer pqv")
        alices.engine.wantPqKeys(of: paul.nodeId, reason: .refusedClassicalInit)
        // Its keep-set reason goes (as an un-accept would take it); the refused init's stands.
        alices.engine.prunePqWants(MeshEngine.PqWantHolds(blocked: [], known: Acquaintances(reading: alices.engine), keepSet: []))
        #expect(alices.engine.keyExchange.pqWants.peers == [paul.nodeId], "revision 8's want outlives the un-accept")
        alices.engine.block(paul.nodeId)
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty)
        alices.engine.wantPqKeys(of: paul.nodeId, reason: .refusedClassicalInit)
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty, "a blocked peer's refusal raises nothing")
    }
}
