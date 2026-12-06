import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The restore rule's keep set and triggers (the `pqxdh` contract, §8, "Restore", revisions 23, 25 and 27): the reinstalled
/// node's reset toward a `CAP_PQ` peer is held, and fires at a pin, an accept, a verify or an unblock toward a kept peer or
/// a group co-member, never dropped; and the downgrade gate's answer over our own pending v4 init.
extension PostQuantumDowngradeEdgeTests {
    // MARK: The restore rule's keep set (revision 25)

    /// Alice holding bob's profile, `CAP_PQ` in it, with his reinstalled-node reset held, his `pqkeys` not yet pinned.
    private func heldForBob() throws -> EngineFixture {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let capable = AndroidPeer.capabilities | Capabilities.pq.rawValue
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capable, prekey: android.prekey.info, pqv: now), from: bob)
        #expect(fixture.engine.reinstallResetWaits(for: bob.nodeId))
        return fixture
    }

    private func pinBob(_ fixture: EngineFixture) throws {
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf("pqkeys-bob"), sentAt: now), from: bob)
        #expect(fixture.postQuantum(of: bob)?.isPinned == true)
    }

    /// A stranger's reset stays held through its pin, since the keep set is read when it fires, and goes on the accept.
    @Test func aStrangersHeldResetStaysHeldThroughItsPinAndGoesOnTheAccept() throws {
        let fixture = try heldForBob()
        try pinBob(fixture)
        #expect(resetLines(fixture) == 0 && fixture.engine.postQuantumState.owedResets == [bob.nodeId], "held, not sent")
        fixture.stores.conversations.accept(bob.nodeId.string)
        fixture.engine.onAccepted(bob.nodeId)
        #expect(resetLines(fixture) == 1 && fixture.engine.postQuantumState.owedResets.isEmpty)
    }

    /// At the accept the held reset goes before the at-once re-root (§8, "never dropped"; the pin and Android's tick re-root
    /// last): over the classical session the stranger started, ours the smaller id, the held reset goes as a v4 reset, and no
    /// `CTL_PQ_ROOT` goes first to decline it as "still on its way" after it was taken off the held set.
    @Test func atTheAcceptTheHeldResetGoesBeforeTheReRoot() throws {
        try #require(alice.nodeId < bob.nodeId, "alice re-roots at once only as the smaller id")
        let fixture = try heldForBob()
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let hello = try android.dm("hello", to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("bob-hello"), sentAt: now)
        fixture.deliver(hello, from: android)
        #expect(fixture.engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == false, "the stranger's classical session")
        try pinBob(fixture)
        // Past the responder's skew wait over the classical root, so the at-once re-root is due at the accept.
        fixture.advance(360_000)
        #expect(resetLines(fixture) == 0 && fixture.engine.postQuantumState.owedResets == [bob.nodeId])
        fixture.stores.conversations.accept(bob.nodeId.string)
        fixture.engine.onAccepted(bob.nodeId)
        #expect(resetLines(fixture) == 1 && fixture.engine.postQuantumState.owedResets.isEmpty, "the held reset went")
        #expect(fixture.engine.postQuantumCounts.pqReRootsSent == 0, "no CTL_PQ_ROOT before it")
        #expect(!fixture.log.all.contains { $0.contains("since its pqkeys pinned did not go") })
        let last = fixture.transport.written(.chat).last { $0.envelope.recipientId == bob.nodeId.string }
        let enc = try #require(last.flatMap { try? ChatContent(decoding: $0.envelope.payload).enc })
        #expect(enc.version == EncEnvelope.Version.pqInit && enc.ratchet?.flags == RatchetHeader.resetFlag, "a v4 reset")
        #expect(fixture.engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
    }

    /// A DM written to them is no restore trigger (§8, "Restore": "exactly these"; Android's `onAuthoredDm` fires none): the
    /// held reset stays held through it, and the accept after it sends it.
    @Test func aWrittenDmIsNoRestoreTrigger() throws {
        let fixture = try heldForBob()
        try pinBob(fixture)
        _ = try #require(fixture.engine.sendDirectMessage("hello", to: bob.nodeId))
        #expect(resetLines(fixture) == 0 && fixture.engine.postQuantumState.owedResets == [bob.nodeId], "held through the DM")
        fixture.engine.onAccepted(bob.nodeId)
        #expect(resetLines(fixture) == 1 && fixture.engine.postQuantumState.owedResets.isEmpty)
    }

    /// A blocked co-member of a group we hold gets it at the pin: ADR 010 keeps seeds flowing to it, and this reset forces
    /// its seed flush (qerd). A block never drops a held reset.
    @Test func aBlockedCoMembersHeldResetGoesAtThePinAndABlockDropsNothing() throws {
        let fixture = try heldForBob()
        let roster = [alice, bob].map { GroupMember(nodeId: $0.nodeId.string) }
        fixture.stores.groups.save(GroupRecord(id: "g-1", createdBy: alice.nodeId.string, createdAt: 1, roster: roster))
        fixture.engine.block(bob.nodeId)
        #expect(fixture.engine.postQuantumState.owedResets == [bob.nodeId], "a block drops nothing")
        try pinBob(fixture)
        #expect(resetLines(fixture) == 1, "sent at the pin, to a blocked co-member")
    }

    /// Blocked and in no group, the held reset stays through the pin; the unblock of an accepted peer sends it.
    @Test func aBlockedPeersHeldResetStaysHeldAndGoesOnTheUnblock() throws {
        let fixture = try heldForBob()
        fixture.stores.conversations.accept(bob.nodeId.string)
        fixture.engine.block(bob.nodeId)
        try pinBob(fixture)
        #expect(resetLines(fixture) == 0 && fixture.engine.postQuantumState.owedResets == [bob.nodeId])
        fixture.engine.unblock(bob.nodeId)
        #expect(resetLines(fixture) == 1 && fixture.engine.postQuantumState.owedResets.isEmpty)
    }

    /// The safety-number verify accepts their DM, so a stranger's held reset goes on it (revision 27).
    @Test func aHeldResetGoesOnTheVerify() throws {
        let fixture = try heldForBob()
        try pinBob(fixture)
        #expect(resetLines(fixture) == 0)
        fixture.engine.setVerified(bob.nodeId, true)
        #expect(resetLines(fixture) == 1 && fixture.engine.postQuantumState.owedResets.isEmpty)
    }

    /// A renewed `pqkeys` frame fires it too, once the peer is kept by then (revision 27): every pin is a trigger.
    @Test func aHeldResetGoesOnARenewedPin() throws {
        let fixture = try heldForBob()
        try pinBob(fixture)
        fixture.stores.conversations.accept(bob.nodeId.string)
        #expect(resetLines(fixture) == 0, "an accept written to the store alone fires nothing")
        fixture.clock.advance(PqKeysChurn.refillMilliseconds)
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf("pqkeys-bob-2"), sentAt: now), from: bob)
        #expect(resetLines(fixture) == 1 && fixture.engine.postQuantumState.owedResets.isEmpty)
    }

    /// A held reset whose roster read fails stays held: a read that fails never sends it (revision 25).
    @Test func aHeldResetWhoseRosterReadFailsStaysHeld() throws {
        let base = MeshStores.inMemory()
        let groups = FailingGroupReads(base.groups, transactor: base.transactor)
        let fixture = try EngineFixture.postQuantum(
            alice, stores: base.replacing(groups: groups), keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let capable = AndroidPeer.capabilities | Capabilities.pq.rawValue
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capable, prekey: android.prekey.info, pqv: now), from: bob)
        #expect(fixture.engine.reinstallResetWaits(for: bob.nodeId))
        // Accepted as a DM, so the lock reads no roster; the reset's own read does, first, and fails.
        fixture.stores.conversations.accept(bob.nodeId.string)
        groups.failsReads = true
        try pinBob(fixture)
        #expect(resetLines(fixture) == 0 && fixture.engine.postQuantumState.owedResets == [bob.nodeId])
    }

    /// A refused flagged reset meeting our own pending v4 init is no evidence for another: the gate logs why, and no reset
    /// goes (§8, revision 11).
    @Test func aRefusalOverOurOwnPendingV4InitIsLoggedAndAnswersNothing() throws {
        let (fixture, android) = try locked()
        _ = try #require(fixture.engine.sendDirectMessage("our v4 init", to: bob.nodeId))
        #expect(fixture.engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try android.resetDm(to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("reset"), at: now), from: android)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(fixture.log.all.contains { $0.contains("mesh downgrade gate: \(frameIdOf("reset")) from \(bob.nodeId)") })
    }
}
