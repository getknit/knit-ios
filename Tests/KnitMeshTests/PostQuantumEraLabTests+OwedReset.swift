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
    private func readRemnant(_ lab: EngineLab, at: Int64, eph: UInt8) throws {
        let session = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let now = lab[0].clock.wallMilliseconds()
        let initial = RatchetInit(eph: [UInt8](repeating: eph, count: 32), pkid: 1, at: at)
        let header = RatchetHeader(se: 1, ek: [UInt8](repeating: 5, count: 32), pe: 0, n: 0, initial: initial)
        let envelope = RelayEnvelope(
            type: .chat,
            id: frameIdOf("remnant-\(eph)"),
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
        let route = RatchetInbound.Route(source: .link(bob.nodeId), signed: true, origin: .firstVerdict, wire: nil)
        let ratchet = lab[0].engine.ratchet
        let open = DirectOpen(envelope: envelope, header: header, sender: bob.nodeId, route: route, now: now, before: ratchet)
        lab[0].engine.oweResetAfterRemnant(delta, open)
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

    /// A re-raise, a new ephemeral, keeps the entry's declines and its back-off (revision 31): nothing goes before its time.
    @Test func aReRaiseKeepsTheDeclinesAndTheBackOff() throws {
        let lab = try confirmedPq()
        let monotonic = lab[0].clock.monotonicMilliseconds()
        let retryAt = monotonic + RemnantResets.declineRetryAt(0, declines: 3)
        let backingOff = OwedRemnantReset(
            frameId: frameIdOf("remnant"),
            sentAt: lab[0].clock.wallMilliseconds(),
            initAt: lab[0].clock.wallMilliseconds(),
            owedAt: monotonic,
            declines: 3,
            retryAt: retryAt
        )
        lab[0].engine.postQuantumState.remnantResets.owe(bob.nodeId, backingOff)
        let resets = resetLines(lab, 0)
        try readRemnant(lab, at: lab[0].clock.wallMilliseconds(), eph: 6)
        let owed = try #require(lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId))
        #expect(owed.declines == 3 && owed.retryAt == retryAt && resetLines(lab, 0) == resets, "kept, nothing sent")
        #expect(owed.frameId == frameIdOf("remnant-6"), "the newest remnant stands for it")
    }
}
