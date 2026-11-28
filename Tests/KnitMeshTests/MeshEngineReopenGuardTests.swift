import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The reopen guard at one engine, against Android's own session layer (``AndroidPeer``): who may arm a guard, what a copy
/// under one must be, and what ends it (knit-next `bfdbad276`; the design pass's owed cases). A DM sealed under a
/// session we do not hold (``RatchetHeader/steady``) fails `NO_SESSION` and arms a guard; a seal of the same id carrying
/// Android's init opens, as a re-seal after our reset would.
@Suite struct MeshEngineReopenGuardTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let dave = TestPeer(seed: 4)
    private var now: Int64 { EngineFixture.start }
    private static let minute: Int64 = 60_000

    private func rig(stores: MeshStores = .inMemory()) throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me, stores: stores)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        try fixture.pin(carol)
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        return (fixture, android)
    }

    /// A seal of `id` under a session we do not hold: it fails `NO_SESSION`, a reset-triggering failure.
    private func stale(_ android: AndroidPeer, _ fixture: EngineFixture, id: String, body: String) throws -> TestFrame {
        try android.dm(MessageContent(body: body), to: me, prekey: try fixture.ourPrekey(), id: id, sentAt: now) { envelope in
            envelope.ratchet = envelope.ratchet?.steady
        }
    }

    /// A seal of `id` that opens: Android's init still rides it.
    private func opener(_ android: AndroidPeer, _ fixture: EngineFixture, id: String, body: String) throws -> TestFrame {
        try android.dm(body, to: me, prekey: try fixture.ourPrekey(), id: id, sentAt: now)
    }

    private func marks(_ fixture: EngineFixture, _ id: String) -> Bool {
        fixture.engine.router.marks(id, now: fixture.clock.monotonicMilliseconds())
    }

    private func guardedSender(_ fixture: EngineFixture, _ id: String) -> ExactKey? {
        fixture.engine.router.guardedSender(of: id, now: fixture.clock.monotonicMilliseconds())
    }

    /// `twoStaleSealsOfOneDmFromTwoCustodiansBeforeTheFirstPassStillLetTheSecondPassOpen` and
    /// `aStaleResealFromASecondCustodianAfterTheFirstPassStillLetsTheSecondPassOpen` (`RestoreLabTest.kt:330`, `:338`):
    /// carol serves Alice's original X0 and dave a stale re-seal X1 of the same DM, before or three minutes after the
    /// moment the re-seal would pass a carrier. Both are Alice's genuine signatures that do not open: X0 arms the guard, X1
    /// is delivered on a try and fails without marking the id, and the seal that opens still lands.
    @Test(arguments: [false, true])
    func twoStaleSealsOfOneDmStillLetTheReSealOpen(staleResealLater: Bool) throws {
        let (fixture, android) = try rig()
        try fixture.pin(dave)
        let id = frameIdOf("sealed twice")
        let original = try stale(android, fixture, id: id, body: "sealed twice")
        let earlierReseal = try stale(android, fixture, id: id, body: "sealed twice")
        #expect(original.wire.sig != earlierReseal.wire.sig, "two seals")
        fixture.deliver(original, from: carol)
        #expect(fixture.engine.routerCounters.reopenGuardsArmed == 1 && guardedSender(fixture, id) == ExactKey(alice.nodeId.string))
        if staleResealLater {
            fixture.advance(3 * Self.minute)
        }
        fixture.deliver(earlierReseal, from: dave)
        #expect(fixture.engine.routerCounters.guardedDelivered == 1, "X1 met the guard")
        #expect(fixture.engine.dropped[.ratchetNoSession] == 2 && !marks(fixture, id), "failed, and marked nothing")
        #expect(fixture.engine.ratchet.floors(for: alice.nodeId).undecryptableIds == 1, "a guarded copy counts nothing")

        fixture.deliver(try opener(android, fixture, id: id, body: "sealed twice"), from: carol)
        #expect(fixture.stores.messages.message(id)?.body == "sealed twice", "the seal that opens lands")
        #expect(guardedSender(fixture, id) == nil && marks(fixture, id), "its open settled the guard and marked the id")

        // `aCopyOfTheOriginalAfterTheSecondPassChangesNothing`: a copy of X0 after the open is a duplicate.
        let before = fixture.engine.routerCounters
        fixture.deliver(original, from: dave)
        let after = fixture.engine.routerCounters
        #expect(after.deduplicated == before.deduplicated + 1 && after.guardedDelivered == before.guardedDelivered)
        #expect(fixture.engine.dropped[.ratchetNoSession] == 2)
    }

    /// The design pass's crypto finding: the unsigned v3 tick is admitted from any pinned sender's id by its shape alone, so
    /// it must never arm a guard. A flood of forged ticks under fresh ids naming Alice fails its tag every time and arms
    /// nothing, and Alice's genuine guard on X stands; a tick under X's own id is refused at the guard, unsigned.
    @Test func aFloodOfUnsignedTicksArmsNoGuardAndLeavesAGenuineOneStanding() throws {
        let (fixture, android) = try rig()
        let id = frameIdOf("x")
        fixture.deliver(try stale(android, fixture, id: id, body: "x"), from: android)
        let hello = frameIdOf("hello")
        fixture.deliver(try opener(android, fixture, id: hello, body: "hello"), from: android)
        #expect(fixture.stores.messages.message(hello) != nil, "a session to forge ticks under")
        let prekey = try fixture.ourPrekey()
        let forged = { (envelope: inout EncEnvelope) in
            envelope.ct = (0..<envelope.ct.count).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
        }
        let tick = MessageContent(body: "", ctl: MessageContent.Control.receipt, ack: hello)
        let armed = fixture.engine.routerCounters.reopenGuardsArmed
        let flood = 20
        for index in 0..<flood {
            let frame = try android.dm(
                tick,
                to: me,
                prekey: prekey,
                id: frameIdOf("tick-\(index)"),
                sentAt: now,
                v3: true,
                signed: false,
                relay: false,
                edit: forged
            )
            fixture.deliver(frame, from: android)
        }
        #expect(fixture.engine.dropped[.ratchetAeadFail] == flood, "each failed its tag")
        #expect(fixture.engine.routerCounters.reopenGuardsArmed == armed, "and none armed a guard")
        #expect(guardedSender(fixture, id) == ExactKey(alice.nodeId.string), "Alice's guard on X stands")

        let underX = try android.dm(tick, to: me, prekey: prekey, id: id, sentAt: now, v3: true, signed: false, relay: false)
        let unverified = fixture.engine.routerCounters.reopenedUnverified
        fixture.deliver(underX, from: android)
        #expect(fixture.engine.routerCounters.reopenedUnverified == unverified + 1, "an unsigned copy under X meets the guard")
        #expect(guardedSender(fixture, id) != nil && !marks(fixture, id))
    }

    /// A unit that fails leaves its frame for the replay and reopens a signed first verdict's id (``RatchetReplay``), and
    /// never an unsigned tick's. The replay's commit settles the signed one's guard.
    @Test func aFailedUnitReopensASignedFirstVerdictAndNeverAnUnsignedTick() throws {
        let directory = scratchDirectory("guard-failed-unit")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try StoreKind.memory.storesRefusingOpens(blobs: directory, failures: ReportedFailures().record)
        let (fixture, android) = try rig(stores: stores)
        let hello = frameIdOf("hello")
        fixture.deliver(try opener(android, fixture, id: hello, body: "hello"), from: android)
        #expect(fixture.stores.messages.message(hello) != nil)
        let prekey = try fixture.ourPrekey()

        refusing.refusesWrites = true
        let tick = MessageContent(body: "", ctl: MessageContent.Control.receipt, ack: hello)
        let unsigned = try android.dm(
            tick, to: me, prekey: prekey, id: frameIdOf("tick"), sentAt: now, v3: true, signed: false, relay: false)
        fixture.deliver(unsigned, from: android)
        #expect(fixture.engine.dropped[.storeRefused] == 1, "left for the replay")
        #expect(fixture.engine.routerCounters.reopenGuardsArmed == 0, "an unsigned tick arms no guard")

        let signed = frameIdOf("signed")
        fixture.deliver(try android.dm("signed", to: me, prekey: prekey, id: signed, sentAt: now), from: android)
        #expect(fixture.engine.dropped[.storeRefused] == 2)
        #expect(fixture.engine.routerCounters.reopenGuardsArmed == 1 && guardedSender(fixture, signed) == ExactKey(alice.nodeId.string))
        refusing.refusesWrites = false
        fixture.advance(MeshConfiguration().sweepMilliseconds)
        #expect(fixture.stores.messages.message(signed)?.body == "signed", "the replay opened it")
        #expect(guardedSender(fixture, signed) == nil && marks(fixture, signed), "and its commit settled the guard")
    }

    /// Fail closed: a copy under a guard whose key read fails is dropped as unread, unmarked, with no try spent, no key asked
    /// for and nothing held for later; the next copy that can be read is judged afresh.
    @Test func aGuardedCopyWhoseKeyReadFailsIsDroppedAndAsksForNothing() throws {
        let directory = scratchDirectory("guard-unread")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try StoreKind.memory.storesRefusingPeerReads(blobs: directory, failures: ReportedFailures().record)
        let (fixture, android) = try rig(stores: stores)
        let id = frameIdOf("x")
        fixture.deliver(try stale(android, fixture, id: id, body: "x"), from: android)
        let reseal = try opener(android, fixture, id: id, body: "x")
        fixture.transport.clear()
        let parked = fixture.engine.pendingInbound.count

        refusing.failsReads = true
        fixture.deliver(reseal, from: android)
        refusing.failsReads = false
        let counts = fixture.engine.routerCounters
        #expect(counts.reopenedUnread == 1 && counts.guardedDelivered == 0 && counts.reopenedSpent == 0)
        #expect(fixture.transport.written(.keyRequest).isEmpty && fixture.engine.pendingInbound.count == parked, "nothing asked or held")
        #expect(!marks(fixture, id) && fixture.stores.messages.message(id) == nil)
        #expect(fixture.log.all.contains { $0.contains("mesh guarded drop \(id.prefix(CustodySync.idCharacters)): a store failed") })
        #expect(!fixture.log.all.contains { $0.contains("guarded drop") && $0.contains(alice.nodeId.string) }, "no sender beside the id")

        fixture.deliver(reseal, from: android)
        #expect(fixture.stores.messages.message(id)?.body == "x", "the same copy, read, opens on its first try")
    }
}
