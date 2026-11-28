import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// P8d: the early-receipt memo seeded at start from the cleartext receipts custody holds
/// (``CustodySync/seedEarlyReceipts(_:now:)``), under exactly the rule ``CustodySync/acknowledge(_:from:in:now:)`` applies.
@Suite struct CustodySyncSeedTests: CustodySyncCase {
    /// A cleartext receipt `id` from `acker` acknowledging `ackId`.
    private func receipt(_ id: String, acking ackId: String, from acker: NodeId) -> CarriedFrame {
        let envelope = RelayEnvelope(
            type: .receipt, id: id, senderId: acker.string, sentAt: now, payload: ReceiptContent(ackId: ackId).encoded)
        return CarriedFrame(envelope: envelope, sig: Self.signature(id), signed: envelope.encoded)
    }

    @Test func aSeededReceiptKeepsOutTheDMItsRecipientAcknowledged() {
        let store = MemoryCustodyStore()
        var sync = CustodySync()
        let seeded = sync.seedEarlyReceipts([receipt("r1", acking: "m1", from: bob)], now: now)
        #expect(seeded == 1)
        let relayed = sync.carry(frame("m1", to: bob), in: store, now: now) { true }
        let own = sync.carryOwn(frame("m1", to: bob), in: store, now: now)
        #expect(!relayed && !own && !store.contains("m1"), "refused, whoever serves it")
        #expect(sync.isTombstoned("m1", now: now), "and tombstoned, as the purge left it")
    }

    @Test func aSeededReceiptFromAnyoneButTheRecipientKeepsNothingOut() {
        // The memo is keyed on the acker, as `acknowledge`'s is: a receipt a carrier or a stranger signed for someone
        // else's DM vaccinates nothing.
        let store = MemoryCustodyStore()
        var sync = CustodySync()
        sync.seedEarlyReceipts([receipt("r1", acking: "m1", from: zed)], now: now)
        let carried = sync.carry(frame("m1", to: bob), in: store, now: now) { true }
        #expect(carried)
        #expect(!sync.isTombstoned("m1", now: now))
    }

    @Test func aSeededReceiptForAFrameCustodyHoldsChangesNothing() {
        let store = MemoryCustodyStore()
        var sync = CustodySync()
        let held = sync.carryOwn(frame("m1", to: bob), in: store, now: now)
        #expect(held)
        sync.seedEarlyReceipts([receipt("r1", acking: "m1", from: bob)], now: now)
        #expect(store.contains("m1"), "the seed purges nothing")
        #expect(!sync.isTombstoned("m1", now: now), "and tombstones nothing")
    }

    @Test func aSeedTakesReceiptsAloneAndEachOnce() {
        var sync = CustodySync()
        let garbled = RelayEnvelope(type: .receipt, id: "r2", senderId: bob.string, sentAt: now, payload: [0xFF])
        let undecodable = CarriedFrame(envelope: garbled, sig: Self.signature("r2"), signed: garbled.encoded)
        let seeded = sync.seedEarlyReceipts(
            [frame("m9", to: bob), undecodable, receipt("r1", acking: "m1", from: bob), receipt("r3", acking: "m1", from: bob)], now: now)
        #expect(seeded == 1 && sync.earlyReceiptCount == 1, "a chat and an undecodable receipt seed nothing; one per id and acker")
        #expect(sync.tombstoneCount == 0)
    }

    @Test func aSeededReceiptLapsesWithTheTombstoneWindow() {
        let store = MemoryCustodyStore()
        var sync = CustodySync()
        sync.seedEarlyReceipts([receipt("r1", acking: "m1", from: bob)], now: now)
        let lapsed = now + CustodySync.tombstoneMilliseconds
        let carried = sync.carry(frame("m1", to: bob, sentAt: lapsed), in: store, now: lapsed) { true }
        #expect(carried)
    }

    /// The engine's start reads custody in a unit of its own: the receipts it holds seed the memo, and a read that fails
    /// seeds nothing and logs the kind alone. The index read cannot fail a unit here, as SQL's answers nothing on an error,
    /// so the receipt's own frame read is the one that fails, in the seed alone.
    @Test func anEngineStartSeedsFromCustodyAndAFailedReadSeedsNothing() {
        for fails in [false, true] {
            let failable = FailableStores()
            var writer = CustodySync()
            let held = writer.carryOwn(receipt("r1", acking: "m1", from: bob), in: failable.custody.held, now: now)
            #expect(held)
            // A failing read from the first frame read on: the seed's alone, outside the rest of the start.
            let node = EngineFixture(SpoolEngineLabTests.alice, stores: failable.stores, wall: now, started: !fails)
            if fails {
                failable.custody.framesReadBeforeFailing = 0
                node.engine.seedEarlyReceipts()
            }
            #expect(node.engine.custody.earlyReceiptCount == (fails ? 0 : 1))
            let lines = node.log.all.filter { $0.contains("custody receipts unreadable at start") }
            #expect(lines.count == (fails ? 1 : 0))
            #expect(lines.allSatisfy { !$0.contains("m1") && !$0.contains(bob.string) }, "the kind alone")
        }
    }

    /// A receipt that expired while the node was down is gone before the seed reads: the start's sweep dropped it, and the
    /// seed comes after the sweep.
    @Test func aReceiptThatExpiredWhileDownSeedsNothing() {
        let stores = MeshStores.inMemory()
        var writer = CustodySync()
        let held = writer.carryOwn(receipt("r1", acking: "m1", from: bob), in: stores.custody, now: now)
        #expect(held)
        let wall = now + CustodyLimits().ttlMilliseconds + 1
        let node = EngineFixture(SpoolEngineLabTests.alice, stores: stores, wall: wall)
        #expect(!stores.custody.contains("r1"), "the start's sweep dropped it")
        #expect(node.engine.custody.earlyReceiptCount == 0, "and nothing was seeded from it")
    }

    /// Security's two-engine check: a fork signs a receipt for Bob's DM to Alice under its own id, and Carol carries it.
    /// After Carol restarts, the seeded receipt is a stranger's, so Bob's DM is still carried and not tombstoned.
    @Test func aForkedReceiptHeldAtStartKeepsNothingOut() throws {
        let lab = try SpoolEngineLabTests.greeted(withCarol: true)
        let id = try SpoolEngineLabTests.send(lab, 1, 0, "for alice, through carol")
        let fork = TestPeer(seed: 26)
        let wall = lab[2].clock.wallMilliseconds()
        let payload = ReceiptContent(ackId: id).encoded
        let forgedId = "Zm9ya2VkcmVjZWlwdDAwMQ"
        let envelope = RelayEnvelope(type: .receipt, id: forgedId, senderId: fork.nodeId.string, sentAt: wall, payload: payload)
        let forged = try fork.signed(envelope)
        var writer = CustodySync()
        let frame = CarriedFrame(envelope: forged.envelope, sig: forged.wire.sig, signed: forged.wire.signed)
        let carried = writer.carryOwn(frame, in: lab[2].stores.custody, now: wall)
        #expect(carried)
        lab.replace(2, with: try EngineFixture.ratcheting(SpoolEngineLabTests.carol, stores: lab[2].stores, wall: wall, seed: 19))
        #expect(lab[2].engine.custody.earlyReceiptCount == 1, "the fork's receipt was seeded")
        lab.radio.link(1, 2)
        let now = lab[2].clock.wallMilliseconds()
        #expect(lab[2].stores.custody.frame(id, now: now) != nil, "carol carries bob's DM")
        #expect(!lab[2].engine.custody.isTombstoned(id, now: now), "and the fork's receipt tombstoned nothing")
    }
}
