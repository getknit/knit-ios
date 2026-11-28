import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

extension MeshEngineFlooredResetTests {
    /// `ResetOverRelayLabTest.aFollowUpAheadOfItsResetOpensAfterItsSignatureHasMetTheGuardFourTimes` at knit-next `main`
    /// (the same bytes opening later): Android's follow-up X, sealed under its second reset and carrying that init,
    /// reaches us ahead of the reset we adopt, fails, and reopens its id under a guard. Three more copies of the same bytes
    /// are delivered on the guard's tries and fail, a fourth inside the window is refused as spent, and none marks the id.
    /// The floor ends and we adopt the second reset with X out of our custody, so its backlog cannot reach it. Fifteen
    /// minutes after the failure one more copy comes: the signature's tries have refilled, and X opens inside the guard's
    /// 22 minutes. A cap that never refilled would have refused it.
    @Test func aFollowUpAheadOfItsResetOpensAfterItsSignatureHasMetTheGuardFourTimes() throws {
        let shape = try floored()
        let (fixture, android) = (shape.fixture, shape.android)
        let prekey = try fixture.ourPrekey()
        fixture.clock.advance(5 * Self.second)
        let id = frameIdOf("follow-up")
        let followUp = try android.dm("a follow-up ahead of its reset", to: me, prekey: prekey, id: id, sentAt: now + 71 * Self.second)
        fixture.deliver(followUp, from: android)
        let failedAt = fixture.clock.monotonicMilliseconds()
        #expect(fixture.stores.messages.message(id) == nil, "the follow-up did not open")
        #expect(fixture.engine.routerCounters.reopenGuardsArmed == 1, "and its failure armed a guard")

        for _ in 0..<ReopenGuards.triesPerWindow {
            fixture.deliver(followUp, from: carol)
        }
        fixture.deliver(followUp, from: bob)
        let counts = fixture.engine.routerCounters
        #expect(counts.guardedDelivered == ReopenGuards.triesPerWindow && counts.reopenedSpent == 1, "three tries, then spent")
        #expect(counts.deduplicated == 0 && fixture.stores.messages.message(id) == nil, "none opened, none marked the id")
        #expect(fixture.resetsSent(to: alice).isEmpty, "and none was evidence")

        fixture.stores.custody.remove(id)
        clock(shape, at: 10 * Self.second + Self.minute)
        fixture.engine.reopenFlooredResets()
        #expect(fixture.engine.flooredCounts.flooredResetsAdopted == 1, "the second reset adopted")
        #expect(fixture.stores.messages.message(id) == nil, "with X out of custody, its backlog had nothing to open")

        fixture.clock.advance(failedAt + 15 * 60_000 - fixture.clock.monotonicMilliseconds())
        fixture.deliver(followUp, from: carol)
        #expect(fixture.stores.messages.message(id)?.body == "a follow-up ahead of its reset", "the tries refilled, and X opened")
        #expect(fixture.clock.monotonicMilliseconds() - failedAt < ReopenGuards.guardMilliseconds, "inside the guard")
        #expect(fixture.engine.router.guardedSender(of: id, now: fixture.clock.monotonicMilliseconds()) == nil, "settled")
        #expect(fixture.ratchetRecords(of: alice).session?.lastResetSentAt == 0, "we never reset back")
    }
}
