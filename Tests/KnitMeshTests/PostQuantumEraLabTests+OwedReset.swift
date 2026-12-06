import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// The retries of a remnant's owed reset on engines of this port (the `pqxdh` contract, §8, revisions 28 and 29): the heal
/// sends it and settles it; it waits behind our floor; and it is settled with nothing sent once the session it was owed
/// against moved, the peer is no longer locked, or its newest remnant is a day old. An unsigned remnant raises nothing.
extension PostQuantumEraLabTests {
    /// Alice has locked bob and holds a confirmed post-quantum session with him, past her own floor, bob not ready toward
    /// her.
    private func confirmedPq() throws -> EngineLab {
        let lab = try refusedReset()
        let withoutAlicesKeys = Self.dropping([alice.nodeId.string])
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        try send(lab, 1, 0, "on alice's root")
        try send(lab, 0, 1, "confirmed")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        lab[0].clock.advance(7 * Self.hour)
        lab[1].clock.advance(7 * Self.hour)
        let held = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(held.pq.postQuantum && held.confirmed)
        return lab
    }

    /// A reset owed toward bob for a remnant stamped `initAt` (now, by default), first owed `owedAt` (now, by default).
    private func owe(_ lab: EngineLab, initAt: Int64? = nil, owedAt: Int64? = nil) {
        let owed = OwedRemnantReset(
            frameId: frameIdOf("remnant"),
            sentAt: lab[0].clock.wallMilliseconds(),
            initAt: initAt ?? lab[0].clock.wallMilliseconds(),
            owedAt: owedAt ?? lab[0].clock.monotonicMilliseconds(),
            declines: 0,
            retryAt: 0
        )
        lab[0].engine.postQuantumState.remnantResets.owe(bob.nodeId, owed)
    }

    private func owesNothing(_ lab: EngineLab) -> Bool {
        lab[0].engine.postQuantumState.remnantResets.owedPeers.isEmpty
    }

    @Test func theHealSendsAnOwedResetAndSettlesIt() throws {
        let lab = try confirmedPq()
        let resets = resetLines(lab, 0)
        owe(lab)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets + 1 && owesNothing(lab))
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.confirmed == false, "our own v4 reset is out")
    }

    /// A declined reset backs off: a heal before its retry time leaves it owed and sends nothing.
    @Test func aHealInsideTheBackOffLeavesTheResetOwed() throws {
        let lab = try confirmedPq()
        let resets = resetLines(lab, 0)
        let owed = OwedRemnantReset(
            frameId: frameIdOf("remnant"),
            sentAt: lab[0].clock.wallMilliseconds(),
            initAt: lab[0].clock.wallMilliseconds(),
            owedAt: lab[0].clock.monotonicMilliseconds(),
            declines: 1,
            retryAt: lab[0].clock.monotonicMilliseconds() + RemnantResets.firstRetryMilliseconds
        )
        lab[0].engine.postQuantumState.remnantResets.owe(bob.nodeId, owed)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets && lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId) == owed)
    }

    /// Our floor shut, the reset waits, and stays owed.
    @Test func anOwedResetWaitsBehindOurFloor() throws {
        let lab = try confirmedPq()
        lab[0].engine.ratchet.lastUnreadableResetAt[bob.nodeId] = lab[0].clock.wallMilliseconds()
        let resets = resetLines(lab, 0)
        owe(lab)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets && lab[0].engine.postQuantumState.remnantResets.owedPeers == [bob.nodeId])
    }

    /// The root moved since: our own reset is out, so the session is no longer confirmed, and the retry settles with
    /// nothing sent; so does a remnant older than the session held (blocking finding 2).
    @Test func aRetryAfterTheRootMovedSettlesWithoutSending() throws {
        let lab = try confirmedPq()
        let session = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        owe(lab, initAt: session.establishedAt - WireProtocol.maxFutureSkewMilliseconds - 1)
        let resets = resetLines(lab, 0)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets && owesNothing(lab), "older than the session held")
        guard case .sent = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's own reset goes")
            return
        }
        owe(lab)
        let moved = resetLines(lab, 0)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == moved && owesNothing(lab), "the root moved")
    }

    /// A day after its newest remnant, the reset is owed no more; a peer no longer locked is owed nothing.
    @Test func aDayOldOrUnlockedOwedResetSettlesWithoutSending() throws {
        let lab = try confirmedPq()
        let resets = resetLines(lab, 0)
        owe(lab, owedAt: lab[0].clock.monotonicMilliseconds() - RemnantResets.ttlMilliseconds)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets && owesNothing(lab), "a day old")
        owe(lab)
        lab[0].engine.block(bob.nodeId)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets && owesNothing(lab), "no longer locked")
    }

    /// The v3 door admits a classical init unsigned; only a signed remnant raises a reset (knit-next ADR 059).
    @Test func anUnsignedRemnantRaisesNothing() throws {
        let lab = try confirmedPq()
        let session = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let now = lab[0].clock.wallMilliseconds()
        let initial = RatchetInit(eph: [UInt8](repeating: 3, count: 32), pkid: 1, at: now)
        let header = RatchetHeader(se: 1, ek: [UInt8](repeating: 5, count: 32), pe: 0, n: 0, initial: initial)
        let envelope = RelayEnvelope(
            type: .chat,
            id: frameIdOf("unsigned"),
            senderId: bob.nodeId.string,
            sentAt: now,
            recipientId: alice.nodeId.string,
            payload: []
        )
        var delta = RatchetEngine.OpenDelta(
            session: session,
            recvEpoch: nil,
            skippedInserts: [],
            consumedSkippedTag: nil,
            purgePeerRecvState: false,
            keepRecvTag: nil,
            reclaimed: false,
            openedRootTag: 1
        )
        delta.readClassicalRemnant = true
        let resets = resetLines(lab, 0)
        for signed in [false, true] {
            let route = RatchetInbound.Route(source: .link(bob.nodeId), signed: signed, origin: .firstVerdict, wire: nil)
            let ratchet = lab[0].engine.ratchet
            let open = DirectOpen(envelope: envelope, header: header, sender: bob.nodeId, route: route, now: now, before: ratchet)
            lab[0].engine.oweResetAfterRemnant(delta, open)
            #expect(resetLines(lab, 0) == resets + (signed ? 1 : 0), "signed: \(signed)")
        }
    }

    /// Bob's signed classical remnant, its init stamped `at` with ephemeral `eph`, read by alice under the session she holds.
    private func readRemnant(_ lab: EngineLab, at: Int64, eph: UInt8, sentAt: Int64? = nil) throws {
        let session = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let now = lab[0].clock.wallMilliseconds()
        let initial = RatchetInit(eph: [UInt8](repeating: eph, count: 32), pkid: 1, at: at)
        let header = RatchetHeader(se: 1, ek: [UInt8](repeating: 5, count: 32), pe: 0, n: 0, initial: initial)
        let envelope = RelayEnvelope(
            type: .chat,
            id: frameIdOf("remnant-\(eph)"),
            senderId: bob.nodeId.string,
            sentAt: sentAt ?? now,
            recipientId: alice.nodeId.string,
            payload: []
        )
        var delta = RatchetEngine.OpenDelta(
            session: session,
            recvEpoch: nil,
            skippedInserts: [],
            consumedSkippedTag: nil,
            purgePeerRecvState: false,
            keepRecvTag: nil,
            reclaimed: false,
            openedRootTag: 1
        )
        delta.readClassicalRemnant = true
        let route = RatchetInbound.Route(source: .link(bob.nodeId), signed: true, origin: .firstVerdict, wire: nil)
        let ratchet = lab[0].engine.ratchet
        let open = DirectOpen(envelope: envelope, header: header, sender: bob.nodeId, route: route, now: now, before: ratchet)
        lab[0].engine.oweResetAfterRemnant(delta, open)
    }

    /// A re-raise six hours on, for a remnant stamped older than the one held, keeps the larger stored stamp (revision 37:
    /// raised, never lowered); and a remnant's far-future signed time is stored clamped, as a refusal's is.
    @Test func aReRaiseNeverLowersTheStampAndARemnantsSignedTimeIsClamped() throws {
        let lab = try confirmedPq()
        let session = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let now = lab[0].clock.wallMilliseconds()
        let skew = WireProtocol.maxFutureSkewMilliseconds
        lab[0].engine.ratchet.lastUnreadableResetAt[bob.nodeId] = now
        try readRemnant(lab, at: now + Self.hour, eph: 4, sentAt: now + 30 * 24 * Self.hour)
        let first = try #require(lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId))
        #expect(first.initAt == max(now, session.establishedAt) + skew && first.sentAt == now + skew, "both clamped")
        lab[0].clock.advance(RemnantResets.floorMilliseconds)
        lab[0].engine.ratchet.lastUnreadableResetAt[bob.nodeId] = lab[0].clock.wallMilliseconds()
        try readRemnant(lab, at: session.establishedAt + 1, eph: 5)
        let raised = try #require(lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId))
        #expect(raised.frameId == frameIdOf("remnant-5"), "re-raised")
        #expect(raised.initAt == first.initAt, "the larger stamp kept")
    }

    /// A remnant's `init.at` far ahead is stored clamped past the session held (revision 31), and its entry still settles a
    /// day after its newest remnant.
    @Test func aRemnantStampedFarAheadIsClampedAndStillSettles() throws {
        let lab = try confirmedPq()
        let session = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let now = lab[0].clock.wallMilliseconds()
        // Our floor shut, so the reset stays owed.
        lab[0].engine.ratchet.lastUnreadableResetAt[bob.nodeId] = now
        try readRemnant(lab, at: now + 30 * 24 * Self.hour, eph: 4)
        let owed = try #require(lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId))
        #expect(owed.initAt == max(now, session.establishedAt) + WireProtocol.maxFutureSkewMilliseconds, "clamped")
        lab[0].clock.advance(RemnantResets.ttlMilliseconds)
        let resets = resetLines(lab, 0)
        lab[0].engine.heal()
        #expect(owesNothing(lab) && resetLines(lab, 0) == resets, "settled a day on")
    }

    // MARK: Revision 34: the owed v4 reset before the held restore reset

    /// Alice owes bob both a remnant's v4 reset, its back-off far off so no heal sends it, and a held reinstalled-node
    /// reset; answers the reset lines so far.
    private func owingBoth(_ lab: EngineLab) -> Int {
        let monotonic = lab[0].clock.monotonicMilliseconds()
        let owed = OwedRemnantReset(
            frameId: frameIdOf("remnant"),
            sentAt: lab[0].clock.wallMilliseconds(),
            initAt: lab[0].clock.wallMilliseconds(),
            owedAt: monotonic,
            declines: 1,
            retryAt: monotonic + Self.hour
        )
        lab[0].engine.postQuantumState.remnantResets.owe(bob.nodeId, owed)
        lab[0].engine.postQuantumState.owedResets.insert(bob.nodeId)
        return resetLines(lab, 0)
    }

    /// The trigger sent the owed v4 reset first: one reset went, the remnant's debt is settled, and the restore reset, run
    /// after it, sealed nothing over our own reset just out (a reset already went since the restore, read before any seal,
    /// revision 38) and is no longer held. In the old order the restore reset was the one sealed, and the remnant's debt then
    /// settled unsent over its unconfirmed root.
    private func owedWentFirst(_ lab: EngineLab, resets: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(resetLines(lab, 0) == resets + 1, "one reset", sourceLocation: sourceLocation)
        #expect(lab[0].engine.postQuantumState.remnantResets.owedPeers.isEmpty, "the owed v4 reset went", sourceLocation: sourceLocation)
        #expect(lab[0].engine.postQuantumState.owedResets.isEmpty, "the restore reset ran", sourceLocation: sourceLocation)
        // Our own v4 reset just out did the restore's job: the hold ends before anything is sealed (revision 38).
        #expect(lab[0].engine.postQuantumState.owedResetRetries.isEmpty, "and no retry is kept", sourceLocation: sourceLocation)
        let ended = "mesh the reset owed \(bob.nodeId) since its pqkeys pinned did not go: a reset already went since the restore"
        #expect(lab[0].log.all.contains { $0.contains(ended) }, "and sealed nothing on top", sourceLocation: sourceLocation)
        // In the old order the restore reset went and the debt then settled unsent: neither line may show here.
        let settled = "mesh the reset owed \(bob.nodeId) is settled: nothing calls for it any more"
        #expect(!lab[0].log.all.contains { $0.contains(settled) }, "the debt went, it did not settle", sourceLocation: sourceLocation)
        let sent = lab[0].log.all.filter { $0.contains("ratchet reset to \(bob.nodeId) sent") }
        #expect(sent.count == resets + 1, "exactly one reset sent at the trigger", sourceLocation: sourceLocation)
        let last = lab[0].transport.written(.chat).last { $0.envelope.recipientId == bob.nodeId.string }
        let enc = last.flatMap { try? ChatContent(decoding: $0.envelope.payload).enc }
        #expect(enc?.version == EncEnvelope.Version.pqInit, "a v4 reset", sourceLocation: sourceLocation)
    }

    @Test func atThePinTheOwedV4ResetGoesBeforeTheRestoreReset() throws {
        let lab = try confirmedPq()
        let resets = owingBoth(lab)
        lab[0].engine.postQuantumPinned(bob.nodeId)
        owedWentFirst(lab, resets: resets)
    }

    @Test func atTheAcceptTheOwedV4ResetGoesBeforeTheRestoreReset() throws {
        let lab = try confirmedPq()
        let resets = owingBoth(lab)
        lab[0].engine.onAccepted(bob.nodeId)
        owedWentFirst(lab, resets: resets)
    }

    @Test func atTheVerifyTheOwedV4ResetGoesBeforeTheRestoreReset() throws {
        let lab = try confirmedPq()
        let resets = owingBoth(lab)
        lab[0].engine.setVerified(bob.nodeId, true)
        owedWentFirst(lab, resets: resets)
    }

    @Test func atTheUnblockTheOwedV4ResetGoesBeforeTheRestoreReset() throws {
        let lab = try confirmedPq()
        lab[0].engine.block(bob.nodeId)
        let resets = owingBoth(lab)
        lab[0].engine.unblock(bob.nodeId)
        owedWentFirst(lab, resets: resets)
    }

    /// A DM written to bob is no restore trigger (§8, "Restore": "exactly these"; Android's `onAuthoredDm` fires neither):
    /// both debts stay as they were, the owed one inside its back-off, and the accept after it sends them in order.
    @Test func aWrittenDmFiresNeitherTheOwedRetryNorTheRestoreReset() throws {
        let lab = try confirmedPq()
        let resets = owingBoth(lab)
        let owed = lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId)
        _ = try #require(lab[0].engine.sendDirectMessage("written, not accepted", to: bob.nodeId))
        #expect(resetLines(lab, 0) == resets, "no reset on the DM")
        #expect(lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId) == owed, "the owed v4 reset untouched")
        #expect(lab[0].engine.postQuantumState.owedResets == [bob.nodeId], "the restore reset still held")
        lab[0].engine.onAccepted(bob.nodeId)
        owedWentFirst(lab, resets: resets)
    }
}
