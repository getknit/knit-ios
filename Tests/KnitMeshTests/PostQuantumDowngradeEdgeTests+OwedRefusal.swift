import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A counted refusal whose reset does not go stays owed per sender (the `pqxdh` contract, §8, revision 37): not ready, inside
/// our 6 h floor, or declined. It is retried uncounted at the sender's pin and at each heal, its lock and era gates run
/// again, a decline backing off from 60 s, and it expires a day after its newest refusal.
extension PostQuantumDowngradeEdgeTests {
    private func refusedV1(_ fixture: EngineFixture, _ tag: String) throws -> TestFrame {
        try bob.directMessage("v1 \(tag)", to: alice, id: frameIdOf(tag), sentAt: fixture.clock.wallMilliseconds())
    }

    private func owed(_ fixture: EngineFixture) -> OwedRemnantReset? {
        fixture.engine.postQuantumState.remnantResets.owed(bob.nodeId)
    }

    /// Not ready at the refusal (bob's keys aged out): the reset is owed, and his renewed `pqkeys` pin sends it.
    @Test func aRefusalNotReadyStaysOwedAndGoesAtThePin() throws {
        let (fixture, _) = try locked()
        fixture.advance(29 * Self.day)
        fixture.deliver(try refusedV1(fixture, "aged"), from: bob)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(owed(fixture)?.remnant == false && owed(fixture)?.frameId == frameIdOf("aged"), "owed for the refused frame")
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf("pqkeys-renewed"), sentAt: now), from: bob)
        #expect(resetLines(fixture) == 1 && owed(fixture) == nil, "the pin sent it and settled the debt")
        #expect(refusals(fixture) == 1, "a retry counts nothing")
    }

    /// Inside our 6 h floor at the refusal: owed, and the first heal once the floor opens sends it.
    @Test func aRefusalInsideOurFloorStaysOwedAndGoesAtTheHeal() throws {
        let (fixture, _) = try locked()
        fixture.engine.ratchet.lastUnreadableResetAt[bob.nodeId] = fixture.clock.wallMilliseconds()
        fixture.deliver(try refusedV1(fixture, "floored"), from: bob)
        #expect(resetLines(fixture) == 0 && owed(fixture) != nil)
        fixture.engine.heal()
        #expect(resetLines(fixture) == 0 && owed(fixture) != nil, "still floored")
        fixture.engine.ratchet.lastUnreadableResetAt[bob.nodeId] = 0
        fixture.engine.heal()
        #expect(resetLines(fixture) == 1 && owed(fixture) == nil)
    }

    /// A declined reset backs off from 60 s, doubling, and a copy of the refused frame neither counts nor re-raises it.
    @Test func aDeclinedRefusalsResetBacksOffAndExpiresADayOn() throws {
        let (fixture, _) = try locked(capabilities: Self.noRatchet)
        let frame = try refusedV1(fixture, "declined")
        fixture.deliver(frame, from: bob)
        guard let first = owed(fixture) else {
            Issue.record("the declined reset is owed")
            return
        }
        #expect(first.declines == 1 && first.retryAt == fixture.clock.monotonicMilliseconds() + RemnantResets.firstRetryMilliseconds)
        fixture.engine.heal()
        #expect(owed(fixture)?.declines == 1, "inside the back-off")
        fixture.advance(RemnantResets.firstRetryMilliseconds)
        fixture.engine.heal()
        #expect(owed(fixture)?.declines == 2, "retried past it, declined again, backing off further")
        #expect(refusals(fixture) == 1)
        // A day after the refusal the entry settles with nothing sent.
        fixture.advance(RemnantResets.ttlMilliseconds)
        fixture.engine.heal()
        #expect(owed(fixture) == nil && resetLines(fixture) == 0)
    }

    /// A newer refusal takes the entry over and keeps its declines; an older one leaves it as it is.
    @Test func aNewerRefusalTakesTheEntryOverAndAnOlderOneDoesNot() throws {
        let (fixture, _) = try locked(capabilities: Self.noRatchet)
        fixture.deliver(try refusedV1(fixture, "first"), from: bob)
        let older = try bob.directMessage("v1 older", to: alice, id: frameIdOf("older"), sentAt: fixture.clock.wallMilliseconds() - 1000)
        fixture.deliver(older, from: bob)
        #expect(owed(fixture)?.frameId == frameIdOf("first"), "an older frame keeps the entry")
        fixture.advance(1000)
        fixture.deliver(try refusedV1(fixture, "newer"), from: bob)
        #expect(owed(fixture)?.frameId == frameIdOf("newer"), "a newer frame takes it over")
        #expect((owed(fixture)?.declines ?? 0) >= 2, "its declines carried over")
    }

    /// The one-off want for bob's keys ends when his debt does (revision 42): a day on, the debt expires and the want goes
    /// with it, though the heal's not-ready retries kept raising it.
    @Test func theOneOffWantEndsWithItsDebt() throws {
        let (fixture, _) = try locked()
        fixture.advance(29 * Self.day)
        fixture.deliver(try refusedV1(fixture, "aged"), from: bob)
        #expect(owed(fixture) != nil && fixture.engine.keyExchange.pqWants.peers.contains(bob.nodeId))
        fixture.clock.advance(RemnantResets.ttlMilliseconds)
        fixture.engine.heal()
        #expect(owed(fixture) == nil, "the debt expired")
        #expect(!fixture.engine.keyExchange.pqWants.peers.contains(bob.nodeId), "and the want with it")
    }

    /// A debt evicted from a full table ends the one-off want that lived with it (revision 42): bob's, the oldest of a table
    /// of direct debts, goes for carol's, and no ask names him past the grace.
    @Test func anEvictedDebtEndsItsWant() throws {
        let (fixture, _) = try locked()
        fixture.advance(29 * Self.day)
        fixture.deliver(try refusedV1(fixture, "aged"), from: bob)
        guard let bobs = owed(fixture) else {
            Issue.record("bob's debt is owed")
            return
        }
        #expect(fixture.engine.keyExchange.pqWants.peers.contains(bob.nodeId))
        for index in 1..<RemnantResets.maxPeers {
            let bytes = [0xEE, UInt8(index >> 8), UInt8(index & 0xFF)] + [UInt8](repeating: 2, count: NodeId.byteCount - 3)
            let peer = try #require(NodeId(bytes: bytes))
            let debt = OwedRemnantReset(
                frameId: "f", sentAt: 0, initAt: 0, owedAt: bobs.owedAt + Int64(index), declines: 0, retryAt: .max)
            fixture.engine.postQuantumState.remnantResets.owe(peer, debt)
        }
        let carol = TestPeer(seed: 3)
        fixture.stores.conversations.accept(carol.nodeId.string)
        let refused = try carol.directMessage("v1", to: alice, id: frameIdOf("carol"), sentAt: fixture.clock.wallMilliseconds())
        fixture.engine.oweResetAfterRefusal(from: carol.nodeId, envelope: refused.envelope, now: fixture.clock.wallMilliseconds())
        #expect(owed(fixture) == nil, "bob's debt, the oldest, was evicted")
        #expect(!fixture.engine.keyExchange.pqWants.peers.contains(bob.nodeId), "and his want with it")
        fixture.link(bob)
        fixture.transport.clear()
        fixture.advance(PqKeyWants.graceMilliseconds + 60_000)
        let asks = fixture.transport.written(.keyRequest).compactMap { try? KeyRequestContent(decoding: $0.envelope.payload) }
        #expect(!asks.contains { $0.pq?.contains { $0.nodeId == bob.nodeId.string } == true }, "no ask names him")
    }
}
