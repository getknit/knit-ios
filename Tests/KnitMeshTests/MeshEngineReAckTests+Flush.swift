import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The held ✓✓'s flush (`flushHeldTicks` and `flushHeldChunk`, `MeshManager.kt:4414-4467` at knit-next `989abec66`): cut
/// into ticks of 12 ids, sent in the clear to an author who can no longer read a sealed one, kept whole when a store fails
/// it, retried by the heal, and never an init with no session.
extension MeshEngineReAckTests {
    /// `count` of Alice's DMs delivered, our reset sealed, then a copy of each past the router's window: every re-ack held.
    private func heldUnderOurReset(
        _ count: Int, _ fixture: EngineFixture, _ android: AndroidPeer
    ) throws -> (ids: [String], reset: (envelope: EncEnvelope, aad: [UInt8])) {
        let frames = try (0..<count).map { index in
            try dm("held \(index)", android, fixture, id: canonicalId(10 + UInt64(index)), at: now + Int64(index))
        }
        for frame in frames {
            fixture.deliver(frame, from: android)
        }
        let reset = try ourReset(fixture, android)
        fixture.clock.advance(SeenSetWindow.milliseconds)
        for frame in frames {
            fixture.deliverPastRouter(frame, from: carol)
        }
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == count, "every re-ack held")
        #expect(fixture.engine.receipts.receiptsHeldNow == count, "the gauge reads the hold")
        return (frames.map(\.envelope.id), reset)
    }

    /// Alice adopting `reset` and answering it with a DM of hers, delivered.
    private func answer(_ reset: (envelope: EncEnvelope, aad: [UInt8]), _ fixture: EngineFixture, _ android: AndroidPeer) throws {
        try adopt(reset, android, now: fixture.clock.wallMilliseconds())
        let reply = try android.dm(
            "answer", to: me, prekey: try fixture.ourPrekey(), id: canonicalId(1), sentAt: fixture.clock.wallMilliseconds())
        fixture.deliver(reply, from: android)
    }

    /// The sealed ticks to Alice acknowledging any of `ids`, as she reads them.
    private func ticks(acking ids: [String], _ fixture: EngineFixture, _ android: AndroidPeer) -> [(written: Written, acks: [String])] {
        let wanted = Set(ids.map(ExactKey.init))
        return fixture.sealedReceipts(to: android).compactMap { written in
            guard let acks = android.receiptAcks(written, from: me), acks.contains(where: { wanted.contains(ExactKey($0)) }) else {
                return nil
            }
            return (written, acks)
        }
    }

    @Test func thirteenHeldIdsFlushAsTwoTicksOnceTheAnswerLands() throws {
        let (fixture, android) = try rig()
        let (ids, reset) = try heldUnderOurReset(13, fixture, android)
        let before = fixture.sealedReceipts(to: android).count
        try answer(reset, fixture, android)
        let flushed = Array(fixture.sealedReceipts(to: android).dropFirst(before + 1))
        let acks = flushed.compactMap { android.receiptAcks($0, from: me) }
        #expect(acks.map(\.count) == [12, 1], "one tick per twelve ids")
        #expect(acks.flatMap(\.self) == ids)
        #expect(flushed.allSatisfy { fixture.stores.custody.contains($0.envelope.id) }, "both originated, carried in our custody")
        #expect(fixture.transport.written(.receipt).isEmpty, "nothing in the clear")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
    }

    /// `flushHeldChunk`'s `CANNOT_SEAL`: an author whose pinned profile dropped `CAP_RATCHET` gets the cleartext receipt per
    /// held id, which purges each DM from our custody, as every cleartext receipt does.
    @Test func anAuthorWhoDroppedTheRatchetBitGetsTheHeldIdsInTheClear() throws {
        let (fixture, android) = try rig()
        let (ids, _) = try heldUnderOurReset(2, fixture, android)
        #expect(ids.allSatisfy { fixture.stores.custody.contains($0) })
        fixture.clock.advance(1000)
        fixture.deliver(try alice.profile(publishedAt: fixture.clock.wallMilliseconds(), capabilities: 0xF), from: alice)

        fixture.engine.heal()
        #expect(fixture.acknowledged == ids, "one cleartext receipt per held id")
        #expect(ids.allSatisfy { !fixture.stores.custody.contains($0) }, "each DM purged from our custody")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
    }

    /// A store that refuses the flush's seal at the answer's commit leaves the hold whole and nothing in the clear; the next
    /// heal seals it, exactly one tick under the new root (the heal's ``MeshEngine/flushAllHeldTicks()``).
    @Test(arguments: StoreKind.allCases)
    func aFlushAStoreRefusedIsKeptWholeAndTheHealSealsIt(kind: StoreKind) throws {
        let directory = scratchDirectory("held-flush")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try kind.storesRefusingOpens(blobs: directory, failures: ReportedFailures().record)
        let (fixture, android) = try rig(stores: stores)
        let (ids, reset) = try heldUnderOurReset(1, fixture, android)
        let id = try #require(ids.first)

        refusing.refusesSends = true
        try answer(reset, fixture, android)
        refusing.refusesSends = false
        #expect(fixture.engine.ratchet.session(of: alice.nodeId)?.confirmed == true, "the answer's open landed")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 1, "the hold whole")
        #expect(ticks(acking: ids, fixture, android).count == 1, "only the first delivery's receipt")
        #expect(fixture.transport.written(.receipt).isEmpty)

        fixture.engine.heal()
        let sealed = ticks(acking: ids, fixture, android)
        #expect(sealed.count == 2 && sealed.last?.acks == [id], "exactly one more, acking the held id")
        #expect(
            fixture.engine.reAcks.entry(id, author: alice.nodeId.string)?.rootTag == fixture.engine.ratchet.rootTag(of: alice.nodeId),
            "under the new root")
        #expect(fixture.engine.reAcks.entry(id, author: alice.nodeId.string)?.receiptId == sealed.last?.written.envelope.id)
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
        #expect(fixture.transport.written(.receipt).isEmpty)
    }

    /// With no session, neither a heal nor a fresh profile carrying the author's prekey makes the flush start one: the id
    /// stays held and nothing goes in the clear.
    @Test func aHoldWithNoSessionOutlastsAHealAndAFreshPrekey() throws {
        let (fixture, android) = try rig()
        let id = canonicalId(1)
        let frame = try dm("then forgotten", android, fixture, id: id)
        fixture.deliver(frame, from: android)
        _ = fixture.engine.ratchet.forget(alice.nodeId)
        copy(frame, into: fixture, after: floor)

        fixture.engine.heal()
        fixture.clock.advance(1000)
        try fixture.pin(android)
        fixture.engine.heal()
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 1, "still held")
        #expect(fixture.engine.ratchet.session(of: alice.nodeId) == nil, "no init minted")
        #expect(fixture.transport.written(.receipt).isEmpty)
    }

    /// The skip lifts once a session arrives: Alice, wiped, starts a fresh session with her next DM, whose open commits and
    /// moves the generation, and the held id goes out as exactly one tick under it.
    @Test func aSessionArrivingLaterLiftsTheSkipAndSealsTheHoldOnce() throws {
        let (fixture, android) = try rig()
        let id = canonicalId(1)
        let frame = try dm("then forgotten", android, fixture, id: id)
        fixture.deliver(frame, from: android)
        _ = fixture.engine.ratchet.forget(alice.nodeId)
        copy(frame, into: fixture, after: floor)
        fixture.engine.heal()
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 1, "skipped with no session row")
        let before = ticks(acking: [id], fixture, android).count

        let wiped = try AndroidPeer(alice)
        let opener = try wiped.dm(
            "hello again", to: me, prekey: try fixture.ourPrekey(), id: canonicalId(2), sentAt: fixture.clock.wallMilliseconds())
        fixture.deliver(opener, from: wiped)
        #expect(fixture.engine.ratchet.session(of: alice.nodeId) != nil, "her init committed")
        let sealed = ticks(acking: [id], fixture, wiped)
        #expect(sealed.count == 1 && sealed.first?.acks == [id], "exactly one tick for the held id, readable under her new session")
        #expect(before == 1, "the first delivery's receipt, under the session forgotten")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
        #expect(fixture.transport.written(.receipt).isEmpty)
    }
}
