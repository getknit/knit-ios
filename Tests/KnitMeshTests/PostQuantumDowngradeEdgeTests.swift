import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The downgrade lock's answers past their happy path (the `pqxdh` contract, §8, revisions 1, 8, 13 and 16; ADR 2026-12.w2fp),
/// on one engine of this port with an Android phone it holds locked: a copy of a refused init and an unsigned one count as
/// the contract says and answer nothing; a refusal this phone is not ready to answer asks for the peer's keys; our floor
/// shut, a reset declined, the roster's budget spent and a read that fails each leave the pair as it was.
@Suite struct PostQuantumDowngradeEdgeTests {
    let alice = TestPeer(seed: 1)
    let bob = TestPeer(seed: 2)
    static let day: Int64 = 86_400_000
    /// A profile's bits with neither the ratchet's nor `CAP_PQ`: a phone that never ran the ratchet.
    static let noRatchet: Int64 = 0xF

    /// Alice, post-quantum on, holding Android bob's profile with `capabilities` and his `pqkeys` pinned at her clock, and
    /// his thread accepted, so he is locked, unless `accepted` says not.
    func locked(
        stores: MeshStores = .inMemory(), capabilities: Int64 = AndroidPeer.capabilities, accepted: Bool = true
    ) throws -> (fixture: EngineFixture, android: AndroidPeer) {
        let fixture = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capabilities, prekey: android.prekey.info), from: bob)
        if accepted {
            fixture.stores.conversations.accept(bob.nodeId.string)
        }
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf("pqkeys-bob"), sentAt: now), from: bob)
        #expect(fixture.postQuantum(of: bob)?.isPinned == true)
        return (fixture, android)
    }

    func refusals(_ fixture: EngineFixture) -> Int {
        fixture.engine.postQuantumCounts.pqDowngradeRefused
    }

    func resetLines(_ fixture: EngineFixture) -> Int {
        fixture.log.all.filter { $0.contains("ratchet reset to") }.count
    }

    private func v1(_ fixture: EngineFixture, _ tag: String) throws -> TestFrame {
        try bob.directMessage("v1 \(tag)", to: alice, id: frameIdOf(tag), sentAt: fixture.clock.wallMilliseconds())
    }

    // MARK: Copies and unsigned frames

    /// A copy of a refused flagged init arrives under the router's guard: an id already counted counts nothing more (§10,
    /// revision 37) and answers nothing, so a re-served reset resets at most once (§8, revision 13). Another id of the same
    /// sender counts, once.
    @Test func aCopyOfARefusedInitCountsNothingMoreAndAnswersNothing() throws {
        let (fixture, android) = try locked()
        let now = fixture.clock.wallMilliseconds()
        let frame = try android.resetDm(to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("classical"), at: now)
        fixture.deliver(frame, from: android)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 1)
        fixture.deliver(frame, from: android)
        fixture.deliver(frame, from: android)
        #expect(refusals(fixture) == 1, "the copies count nothing")
        #expect(resetLines(fixture) == 1, "and answer nothing")
        let other = try v1(fixture, "classical-2")
        fixture.deliver(other, from: bob)
        fixture.deliver(other, from: bob)
        #expect(refusals(fixture) == 2, "another id counts once")
    }

    /// An unflagged one, refused with no session held, is read read-only once our own v4 reset is out (the `pqxdh` contract,
    /// §8, F4): its copy meets our pending init, opens, and counts and answers nothing.
    @Test func anUnflaggedCopyAfterOurResetIsReadAndCountsNothing() throws {
        let (fixture, android) = try locked()
        let now = fixture.clock.wallMilliseconds()
        let frame = try android.dm("an old session", to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("classical"), sentAt: now)
        fixture.deliver(frame, from: android)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 1)
        fixture.deliver(frame, from: android)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 1, "read, never counted")
        #expect(fixture.stores.messages.message(frameIdOf("classical")) != nil, "delivered")
    }

    /// An unsigned tick riding a classical init from a locked peer is refused, uncounted and unanswered: only a signed frame
    /// is evidence.
    @Test func anUnsignedClassicalInitIsRefusedUncounted() throws {
        let (fixture, android) = try locked()
        let tick = MessageContent(body: "", ctl: MessageContent.Control.receipt, ack: frameIdOf("ours"))
        let frame = try android.dm(
            tick,
            to: alice,
            prekey: try fixture.ourPrekey(),
            id: frameIdOf("tick"),
            sentAt: fixture.clock.wallMilliseconds(),
            v3: true,
            signed: false,
            relay: false
        )
        fixture.deliver(frame, from: android)
        #expect(fixture.engine.dropped[.ratchetDowngradeRefused] == 1)
        #expect(refusals(fixture) == 0 && resetLines(fixture) == 0)
        #expect(fixture.engine.ratchet.session(of: bob.nodeId) == nil)
    }

    // MARK: The answer's gates

    /// Bob's `pqkeys` aged past 28 days: this phone is not ready toward him, so his refused v1 DM raises one want for his
    /// keys (revision 8) and sends no reset.
    @Test func aRefusalThisPhoneIsNotReadyToAnswerAsksForThePeersKeys() throws {
        let (fixture, _) = try locked()
        fixture.advance(29 * Self.day)
        fixture.deliver(try v1(fixture, "aged"), from: bob)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(fixture.log.all.contains { $0.contains("mesh downgrade gate: not ready toward \(bob.nodeId), asking for its pqkeys") })
    }

    /// Our 6 h undecryptable floor shut toward bob: a refusal that would otherwise reset sends nothing.
    @Test func ourShutFloorAnswersARefusalWithNothing() throws {
        let (fixture, _) = try locked()
        fixture.engine.ratchet.lastUnreadableResetAt[bob.nodeId] = fixture.clock.wallMilliseconds()
        fixture.deliver(try v1(fixture, "floored"), from: bob)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(!fixture.log.all.contains { $0.contains("mesh downgrade gate:") }, "ready, and floored: no want, no line")
    }

    /// A direct contact whose reset the reset path declines, a peer whose profile never carried the ratchet's bits: the
    /// refusal is counted and the decline logged.
    @Test func aDirectContactsDeclinedResetIsLogged() throws {
        let (fixture, _) = try locked(capabilities: Self.noRatchet)
        fixture.deliver(try v1(fixture, "no-ratchet"), from: bob)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(fixture.log.all.contains { $0.contains("mesh no post-quantum reset to \(bob.nodeId): peer is not ratchet-capable") })
    }

    /// A peer in the keep set only through a group roster, the roster's hourly budget spent: its refusals fall back to the
    /// 3-frame heuristic, each counted as declined, and the third sends the heuristic's reset through the reset's own
    /// path, which declines it here, logged.
    @Test func pastTheRostersBudgetTheThirdRefusalTakesTheHeuristicsReset() throws {
        let (fixture, _) = try locked(capabilities: Self.noRatchet, accepted: false)
        let group = try #require(fixture.engine.createGroup(with: [bob.nodeId]))
        fixture.stores.conversations.accept(group.id)
        let monotonic = fixture.clock.monotonicMilliseconds()
        for _ in 0..<PqRosterResetBudget.perHour {
            fixture.engine.postQuantumState.rosterResets.take(now: monotonic)
        }
        for index in 0..<3 {
            fixture.deliver(try v1(fixture, "roster-\(index)"), from: bob)
        }
        #expect(refusals(fixture) == 3 && fixture.engine.postQuantumCounts.pqRosterResetsDeclined == 3)
        let declined = fixture.log.all.filter { $0.contains("mesh no session reset to \(bob.nodeId): peer is not ratchet-capable") }
        #expect(declined.count == 1, "the heuristic's reset, at the third")
    }

    // MARK: Reads that fail

    /// The pin's stamp, read again for the answer, unreadable or failing (the third post-quantum read of a classical
    /// init's door: the open's lock, the door's lock, then this one): the refusal is counted and nothing is answered.
    @Test(arguments: [false, true])
    func aPinStampThatCannotBeReadAnswersNothing(failing: Bool) throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let (fixture, android) = try locked(stores: stores)
        let now = fixture.clock.wallMilliseconds()
        let frame = try android.dm("hello", to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("stamp"), sentAt: now)
        peers.spoilPostQuantumReads(after: 2, failing: failing)
        fixture.deliver(frame, from: android)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(!fixture.log.all.contains { $0.contains("downgrade gate") || $0.contains("no post-quantum reset") })
    }

    /// The readiness read fails its unit (a v1 DM's fourth post-quantum read): this phone counts itself not ready, and asks.
    @Test func aReadinessReadThatFailsAsksForTheKeys() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let (fixture, _) = try locked(stores: stores)
        peers.spoilPostQuantumReads(after: 3, failing: true)
        fixture.deliver(try v1(fixture, "readiness"), from: bob)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 0)
        #expect(fixture.log.all.contains { $0.contains("mesh downgrade gate: not ready toward \(bob.nodeId)") })
    }

    /// The direct-contact read fails (the third read of the verified peers, after the two locks'): the contact is taken for
    /// a roster-only peer, whose reset draws on the roster's budget.
    @Test func aFailedDirectContactReadDrawsOnTheRostersBudget() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let (fixture, _) = try locked(stores: stores)
        peers.failVerifiedReads(after: 2)
        fixture.deliver(try v1(fixture, "direct"), from: bob)
        #expect(refusals(fixture) == 1 && resetLines(fixture) == 1)
        var budget = fixture.engine.postQuantumState.rosterResets
        let monotonic = fixture.clock.monotonicMilliseconds()
        var left = 0
        while budget.available(now: monotonic) {
            budget.take(now: monotonic)
            left += 1
        }
        #expect(left == PqRosterResetBudget.perHour - 1, "one of the hour's four went")
    }

    /// A profile whose lock reads at the row's read and is unreadable at the write writes nothing.
    @Test func aLockUnreadableAtTheWriteLeavesTheProfileUnwritten() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let (fixture, _) = try locked(stores: stores)
        let now = fixture.clock.wallMilliseconds()
        peers.spoilPostQuantumReads(after: 1, failing: false)
        fixture.deliver(try bob.profile(name: "Changed", version: now + 10, publishedAt: now + 10), from: bob)
        #expect(fixture.stores.peers.peer(bob.nodeId)?.name == "Peer")
        #expect(fixture.log.all.contains { $0.contains("mesh left a profile unwritten: the store refused it") })
    }

    /// v1 to a peer whose lock cannot be read never goes: the DM waits, as toward a locked one.
    @Test func noV1ToAPeerWhoseLockCannotBeRead() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let fixture = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: Self.noRatchet), from: bob)
        fixture.transport.clear()
        peers.failsPostQuantumReads = true
        let record = try #require(fixture.engine.sendDirectMessage("v1?", to: bob.nodeId))
        peers.failsPostQuantumReads = false
        #expect(record.pendingKey && fixture.transport.written(.chat).isEmpty)
        #expect(fixture.log.all.contains { $0.contains("mesh DM \(record.id) not sealed v1: its peer's post-quantum key is pinned") })
        #expect(fixture.engine.readPostQuantumTarget(of: bob.nodeId) == .classical, "the control, read again")
    }

    // MARK: The reinstalled-node reset

    /// The reset a reinstall owes waits for a peer whose profile carries `CAP_PQ` until its `pqkeys` pin, and for one whose
    /// read fails; it goes once they pin, or logs why not. A peer with no row owes nothing.
    @Test func theReinstalledNodeResetWaitsForThePinThenGoes() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let fixture = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let carol = TestPeer(seed: 3)
        let android = try AndroidPeer(bob)
        let now = fixture.clock.wallMilliseconds()
        let capable = AndroidPeer.capabilities | Capabilities.pq.rawValue
        fixture.deliver(try bob.profile(publishedAt: now, capabilities: capable, prekey: android.prekey.info, pqv: now), from: bob)
        fixture.deliver(try carol.profile(publishedAt: now, capabilities: Self.noRatchet | Capabilities.pq.rawValue, pqv: now), from: carol)
        #expect(!fixture.engine.reinstallResetWaits(for: TestPeer(seed: 4).nodeId), "no row")
        peers.failsPostQuantumReads = true
        #expect(fixture.engine.reinstallResetWaits(for: TestPeer(seed: 4).nodeId), "a read that fails waits")
        peers.failsPostQuantumReads = false
        #expect(fixture.engine.reinstallResetWaits(for: bob.nodeId) && fixture.engine.reinstallResetWaits(for: carol.nodeId))
        #expect(fixture.engine.postQuantumState.owedResets.count == 3)
        // Each in the keep set by the time it pins, which is when the keep set is read (revision 25).
        fixture.stores.conversations.accept(bob.nodeId.string)
        fixture.stores.conversations.accept(carol.nodeId.string)
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf("pqkeys-bob"), sentAt: now), from: bob)
        #expect(resetLines(fixture) == 1, "bob's pin sent the reset it owed")
        fixture.clock.advance(PqKeysChurn.refillMilliseconds)
        fixture.deliver(try carol.pqKeys(version: now, id: frameIdOf("pqkeys-carol"), sentAt: now), from: carol)
        #expect(fixture.log.all.contains { $0.contains("mesh the reset owed \(carol.nodeId) since its pqkeys pinned did not go") })
        // Carol's decline, a profile with no ratchet, will not clear, so it ends her hold (revision 38).
        #expect(fixture.engine.postQuantumState.owedResets == [TestPeer(seed: 4).nodeId])
    }
}
