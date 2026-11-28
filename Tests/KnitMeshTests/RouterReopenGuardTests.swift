import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The reopen guard in the router (knit-next `bfdbad276`): `SeenSetTest`'s cases that read the marks and
/// `MeshRouterTest`'s guarded cases at knit-next `main`, on both doors, since this router keeps two sets and one guard table.
/// The engine's half (who may be delivered, who reopens, who settles) is `MeshEngineReopenGuardTests`.
@Suite struct RouterReopenGuardTests {
    private let bob = fixtureNodeId(2)
    private let carol = fixtureNodeId(3)
    private static let window = SeenSet.defaultWindowMilliseconds
    private static let alice = "alice"

    private func radio(_ id: String, from neighbor: NodeId? = nil) -> InboundFrame {
        let envelope = RelayEnvelope(type: .chat, id: id, senderId: Self.alice, payload: [])
        return InboundFrame(wire: WireEnvelope(relay: true, sig: [1], signed: envelope.encoded), envelope: envelope, from: neighbor ?? bob)
    }

    private func pulled(_ id: String) -> RelayEnvelope {
        RelayEnvelope(type: .chat, id: id, senderId: Self.alice, payload: [])
    }

    @Test func anIdCanBeReopenedOnceInsideItsWindowAndNotAgain() {
        var router = Router()
        let dm = frameIdOf("dm")
        let first = [router.admit(radio(dm), now: 1000), router.admit(radio(dm), now: 1000)]
        let reopened = router.reopen(dm, sender: Self.alice, now: 1000)
        router.settle(dm, sender: Self.alice, spool: false, now: 1000)
        let twice = router.reopen(dm, sender: Self.alice, now: 1000)
        let unknown = router.reopen(frameIdOf("other"), sender: Self.alice, now: 1000)
        #expect(first == [.new, .duplicate], "the copy custody served is a duplicate")
        #expect(reopened, "the first reopen admits the sender's re-seal")
        #expect(!twice && router.admit(radio(dm), now: 1000) == .duplicate, "a second reopen inside the window is refused")
        #expect(!unknown, "an id neither set saw has nothing to reopen")
        let later = 1000 + Self.window + 1
        #expect(router.admit(radio(dm), now: later) == .new, "a new window")
        let again = router.reopen(dm, sender: Self.alice, now: later)
        #expect(again, "and a new reopen")
    }

    @Test func aReopenedIdStaysUnmarkedUntilItSettles() {
        var router = Router()
        let dm = frameIdOf("dm")
        _ = router.admit(radio(dm), now: 1000)
        let reopened = router.reopen(dm, sender: Self.alice, now: 1000)
        #expect(reopened && router.guardedSender(of: dm, now: 1000) == ExactKey(Self.alice), "the reopen leaves a guard")
        #expect(router.admit(radio(dm), now: 1001) == .guarded, "no copy marks a guarded id")
        #expect(router.admitPulled(envelope: pulled(dm), now: 1001) == .guarded, "by either door")
        router.markOwn(dm, now: 1001)
        #expect(!router.marks(dm, now: 1001), "not even our own mark")
        #expect(router.counters.deduplicated == 0 && router.counters.admitted == 1 && router.counters.spoolReopened == 1)

        router.settle(dm, sender: Self.alice, spool: false, now: 61_000)
        #expect(router.guardedSender(of: dm, now: 61_000) == nil, "a copy opened: the guard ends")
        #expect(router.marks(dm, now: 61_000) && router.admit(radio(dm), now: 61_001) == .duplicate, "and the id is marked")
    }

    @Test func aGuardNoCopyOpensLapsesAndTheNormalPathResumes() {
        var router = Router()
        let dm = frameIdOf("dm")
        _ = router.admit(radio(dm), now: 1000)
        _ = router.reopen(dm, sender: Self.alice, now: 1000)
        let lapse = 1000 + ReopenGuards.guardMilliseconds
        #expect(router.admit(radio(dm), now: lapse - 1) == .guarded, "still guarded just short of the lapse")
        let spent = router.takeGuarded(dm, .verified(signature: [1]), now: lapse)
        #expect(!spent, "a lapsed guard has no tries to spend")
        #expect(router.admit(radio(dm), now: lapse) == .new, "the next copy is marked as it always was")
        let rearmed = router.reopen(dm, sender: Self.alice, now: lapse)
        #expect(rearmed, "and fails into a fresh reopen")
        router.settle(dm, sender: Self.alice, spool: false, now: lapse)
        #expect(router.marks(dm, now: lapse))
    }

    @Test func aSettleOfAnIdWithNoGuardIsANoOp() {
        var router = Router()
        router.settle(frameIdOf("never"), sender: Self.alice, spool: false, now: 1000)
        router.settle(frameIdOf("never"), sender: Self.alice, spool: true, now: 1000)
        #expect(!router.marks(frameIdOf("never"), now: 1000) && router.seenCount == 0 && router.spoolSeenCount == 0)
    }

    @Test func aSettleMarksTheSetOfTheRouteThatOpenedIt() {
        var router = Router()
        let (viaRadio, viaSpool) = (frameIdOf("radio"), frameIdOf("spool"))
        _ = router.admit(radio(viaRadio), now: 0)
        _ = router.admitPulled(envelope: pulled(viaSpool), now: 0)
        _ = router.reopen(viaRadio, sender: Self.alice, now: 1)
        _ = router.reopen(viaSpool, sender: Self.alice, now: 1)
        #expect(router.seenCount == 0 && router.spoolSeenCount == 0, "a reopen takes the id out of both sets")
        router.settle(viaRadio, sender: Self.alice, spool: true, now: 2)
        router.settle(viaSpool, sender: Self.alice, spool: false, now: 2)
        #expect(router.spoolSeenCount == 1 && router.seenCount == 1, "each in the set of the route that opened it")
        #expect(router.admitPulled(envelope: pulled(viaRadio), now: 3) == .duplicate && router.admit(radio(viaSpool), now: 3) == .duplicate)
    }

    /// `MeshRouterTest`'s guarded cases at the router: a verified copy is delivered up to its tries, a refused one spends
    /// nothing, and none is marked, relayed or counted as an overhear, so a pending relay of the id still fires to the
    /// neighbour it was heard from second.
    @Test func aGuardedCopyIsNeverAnOverhearAndSpendsATryOnlyOnceVerified() {
        var router = Router()
        let dm = frameIdOf("dm")
        let first = radio(dm)
        _ = router.admit(first, now: 0)
        _ = router.relay(first, neighbors: [bob, carol], jitter: 100, now: 0)
        _ = router.reopen(dm, sender: Self.alice, now: 1)
        for neighbor in [carol, bob, carol] {
            #expect(router.admit(radio(dm, from: neighbor), now: 2) == .guarded)
        }
        #expect(router.counters.suppressed == 0 && router.pendingRelayCount == 1, "no guarded copy cancels the relay")
        #expect(router.fireDue(now: 100, neighbors: [bob, carol]).map(\.to) == [carol], "and it fires as it would have")

        let refusals = [router.takeGuarded(dm, .unverified, now: 2), router.takeGuarded(dm, .unread, now: 2)]
        let tries = (0..<4).map { _ in router.takeGuarded(dm, .verified(signature: [9]), now: 2) }
        let fresh = router.takeGuarded(dm, .verified(signature: [8]), now: 2)
        #expect(refusals == [false, false] && tries == [true, true, true, false] && fresh)
        let counts = router.counters
        #expect(counts.reopenedUnverified == 1 && counts.reopenedUnread == 1 && counts.reopenedSpent == 1 && counts.guardedDelivered == 4)
        #expect(!router.marks(dm, now: 2) && counts.relayed == 1 && router.pendingRelayCount == 0, "nothing marked or scheduled")
    }

    /// A reopen finds the id in whichever set holds it, since both doors read both.
    @Test func aReopenFindsAnIdInEitherSet() {
        var router = Router()
        let dm = frameIdOf("dm")
        #expect(router.admitPulled(envelope: pulled(dm), now: 0) == .new)
        let reopened = router.reopen(dm, sender: Self.alice, now: 1)
        #expect(reopened && router.admit(radio(dm), now: 2) == .guarded, "the radios' door meets the guard a spool's id armed")
        #expect(router.counters.reopenGuardsArmed == 1)
    }

    /// An evicted guard leaves its id unmarked, so its next copy is admitted as new and can fail into a fresh reopen
    /// (`anEvictedGuardLeavesItsIdUnmarkedAndTheSecondPassStillGetsThrough`, `MeshRouterTest.kt`).
    @Test func anEvictedGuardLeavesItsIdUnmarked() {
        var router = Router(guards: ReopenGuards(capacity: 2))
        let ids = (1...3).map { frameIdOf("dm\($0)") }
        for id in ids {
            _ = router.admit(radio(id), now: 0)
            _ = router.reopen(id, sender: Self.alice, now: 0)
        }
        #expect(router.guardedSender(of: ids[1], now: 0) == nil, "the sender's newest guard made room")
        #expect(router.admit(radio(ids[1]), now: 1) == .new, "and its id is new, not seen")
        #expect(router.admit(radio(ids[0]), now: 1) == .guarded && router.admit(radio(ids[2]), now: 1) == .guarded)
    }
}
