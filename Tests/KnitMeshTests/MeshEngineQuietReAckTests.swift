import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The ✓✓ of an abandoned init toward a peer we are quiet toward (the `pqxdh` contract, §9, revision 22, F2; #377): held
/// apart, never sealed by the heal, released by the user's accept, and dropped by a block. The state is crafted, since a side
/// whose own init was abandoned has sealed and so is never quiet: Alice's marked intro leaves us her quiet responder, and
/// the ledger holds ✓✓ under another root.
@Suite struct MeshEngineQuietReAckTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private var now: Int64 { EngineFixture.start }
    private static let intro = MessageContent(
        body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Alice", status: "", contactRequest: true))
    private static let abandoned: Int64 = 42
    private static let acked = (0..<3).map { frameIdOf("alices-dm-\($0)") }

    /// We are Alice's quiet responder, and the ledger holds ✓✓ of ours to her under ``abandoned``.
    private func rig() throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.link(alice)
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        let session = try #require(fixture.ratchetRecords(of: alice).session)
        #expect(!session.weAreInitiator && session.sendEpoch == 0, "a quiet responder")
        for (index, id) in Self.acked.enumerated() {
            let stamp = fixture.clock.wallMilliseconds()
            let author = alice.nodeId.string
            fixture.engine.reAcks.record(acked: id, author: author, rootTag: Self.abandoned, receiptId: "r\(index)", now: stamp)
        }
        fixture.transport.clear()
        return (fixture, android)
    }

    private func sealedAcks(_ fixture: EngineFixture, _ android: AndroidPeer) -> Set<String> {
        Set(fixture.sealedReceipts(to: android).compactMap { android.receiptAcks($0, from: me) }.flatMap(\.self))
    }

    @Test func heldApartThroughTheHealAndSealedOnceTheUserAccepts() throws {
        let (fixture, android) = try rig()
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: Self.abandoned)
        #expect(fixture.engine.presentation.quietReAcks.holds(alice.nodeId))
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0, "never in the heal's hold")
        fixture.engine.heal()
        #expect(sealedAcks(fixture, android).isEmpty, "nothing sealed while we are quiet")
        #expect(fixture.ratchetRecords(of: alice).session?.sendEpoch == 0, "still quiet")

        fixture.stores.conversations.accept(alice.nodeId.string)
        fixture.engine.onAccepted(alice.nodeId)
        #expect(sealedAcks(fixture, android) == Set(Self.acked), "sealed once accepted")
        #expect(!fixture.engine.presentation.quietReAcks.holds(alice.nodeId))
    }

    @Test func aBlockDropsWhatWasHeldApart() throws {
        let (fixture, android) = try rig()
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: Self.abandoned)
        fixture.engine.block(alice.nodeId)
        #expect(!fixture.engine.presentation.quietReAcks.holds(alice.nodeId))
        fixture.engine.unblock(alice.nodeId)
        fixture.stores.conversations.accept(alice.nodeId.string)
        fixture.engine.onAccepted(alice.nodeId)
        #expect(sealedAcks(fixture, android).isDisjoint(with: Self.acked), "nothing held came back")
    }

    /// No session held is not "no longer quiet": with the row forgotten while ids wait apart, a heal releases nothing, the
    /// peer's new init makes us her quiet responder again, and nothing is sealed until the user accepts her.
    @Test func aForgottenRowReleasesNothingUntilTheAccept() throws {
        let (fixture, android) = try rig()
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: Self.abandoned)
        fixture.stores.ratchet.deletePeer(alice.nodeId)
        fixture.engine.heal()
        #expect(fixture.engine.presentation.quietReAcks.holds(alice.nodeId), "no session is no release")
        let fresh = try AndroidPeer(alice)
        fixture.deliver(
            try fresh.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-2"), sentAt: now), from: fresh)
        #expect(fixture.ratchetRecords(of: alice).session?.sendEpoch == 0, "her quiet responder again")
        fixture.engine.heal()
        #expect(sealedAcks(fixture, fresh).isEmpty && sealedAcks(fixture, android).isEmpty, "nothing sealed")
        #expect(Self.acked.allSatisfy { fixture.engine.reAcks.entry($0, author: alice.nodeId.string)?.rootTag == Self.abandoned })
        fixture.stores.conversations.accept(alice.nodeId.string)
        fixture.engine.onAccepted(alice.nodeId)
        #expect(sealedAcks(fixture, fresh) == Set(Self.acked), "sealed once accepted")
    }

    /// Nothing is held or sealed when the root held is still the one named, or nothing the ledger filed is under it.
    @Test func nothingMovesUnderTheRootHeldOrAnEmptyLedger() throws {
        let (fixture, android) = try rig()
        let current = try #require(fixture.engine.ratchet.rootTag(of: alice.nodeId))
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: current)
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: Self.abandoned + 1)
        #expect(!fixture.engine.presentation.quietReAcks.holds(alice.nodeId) && sealedAcks(fixture, android).isEmpty)
    }

    /// Ids held apart past the ledger's TTL are gone by the accept: nothing is sealed.
    @Test func idsHeldApartPastTheTTLSealNothingOnTheAccept() throws {
        let (fixture, android) = try rig()
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: Self.abandoned)
        fixture.clock.advance(DmReAckLedger().ttlMilliseconds)
        fixture.stores.conversations.accept(alice.nodeId.string)
        fixture.engine.onAccepted(alice.nodeId)
        #expect(sealedAcks(fixture, android).isEmpty)
    }

    /// A quiet read that fails is the safe side: the ids wait apart, never sealed.
    @Test func aQuietReadThatFailsHoldsApart() throws {
        let failable = FailableStores()
        let fixture = try EngineFixture.ratcheting(me, stores: failable.stores)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.link(alice)
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        let stamp = fixture.clock.wallMilliseconds()
        fixture.engine.reAcks.record(acked: Self.acked[0], author: alice.nodeId.string, rootTag: Self.abandoned, receiptId: "r", now: stamp)
        fixture.transport.clear()
        failable.blocks.failsReads = true
        fixture.engine.reAckAbandonedEra(of: alice.nodeId, abandoning: Self.abandoned)
        failable.blocks.failsReads = false
        #expect(fixture.engine.presentation.quietReAcks.holds(alice.nodeId) && sealedAcks(fixture, android).isEmpty)
    }

    /// The hold apart ages out at the ledger's TTL after its newest hold, and a clock stepped back drops it too.
    @Test func theHoldApartAgesOutAtTheLedgersTTL() {
        var held = QuietReAcks(ttlMilliseconds: 1000)
        let author = alice.nodeId
        held.hold(["a", "b"], for: author, now: 10_000)
        held.hold(["b", "c"], for: author, now: 10_500)
        #expect(held.take(for: author, now: 11_499) == ["a", "b", "c"], "kept from the newest hold, an id held once")
        held.hold(["a"], for: author, now: 10_000)
        held.expire(now: 11_000)
        #expect(!held.holds(author), "past the TTL")
        held.hold(["a"], for: author, now: 10_000)
        held.expire(now: 9999)
        #expect(!held.holds(author), "dated ahead of now")
    }
}
