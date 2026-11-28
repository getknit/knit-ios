import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// The held ✓✓'s flush at its edges: an id another receipt already answers in the era is settled with no frame (Kotlin's
/// `claimUnansweredDmAcks` filter, `MeshManager.kt:4426-4428` at knit-next `989abec66`), and a seal the facade cannot make
/// under a session the author holds sends the cleartext receipt, counted as Kotlin's `CANNOT_SEAL` counts it
/// (`onReceiptSealedFallback`). Each hold is seeded straight through ``RatchetPresentationState/heldTicks``: no exists-gate
/// path holds an id that is already answered, or one under a session it can seal toward.
extension MeshEngineReAckTests {
    @Test func aHeldIdAlreadyAnsweredInTheEraIsSettledWithNoFrame() throws {
        let (fixture, android) = try rig()
        let id = canonicalId(1)
        fixture.deliver(try dm("answered", android, fixture, id: id), from: android)
        #expect(fixture.engine.reAcks.entry(id, author: alice.nodeId.string) != nil, "its receipt filed under the root held")
        fixture.engine.presentation.heldTicks.hold([id], for: alice.nodeId)
        let (written, sealed) = (fixture.transport.written.count, fixture.engine.receipts.receiptsSealed)

        fixture.engine.flushHeldTicks(for: alice.nodeId)
        #expect(fixture.transport.written.count == written, "no frame, sealed or cleartext")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
        #expect(fixture.engine.receipts.receiptsSealed == sealed)
    }

    @Test func aChunkMixingAnAnsweredAndAnUnansweredIdTicksOnlyTheUnanswered() throws {
        let (fixture, android) = try rig()
        let (answered, open) = (canonicalId(1), canonicalId(2))
        fixture.deliver(try dm("answered", android, fixture, id: answered), from: android)
        fixture.deliver(try dm("receipt evicted", android, fixture, id: open, at: now + 1), from: android)
        fixture.stores.custody.remove(try #require(fixture.engine.reAcks.entry(open, author: alice.nodeId.string)?.receiptId))
        fixture.engine.presentation.heldTicks.hold([answered, open], for: alice.nodeId)

        fixture.engine.heal()
        let tick = try #require(fixture.sealedReceipts(to: android).last)
        #expect(android.receiptAcks(tick, from: me) == [open], "the tick acks the unanswered id alone")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
        #expect(fixture.transport.written(.receipt).isEmpty)
    }

    /// A session Alice holds, ours as responder, with no chain and no base recorded (a legacy row's shape), and her pinned
    /// prekey one X25519 refuses: the answer's seal needs a new epoch on that prekey, answers `refusedKey`, and the flush
    /// sends each held id the cleartext receipt, which purges each DM from our custody, counting one fallback per chunk.
    @Test func aSealTheFacadeCannotMakeSendsTheHeldIdsInTheClearCountedOncePerChunk() throws {
        let (fixture, android) = try rig()
        let ids = [canonicalId(1), canonicalId(2)]
        for (index, id) in ids.enumerated() {
            fixture.deliver(try dm("held \(index)", android, fixture, id: id, at: now + Int64(index)), from: android)
        }
        var legacy = try #require(fixture.stores.ratchet.session(alice.nodeId))
        #expect(legacy.confirmed && !legacy.weAreInitiator, "a session Alice holds")
        legacy.sendChainKey = nil
        legacy.peerBasePub = nil
        fixture.stores.ratchet.upsertSession(legacy)
        let lowOrder = [UInt8](repeating: 0, count: RatchetCrypto.keyByteCount)
        let signature = try alice.keys.signature(for: RatchetCrypto.spkSigningBytes(id: 2, pub: lowOrder))
        fixture.clock.advance(floor)
        let refused = PrekeyInfo(id: 2, pub: lowOrder, sig: signature)
        let profile = try alice.profile(
            publishedAt: fixture.clock.wallMilliseconds(), capabilities: AndroidPeer.capabilities, prekey: refused)
        fixture.deliver(profile, from: alice)
        fixture.engine.presentation.heldTicks.hold(ids, for: alice.nodeId)
        let fallbacks = fixture.engine.receipts.receiptsSealedFallback

        fixture.engine.flushHeldTicks(for: alice.nodeId)
        #expect(fixture.acknowledged == ids, "one cleartext receipt per held id")
        #expect(ids.allSatisfy { !fixture.stores.custody.contains($0) }, "each DM purged from our custody")
        #expect(fixture.engine.receipts.receiptsSealedFallback == fallbacks + 1, "one fallback for the chunk")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
    }
}
