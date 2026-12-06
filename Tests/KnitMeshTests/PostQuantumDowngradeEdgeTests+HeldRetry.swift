import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A held restore reset whose release is declined for a reason that will clear keeps its hold (the `pqxdh` contract, §8,
/// "Restore", revision 38): retried at the next trigger and at each heal past a back-off from 60 s doubling to 6 h, while
/// the heal is never a trigger of its own. A decline once a reset went since the restore ends it: revision 34's tests,
/// where the owed v4 reset goes first, read that case.
extension PostQuantumDowngradeEdgeTests {
    /// Alice holding bob's profile, `CAP_PQ` in it and his thread accepted, his reinstalled-node reset held, and her own
    /// classical reset toward him just out, before his `pqkeys` pinned.
    private func heldOverOurClassicalReset() throws -> EngineFixture {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let capable = AndroidPeer.capabilities | Capabilities.pq.rawValue
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capable, prekey: android.prekey.info, pqv: now), from: bob)
        fixture.stores.conversations.accept(bob.nodeId.string)
        #expect(fixture.engine.reinstallResetWaits(for: bob.nodeId))
        guard case .sent = fixture.engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("the classical reset goes")
            throw RatchetSessionSide.Unexpected()
        }
        let held = try #require(fixture.engine.ratchet.session(of: bob.nodeId))
        #expect(held.weAreInitiator && !held.confirmed && !held.pq.postQuantum)
        return fixture
    }

    private func pinBob(_ fixture: EngineFixture, tag: String = "pqkeys-bob") throws {
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf(tag), sentAt: now), from: bob)
        #expect(fixture.postQuantum(of: bob)?.isPinned == true)
    }

    /// Declined at the pin inside our classical reset's floor, the hold stays; a heal inside its back-off sends nothing, and
    /// the first heal past it sends the reset, v4 now, and ends the hold.
    @Test func aReleaseDeclinedInsideOurFloorStaysHeldAndGoesOnALaterHeal() throws {
        let fixture = try heldOverOurClassicalReset()
        let resets = resetLines(fixture)
        try pinBob(fixture)
        #expect(resetLines(fixture) == resets, "declined inside the floor")
        #expect(fixture.engine.postQuantumState.owedResets == [bob.nodeId], "and still held")
        #expect(fixture.engine.postQuantumState.owedResetRetries[bob.nodeId]?.declines == 1)
        #expect(fixture.log.all.contains { $0.contains("our reset is still on its way; held for a retry") })
        fixture.advance(30_000)
        fixture.engine.heal()
        #expect(resetLines(fixture) == resets, "inside the back-off")
        fixture.advance(31_000)
        fixture.engine.heal()
        #expect(resetLines(fixture) == resets + 1, "the heal past the back-off and the floor sends it")
        #expect(fixture.engine.postQuantumState.owedResets.isEmpty && fixture.engine.postQuantumState.owedResetRetries.isEmpty)
        let last = fixture.transport.written(.chat).last { $0.envelope.recipientId == bob.nodeId.string }
        #expect(try last.flatMap { try ChatContent(decoding: $0.envelope.payload).enc }?.version == EncEnvelope.Version.pqInit)
    }

    /// Each decline doubles the back-off from 60 s, up to the 6 h floor.
    @Test func theHeldResetsBackOffDoublesFromAMinuteToSixHours() throws {
        let fixture = try heldOverOurClassicalReset()
        try pinBob(fixture)
        let start = fixture.clock.monotonicMilliseconds()
        var gaps: [Int64] = []
        for _ in 0..<10 {
            if let retry = fixture.engine.postQuantumState.owedResetRetries[bob.nodeId] {
                gaps.append(retry.retryAt - start)
            }
            fixture.engine.releaseOwedReset(to: bob.nodeId)
        }
        let minute: Int64 = 60_000
        #expect(gaps.prefix(4) == [minute, 2 * minute, 4 * minute, 8 * minute])
        #expect(gaps.last == RatchetResetPolicy.resetMilliseconds, "capped at 6 h")
    }

    /// The heal retries only a hold a decline kept: a stranger's fresh hold, its pin past and the user's accept written to
    /// the store alone, is not released by a heal, however late.
    @Test func theHealIsNoTriggerForAFreshHold() throws {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let capable = AndroidPeer.capabilities | Capabilities.pq.rawValue
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capable, prekey: android.prekey.info, pqv: now), from: bob)
        #expect(fixture.engine.reinstallResetWaits(for: bob.nodeId))
        try pinBob(fixture)
        fixture.stores.conversations.accept(bob.nodeId.string)
        fixture.advance(RatchetResetPolicy.resetMilliseconds)
        fixture.engine.heal()
        #expect(resetLines(fixture) == 0 && fixture.engine.postQuantumState.owedResets == [bob.nodeId], "still held, unsent")
        #expect(fixture.engine.postQuantumState.owedResetRetries.isEmpty)
    }

    /// A kept hold whose job another reset of ours did meanwhile ends at the heal before anything is sealed: no second
    /// reset goes (revision 38, "a later reset supersedes it").
    @Test func aKeptHoldEndsWithoutAResetOnceAnotherResetOfOursWent() throws {
        let fixture = try heldOverOurClassicalReset()
        try pinBob(fixture)
        #expect(fixture.engine.postQuantumState.owedResetRetries[bob.nodeId] != nil, "declined in the floor, kept")
        // Past the floor, our own v4 reset goes by another path; the clock alone moves, so no heal runs meanwhile.
        fixture.clock.advance(RatchetResetPolicy.resetReplacementMilliseconds + 1000)
        guard case .sent = fixture.engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("our v4 reset goes")
            return
        }
        let resets = resetLines(fixture)
        fixture.clock.advance(RatchetResetPolicy.resetReplacementMilliseconds + 1000)
        fixture.engine.heal()
        #expect(resetLines(fixture) == resets, "no second reset")
        #expect(fixture.engine.postQuantumState.owedResets.isEmpty && fixture.engine.postQuantumState.owedResetRetries.isEmpty)
    }

    /// §7's first rule comes before "already went": our own v4 reset pending on a KEM prekey bob has since rotated away from
    /// is no reset that did the restore's job. His renewed pin, a trigger once he is kept, re-roots it instead of ending the
    /// hold silently.
    @Test func aPendingV4ResetOnASupersededKemPrekeyIsReRootedNotTakenForTheRestore() throws {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let capable = AndroidPeer.capabilities | Capabilities.pq.rawValue
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capable, prekey: android.prekey.info, pqv: now), from: bob)
        #expect(fixture.engine.reinstallResetWaits(for: bob.nodeId))
        try pinBob(fixture)
        guard case .sent = fixture.engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("our v4 reset goes")
            return
        }
        #expect(fixture.engine.ratchet.session(of: bob.nodeId)?.pq.kpkid == 1, "pending on his KEM prekey 1")
        fixture.stores.conversations.accept(bob.nodeId.string)
        fixture.clock.advance(PqKeysChurn.limitMilliseconds + RatchetResetPolicy.resetReplacementMilliseconds)
        let resets = resetLines(fixture)
        let later = fixture.clock.wallMilliseconds()
        let rotated = try bob.pqKeys(version: later, id: frameIdOf("pqkeys-rotated"), sentAt: later, kemId: 2, kemSeed: 2)
        fixture.deliver(rotated, from: bob)
        #expect(resetLines(fixture) == resets + 1, "re-rooted onto his new KEM prekey")
        #expect(fixture.engine.ratchet.session(of: bob.nodeId)?.pq.kpkid == 2)
        #expect(fixture.engine.postQuantumState.owedResets.isEmpty, "and the hold ended with the reset sent")
    }

    /// A kept hold that finds its peer no longer kept, blocked since, is no decline: its retry entry goes, so the heal stops
    /// reading it, and the hold waits for a trigger as before revision 38.
    @Test func aKeptHoldWhosePeerLeftTheKeepSetWaitsForATriggerAgain() throws {
        let fixture = try heldOverOurClassicalReset()
        try pinBob(fixture)
        #expect(fixture.engine.postQuantumState.owedResetRetries[bob.nodeId] != nil, "declined in the floor, kept")
        fixture.engine.block(bob.nodeId)
        fixture.clock.advance(RatchetResetPolicy.resetReplacementMilliseconds + 1000)
        let resets = resetLines(fixture)
        fixture.engine.heal()
        #expect(resetLines(fixture) == resets, "nothing sent")
        #expect(fixture.engine.postQuantumState.owedResets == [bob.nodeId], "still held")
        #expect(fixture.engine.postQuantumState.owedResetRetries.isEmpty, "but no longer retried by the heal")
    }
}
