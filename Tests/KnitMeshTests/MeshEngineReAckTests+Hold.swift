import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// The exists-gate's re-ack sealed as an answer only (knit-next `927eeba98`, its `sealAnswer` and `declinesOwnInit`,
/// `RatchetSessions.kt:413-451` at `989abec66`), and the hold a declined one waits in (`heldTicks`, `MeshManager.kt:4374-4467`):
/// never a session our seal would start, never our own unanswered reset, never the cleartext receipt in its place, and our
/// first-contact init ridden (ADR 2026-10.8hn6's rule 5).
/// ``MeshEngineReAckTests/aReServedDmAfterAResetDrawsExactlyOneReceiptInTheNewEra()`` walks the hold through the answer that
/// flushes it.
extension MeshEngineReAckTests {
    /// Our own reset toward Alice, sealed through our facade at our clock's now and re-rooting the pair, with the AAD it was
    /// sealed under: the envelope Alice adopts when it reaches her.
    func ourReset(_ fixture: EngineFixture, _ android: AndroidPeer) throws -> (envelope: EncEnvelope, aad: [UInt8]) {
        let prekey = try #require(PeerPrekey(verifying: android.prekey.info, signedBy: alice.keys.bundle))
        let aad = Array("aad".utf8)
        let reset = fixture.engine.ratchet.sealResetDm(
            to: alice.keys.bundle,
            prekey: prekey,
            plaintext: RatchetSessions.resetPlaintext,
            aad: aad,
            now: fixture.clock.wallMilliseconds()
        )
        guard case .settled(.sealed(let envelope, let plan)) = reset, plan.action == .reRoot else {
            Issue.record("expected a re-root: \(reset)")
            throw AndroidPeer.Refused()
        }
        return (envelope, aad)
    }

    /// Alice adopting our reset `reset`, as her pipeline opens it.
    func adopt(_ reset: (envelope: EncEnvelope, aad: [UInt8]), _ android: AndroidPeer, now: Int64) throws {
        let frame = try #require(RatchetSessions.Frame(envelope: reset.envelope, aad: reset.aad))
        let held = android.prekey
        let opened = android.sessions.open(
            frame, from: me.keys.bundle, now: now, sentAt: nil, prekeys: { $0 == held.id ? held : nil }, alongside: { _ in () })
        guard case .settled(.opened) = opened else {
            Issue.record("Alice adopts our reset: \(opened)")
            throw AndroidPeer.Refused()
        }
    }

    /// The heal flushes a hold whose session is still unanswered by declining again: nothing goes, sealed or cleartext,
    /// and the id stays held for the answer.
    @Test func aHealBeforeTheAnswerKeepsTheHold() throws {
        let (fixture, android) = try rig()
        let id = canonicalId(1)
        let frame = try dm("held through a heal", android, fixture, id: id)
        fixture.deliver(frame, from: android)
        _ = try ourReset(fixture, android)
        copy(frame, into: fixture)

        fixture.engine.heal()
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 1)
        #expect(fixture.transport.written(.receipt).isEmpty)
        #expect(fixture.sealedReceipts(to: android).count == 1, "only the first delivery's")
    }

    /// With no session at all, the re-ack starts none (an answer never initiates, knit-next `927eeba98`): it is held, and
    /// nothing goes in the clear.
    @Test func aReAckWithNoSessionStartsNoneAndIsHeld() throws {
        let (fixture, android) = try rig()
        let id = canonicalId(1)
        let frame = try dm("then forgotten", android, fixture, id: id)
        fixture.deliver(frame, from: android)
        _ = fixture.engine.ratchet.forget(alice.nodeId)

        copy(frame, into: fixture, after: floor)
        #expect(fixture.engine.ratchet.session(of: alice.nodeId) == nil, "no init minted")
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 1)
        #expect(fixture.transport.written(.receipt).isEmpty)
        #expect(fixture.engine.receipts == RatchetReceiptCounts(receiptsSealed: 1, receiptsHeld: 1, receiptsHeldNow: 1))
    }

    /// knit-next ADR 2026-10.8hn6's rule 5, at the exists-gate (`acknowledge(…, rideOwnFirstContact = true)`,
    /// `InboundPipeline.kt:1865` at `989abec66`): a v1 first contact's receipt minted our init, and a copy past the floor
    /// re-seals riding that init, still unanswered, unflagged, as Kotlin's does. Nothing is held.
    @Test func aReAckPastTheFloorRidesOurFirstContactInit() throws {
        let (fixture, android) = try rig()
        let id = canonicalId(1)
        let frame = try alice.directMessage("hello, stranger", to: me, id: id, sentAt: now)
        fixture.deliver(frame, from: alice)
        let session = try #require(fixture.engine.ratchet.session(of: alice.nodeId))
        #expect(session.weAreInitiator && !session.confirmed && session.lastResetSentAt == 0, "our first-contact init")

        copy(frame, into: fixture, after: floor)
        #expect(fixture.engine.receipts == RatchetReceiptCounts(receiptsSealed: 2))
        #expect(fixture.engine.presentation.heldTicks.count(for: alice.nodeId) == 0)
        let receipt = try #require(fixture.sealedReceipts(to: android).last)
        let header = try #require(try ChatContent(decoding: receipt.envelope.payload).enc?.ratchet)
        #expect(header.initial?.eph == session.initEphPub, "it rides the init")
        #expect(header.flags & RatchetHeader.resetFlag == 0)
    }
}
