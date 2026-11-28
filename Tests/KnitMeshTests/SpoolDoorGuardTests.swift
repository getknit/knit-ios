import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The spool's door meeting a reopen guard (knit-next `bfdbad276`; ``MeshEngine/receiveFromSpool(_:relay:)``), each
/// guarded outcome at the door: Bob holds a guard on X naming Alice, armed by her original X0 failing by radio, and the
/// spool then serves copies under X. A seal of X carrying Alice's init opens, as her re-seal after Bob's reset would.
@Suite struct SpoolDoorGuardTests {
    private let bob = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let relay = SpoolRelayHandle(number: 1)
    private let id = frameIdOf("x")

    /// Bob's engine over failable stores, Alice (an Android session layer) and Carol pinned, and X guarded: Alice's
    /// original X0, sealed under a session Bob does not hold, failed by radio. Answers X0 and a seal of X that opens.
    private struct Guarded {
        let node: EngineFixture
        let failable: FailableStores
        let android: AndroidPeer
        let original: TestFrame
        let reseal: TestFrame
    }

    private func guarded() throws -> Guarded {
        let failable = FailableStores()
        let node = try EngineFixture.ratcheting(bob, stores: failable.stores)
        let android = try AndroidPeer(alice)
        try node.pin(android)
        try node.pin(carol)
        let prekey = try node.ourPrekey()
        let now = node.clock.wallMilliseconds()
        let original = try android.dm(MessageContent(body: "x"), to: bob, prekey: prekey, id: id, sentAt: now) { envelope in
            envelope.ratchet = envelope.ratchet?.steady
        }
        let reseal = try android.dm("x", to: bob, prekey: prekey, id: id, sentAt: now)
        node.deliver(original, from: android)
        #expect(node.engine.router.guardedSender(of: id, now: node.clock.monotonicMilliseconds()) == ExactKey(alice.nodeId.string))
        #expect(node.stores.custody.frame(id, now: now)?.signed == original.wire.signed, "custody holds X0's bytes")
        return Guarded(node: node, failable: failable, android: android, original: original, reseal: reseal)
    }

    private func candidate(_ frame: TestFrame, _ node: EngineFixture, with peer: TestPeer? = nil) throws -> ScopeCandidate {
        try SpoolCandidates.candidate(frame, for: bob, with: peer ?? alice, now: node.clock.wallMilliseconds())
    }

    private func guards(_ node: EngineFixture) -> Bool {
        node.engine.router.guardedSender(of: id, now: node.clock.monotonicMilliseconds()) != nil
    }

    /// A copy under X signed by another pinned identity, with custody no longer holding X: not the guarded sender's, so
    /// it is not carried, spends no try, and settles `.delivered(keptLive: false)`, an answer the heal accounts and never
    /// pulls again. The guard stands.
    @Test func anotherIdentitysCopyIsNotCarriedAndSpendsNoTry() throws {
        let shape = try guarded()
        let node = shape.node
        node.stores.custody.remove(id)
        let envelope = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: carol.nodeId.string,
            sentAt: node.clock.wallMilliseconds(),
            recipientId: bob.nodeId.string,
            payload: shape.original.envelope.payload
        )
        let impostor = try carol.signed(envelope)
        let before = node.engine.routerCounters
        #expect(node.engine.receiveFromSpool(try candidate(impostor, node, with: carol), relay: relay) == .delivered(keptLive: false))
        let after = node.engine.routerCounters
        #expect(after.reopenedUnverified == before.reopenedUnverified + 1 && after.spoolReopened == before.spoolReopened + 1)
        #expect(after.guardedDelivered == before.guardedDelivered && after.reopenedSpent == before.reopenedSpent, "no try")
        #expect(node.stores.custody.frame(id, now: node.clock.wallMilliseconds()) == nil, "not carried")
        #expect(guards(node) && node.engine.spoolInbound.counts.notTaken == 0)
    }

    /// Three radio copies spend X0's tries. A spool copy of X0 with custody no longer holding it is carried, not opened, and
    /// settles kept; then the spool serves Alice's seal that opens, under a fresh signature: it delivers, settles the guard
    /// and marks the spool's set.
    @Test func aSpentSignatureIsCarriedUnopenedAndTheReSealDeliversAndSettles() throws {
        let shape = try guarded()
        let (node, android, original, reseal) = (shape.node, shape.android, shape.original, shape.reseal)
        for _ in 0..<ReopenGuards.triesPerWindow {
            node.deliver(original, from: android)
        }
        #expect(node.engine.routerCounters.guardedDelivered == ReopenGuards.triesPerWindow)
        let failures = node.engine.dropped[.ratchetNoSession]
        node.stores.custody.remove(id)
        #expect(node.engine.receiveFromSpool(try candidate(original, node), relay: relay) == .delivered(keptLive: true))
        #expect(node.engine.routerCounters.reopenedSpent == 1 && node.engine.dropped[.ratchetNoSession] == failures, "not opened")
        #expect(node.stores.custody.frame(id, now: node.clock.wallMilliseconds())?.signed == original.wire.signed, "carried")

        #expect(node.engine.receiveFromSpool(try candidate(reseal, node), relay: relay) == .delivered(keptLive: true))
        #expect(node.stores.messages.message(id)?.body == "x", "the re-seal delivered")
        #expect(!guards(node), "and its open settled the guard")
        #expect(SpoolSeenSetsTests.spoolMarks(node, reseal), "marking the spool's set")
        #expect(node.engine.routerCounters.spoolBridged == 0, "never bridged")
    }

    /// With custody writes refused, the guarded sender's copy is `.notTaken` three times and spends no try; once writes
    /// succeed the next round's copy delivers and opens.
    @Test func aReSealWhoseCustodyWriteFailsSpendsNoTryAndLandsOnceItIsWritten() throws {
        let shape = try guarded()
        let (node, failable, reseal) = (shape.node, shape.failable, shape.reseal)
        let pulled = try candidate(reseal, node)
        // Custody keeps the first bytes under an id, so only an id it no longer holds is written again.
        node.stores.custody.remove(id)
        let before = node.engine.routerCounters
        failable.custody.failsWrites = true
        for _ in 0..<3 {
            #expect(node.engine.receiveFromSpool(pulled, relay: relay) == .notTaken)
        }
        failable.custody.failsWrites = false
        let after = node.engine.routerCounters
        #expect(after.guardedDelivered == before.guardedDelivered && after.reopenedSpent == before.reopenedSpent, "no try spent")
        #expect(node.stores.messages.message(id) == nil && guards(node))

        #expect(node.engine.receiveFromSpool(pulled, relay: relay) == .delivered(keptLive: true))
        #expect(node.engine.routerCounters.guardedDelivered == before.guardedDelivered + 1, "its first try")
        #expect(node.stores.messages.message(id)?.body == "x" && !guards(node), "and it opened")
    }

    /// The custody read after a guarded delivery fails: the door answers `.notTaken`, as anywhere at the door. The try was
    /// spent and the copy delivered before that read, so it opened and settled the guard; the next round's copy is a
    /// duplicate of the settled id.
    @Test func aCustodyReadThatFailsAfterAGuardedDeliveryIsNotTaken() throws {
        let shape = try guarded()
        let (node, failable) = (shape.node, shape.failable)
        node.stores.custody.remove(id)
        let pulled = try candidate(shape.reseal, node)
        let before = node.engine.routerCounters
        // The read before the admission answers; the one after the delivery fails.
        failable.custody.framesReadBeforeFailing = 1
        #expect(node.engine.receiveFromSpool(pulled, relay: relay) == .notTaken)
        failable.custody.framesReadBeforeFailing = nil
        failable.custody.failsReads = false
        #expect(node.engine.routerCounters.guardedDelivered == before.guardedDelivered + 1, "the try was spent")
        #expect(node.stores.messages.message(id)?.body == "x" && !guards(node), "and the copy opened")
        #expect(node.engine.receiveFromSpool(pulled, relay: relay) == .delivered(keptLive: true), "a duplicate now")
    }
}
