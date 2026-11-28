import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The proof's rule part by part, and the walks it opens with our own reset and with a reopen guard (ADR 2026-11.adrq,
/// P9b).
extension SpoolReSealReceiptTests {
    /// Every part of the re-seal rule is required (``MeshEngine/reSealProven(_:claimed:held:me:row:)``):
    /// each row below drops exactly one, and only the row that drops none is a proof.
    @Test func everyPartOfTheReSealRuleIsRequired() {
        let other = TestPeer(seed: 9).nodeId.string
        let claimed = alice.nodeId
        let served: [UInt8] = [1, 2, 3]
        func envelope(type: FrameType = .chat, sender: String? = nil, recipient: String? = nil) -> RelayEnvelope {
            RelayEnvelope(
                type: type,
                id: frameIdOf("x"),
                senderId: sender ?? claimed.string,
                sentAt: now,
                recipientId: recipient ?? me.nodeId.string,
                payload: []
            )
        }
        struct Row {
            let name: String
            var proven = false
            var bytes: [UInt8] = [1, 2, 3]
            var envelope: RelayEnvelope
            var held: MeshEngine.HeldCopy
            var row: MeshEngine.ReSealRow
        }
        let held = MeshEngine.HeldCopy.held(signed: [9], sender: claimed.string)
        let row = MeshEngine.ReSealRow.sender(claimed.string)
        let rows = [
            Row(name: "every part", proven: true, envelope: envelope(), held: held, row: row),
            Row(name: "equal bytes", bytes: [9], envelope: envelope(), held: held, row: row),
            Row(name: "not a chat", envelope: envelope(type: .profile), held: held, row: row),
            Row(name: "another recipient", envelope: envelope(recipient: other), held: held, row: row),
            Row(name: "an envelope sender unlike the claimed one", envelope: envelope(sender: other), held: held, row: row),
            Row(name: "custody's copy from another signer", envelope: envelope(), held: .held(signed: [9], sender: other), row: row),
            Row(name: "nothing held", envelope: envelope(), held: .absent, row: row),
            Row(name: "a row from another sender", envelope: envelope(), held: held, row: .sender(other)),
            Row(name: "no row", envelope: envelope(), held: held, row: .absent),
            Row(name: "a row unit that failed", envelope: envelope(), held: held, row: .failed),
        ]
        #expect(rows[0].bytes == served)
        for entry in rows {
            let frame = ScopeFrame(wire: WireEnvelope(sig: [1], signed: entry.bytes), envelope: entry.envelope, isLate: false)
            let answer = MeshEngine.reSealProven(frame, claimed: claimed, held: entry.held, me: me.nodeId) { entry.row }
            #expect(answer == entry.proven, "\(entry.name)")
        }
    }

    /// A re-seal proof the stored row does not back earns no receipt, sealed or clear.
    @Test func aProofTheStoredRowDoesNotBackEarnsNothing() throws {
        let pair = try pair(heard: false)
        let bob = try AndroidPeer(TestPeer(seed: 9))
        try pair.iphone.pin(bob)
        let id = frameIdOf("held-by-the-row")
        pair.iphone.deliver(try bob.dm("from bob", to: me, prekey: pair.prekey, id: id, sentAt: now), from: bob)
        #expect(pair.iphone.stores.messages.message(id)?.body == "from bob")
        pair.iphone.stores.custody.remove(id)
        let sealed = pair.iphone.engine.receipts.receiptsSealed
        let clear = cleartextReceipts(pair.iphone)

        let first = try pair.android.dm(MessageContent(body: "one"), to: me, prekey: pair.prekey, id: id, sentAt: now, now: now + 2)
        let second = try pair.android.dm(MessageContent(body: "two"), to: me, prekey: pair.prekey, id: id, sentAt: now, now: now + 3)
        #expect(first.wire.signed != second.wire.signed)
        _ = try pulled(first, into: pair.iphone)
        #expect(pair.iphone.stores.custody.frame(id, now: pair.iphone.clock.wallMilliseconds())?.signed == first.wire.signed, "carried")
        _ = try pulled(second, into: pair.iphone)
        #expect(pair.iphone.engine.receipts.receiptsSealed == sealed)
        #expect(cleartextReceipts(pair.iphone) == clear)
        #expect(pair.iphone.stores.messages.message(id)?.body == "from bob")
    }

    /// Our own reset waits for its answer while Alice's proven re-seal of X reaches us by the spool first: its ✓✓ is held,
    /// nothing goes in the clear and nothing is sealed on our unanswered init. Her answer, pulled next, flushes it: one
    /// tick acks X under the new root, and a further spool copy earns none.
    @Test func aReSealPulledBeforeTheAnswerToOurResetIsHeldUntilTheAnswer() throws {
        let pair = try pair()
        pair.iphone.clock.advance(SeenSetWindow.milliseconds)
        guard case .sent = pair.iphone.engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("our reset went out")
            return
        }
        let ours = try #require(pair.iphone.transport.written(.chat).last)
        let chats = pair.iphone.transport.written(.chat).count
        #expect(plaintext(try pair.android.open(ours, from: me, now: pair.iphone.clock.wallMilliseconds())) != nil, "she adopts")

        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        _ = try pulled(copy, into: pair.iphone)
        #expect(pair.iphone.engine.receipts.receiptsHeld == 1 && pair.iphone.engine.receipts.receiptsHeldNow == 1, "held")
        #expect(cleartextReceipts(pair.iphone) == 0)
        #expect(pair.iphone.transport.written(.chat).count == chats, "nothing sealed on our unanswered init")
        let sealed = pair.iphone.engine.receipts.receiptsSealed

        let answer = try pair.android.dm(
            MessageContent(body: "answer"),
            to: me,
            prekey: pair.prekey,
            id: frameIdOf("answer"),
            sentAt: now + 5,
            now: pair.iphone.clock.wallMilliseconds() + 2
        )
        _ = try pulled(answer, into: pair.iphone)
        let newTag = try #require(pair.iphone.engine.ratchet.rootTag(of: alice.nodeId))
        #expect(pair.iphone.engine.receipts.receiptsHeldNow == 0, "the hold flushed")
        let tick = try #require(pair.iphone.engine.reAcks.entry(pair.id, author: alice.nodeId.string))
        #expect(tick.rootTag == newTag, "one tick acks X under the new root")
        #expect(pair.iphone.engine.reAcks.entry(frameIdOf("answer"), author: alice.nodeId.string)?.receiptId != tick.receiptId)
        #expect(pair.iphone.engine.receipts.receiptsSealed == sealed + 2, "the tick, and the answer's own receipt")
        #expect(cleartextReceipts(pair.iphone) == 0)

        pair.iphone.clock.advance(SeenSetWindow.milliseconds + Self.minute)
        _ = try pulled(copy, into: pair.iphone, from: secondRelay)
        #expect(pair.iphone.engine.receipts.receiptsSealed == sealed + 2, "a further copy earns none")
    }

    /// A reopen guard on X, its row held, meets Alice's proven re-seal by the spool: one receipt, and the guard settled.
    @Test func aGuardedIdWithAHeldRowMeetsAProvenReSealWithOneReceipt() throws {
        let pair = try pair()
        pair.iphone.clock.advance(2 * Self.minute)
        let newTag = try reset(pair)
        let monotonic = pair.iphone.clock.monotonicMilliseconds()
        let armed = pair.iphone.engine.router.reopen(pair.id, sender: alice.nodeId.string, now: monotonic)
        #expect(armed, "a guard on X")
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        #expect(try pulled(copy, into: pair.iphone) == .delivered(keptLive: true))
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "one receipt for the new era")
        #expect(pair.iphone.engine.reAcks.entry(pair.id, author: alice.nodeId.string)?.rootTag == newTag)
        #expect(pair.iphone.engine.router.guardedSender(of: pair.id, now: pair.iphone.clock.monotonicMilliseconds()) == nil, "settled")
        #expect(cleartextReceipts(pair.iphone) == 0)
    }

    /// A proven re-seal delivered to the exists-gate, then custody's read after the delivery fails: the door answers
    /// `.notTaken`, as anywhere at the door, and the receipt the delivery earned stands, sealed and never in the clear.
    @Test func aCustodyReadThatFailsAfterAReSealsDeliveryIsNotTaken() throws {
        let failable = FailableStores()
        let pair = try pair(stores: failable.stores)
        pair.iphone.clock.advance(2 * Self.minute)
        _ = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        let candidate = try SpoolCandidates.candidate(copy, for: me, with: alice, now: pair.iphone.clock.wallMilliseconds())
        // The read before the admission answers; the one after the delivery fails.
        failable.custody.framesReadBeforeFailing = 1
        #expect(pair.iphone.engine.receiveFromSpool(candidate, relay: relay) == .notTaken)
        failable.custody.framesReadBeforeFailing = nil
        failable.custody.failsReads = false
        #expect(pair.iphone.engine.spoolInbound.counts.duplicates == 1, "a copy the router had seen, proven")
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "the delivery earned its era's receipt")
        #expect(cleartextReceipts(pair.iphone) == 0)
    }

    /// The proof's row read fails inside its unit: no proof, so the copy earns no receipt, sealed or clear. Once the read
    /// answers again, a later copy is proven and earns the era's one.
    @Test func aRowReadThatFailsInsideItsUnitProvesNothing() throws {
        let directory = scratchDirectory("re-seal-row-read")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, messages) = try StoreKind.memory.storesRefusingRows(blobs: directory, failures: ReportedFailures().record)
        let pair = try pair(stores: stores)
        pair.iphone.clock.advance(SeenSetWindow.milliseconds)
        _ = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        messages.failsMessageReads = true
        #expect(try pulled(copy, into: pair.iphone) == .delivered(keptLive: true))
        messages.failsMessageReads = false
        #expect(pair.iphone.engine.receipts.receiptsSealed == 1, "no receipt from an unread row")
        #expect(cleartextReceipts(pair.iphone) == 0)
        pair.iphone.clock.advance(SeenSetWindow.milliseconds + Self.minute)
        _ = try pulled(copy, into: pair.iphone, from: secondRelay)
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "the read answers again: the era's receipt")
    }
}
