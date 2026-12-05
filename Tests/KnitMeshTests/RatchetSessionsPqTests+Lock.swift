import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// The session layer's phase 3b (the `pqxdh` contract, §8 and §9): nothing starts toward a locked peer this phone is not
/// ready toward, the re-root's stamps and its responder's skew wait, and a downgrade refusal's evidence.
extension RatchetSessionsPqTests {
    // MARK: Phase 3b: waiting, the re-root, the floors

    @Test func towardALockedPeerWeAreNotReadyTowardNothingStartsAndAMarkStillGoes() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.lock(true)
        let answer = alice.sessions.sealDm(
            to: bob.identity.bundle,
            prekey: try alice.peerPrekey(of: bob),
            plaintext: SealPlaintext(named: [1]),
            aad: Self.aad,
            now: Self.now
        )
        #expect(answer == RatchetSessions.Answer.settled(.waitsForPostQuantum))
        #expect(alice.session(with: bob) == nil, "no classical init")
        guard case .declined(let reason, _) = try alice.reset(to: bob, now: Self.now) else {
            Issue.record("a reset that needs an init waits")
            return
        }
        #expect(reason.contains("post-quantum"))
    }

    @Test func theReRootStampsOnlyLastResetSentAtAndKeepsOurUndecryptableFloorOpen() throws {
        let (alice, bob) = (try Side(), try Side())
        #expect(try bob.open(try alice.seal("hello", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        alice.ready(toward: bob)
        let reRoot = try alice.reRoot(to: bob, now: Self.now + 120_000)
        guard case .sealed(let envelope, let plan) = reRoot else {
            Issue.record("the re-root goes, got \(reRoot)")
            return
        }
        #expect(plan.action == .reRoot && envelope.version == EncEnvelope.Version.pqInit)
        #expect(envelope.ratchet?.flags == RatchetHeader.resetFlag)
        let held = try #require(alice.session(with: bob))
        #expect(held.lastResetSentAt == Self.now + 120_000 && held.lastUnreadableResetAt == 0)
        #expect(alice.sessions.lastUnreadableResetAt[bob.identity.nodeId] == nil, "the in-memory twin stays")
        #expect(try bob.open(envelope, from: alice, now: Self.now + 120_000) == RatchetSessions.pqRootPlaintext)
        // Over a post-quantum root, nothing more is owed.
        guard case .declined = try alice.reRoot(to: bob, now: Self.now + 240_000) else {
            Issue.record("no re-root over a post-quantum root")
            return
        }
    }

    @Test func aResponderReRootWaitsOutTheSkewOnThePeersClock() throws {
        let (alice, bob) = (try Side(), try Side())
        // Alice's clock runs six minutes ahead of bob's: bob's session as responder is stamped with her `at`.
        let ahead = Self.now + 360_000
        #expect(try bob.open(try alice.seal("hello", to: bob, now: ahead), from: alice, now: Self.now) != nil)
        bob.ready(toward: alice)
        guard case .declined(let reason, _) = try bob.reRoot(to: alice, now: Self.now + 1000) else {
            Issue.record("the responder waits")
            return
        }
        #expect(reason.contains("ahead of our clock"))
        guard case .sealed = try bob.reRoot(to: alice, now: ahead + WireProtocol.maxFutureSkewMilliseconds + 1) else {
            Issue.record("past the skew, the re-root goes")
            return
        }
    }

    @Test func aDowngradeRefusalsEvidenceFollowsTheEraOurInitAndThePin() throws {
        let (alice, bob) = (try Side(), try Side())
        let peer = bob.identity.nodeId
        #expect(alice.sessions.downgradeEvidence(from: peer, sentAt: Self.now, pinnedAt: Self.now, now: Self.now) == .resets)
        _ = try alice.seal("hello", to: bob)
        let skew = WireProtocol.maxFutureSkewMilliseconds
        // Our own classical init pending, the race branch: a frame signed before the pin less the skew is the peer's past.
        #expect(alice.sessions.downgradeEvidence(from: peer, sentAt: Self.now - skew - 1, pinnedAt: Self.now, now: Self.now) != .resets)
        #expect(alice.sessions.downgradeEvidence(from: peer, sentAt: Self.now - skew, pinnedAt: Self.now, now: Self.now) == .resets)
        // Our own post-quantum init: the peer adopts it, and no reset goes on top.
        alice.ready(toward: bob)
        _ = try sealedReset(try alice.reset(to: bob, now: Self.now + 120_000))
        #expect(
            alice.sessions.downgradeEvidence(from: peer, sentAt: Self.now + 120_000, pinnedAt: Self.now, now: Self.now + 120_000)
                == .meetsOwnInit)
        // Once bob confirms it, the gate no longer holds (revision 30): past our floor, a refusal resets.
        let onNewRoot = try alice.seal("on the new root", to: bob, now: Self.now + 120_001)
        #expect(try bob.open(onNewRoot, from: alice, now: Self.now + 120_001) != nil)
        #expect(try alice.open(try bob.seal("confirmed", to: alice, now: Self.now + 120_002), from: bob, now: Self.now + 120_002) != nil)
        #expect(alice.session(with: bob)?.confirmed == true)
        let later = Self.now + 120_000 + RatchetResetPolicy.resetMilliseconds
        #expect(alice.sessions.downgradeEvidence(from: peer, sentAt: later, pinnedAt: Self.now, now: later) == .resets)
    }

    /// A frame the peer sealed on the old root before our re-root lands still opens (the `pqxdh` contract, §9, revision 15;
    /// Android's `aFrameSealedOnTheOldRootBeforeTheReRootLandsStillOpens`): the re-root numbers its epochs after the old
    /// era's, so no old epoch key is overwritten, and keeps its receive chains, unlike a reset, which restarts at 1 and purges.
    @Test func aFrameSealedOnTheOldRootBeforeTheReRootLandsStillOpens() throws {
        let (alice, bob) = (try Side(), try Side())
        #expect(try bob.open(try alice.seal("hello", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        let before = try #require(alice.session(with: bob))
        // Bob's reply on the old root, against alice's epoch 1, with no init, still on its way.
        let late = try bob.seal("sealed before the re-root landed", to: alice, now: Self.now + 1000)
        #expect(late.ratchet?.pe == 1 && late.ratchet?.initial == nil)
        alice.ready(toward: bob)
        guard case .sealed(let reRoot, _) = try alice.reRoot(to: bob, now: Self.now + 120_000) else {
            Issue.record("the re-root goes")
            return
        }
        #expect(reRoot.ratchet?.se == before.sendEpoch + 1, "numbered after the old era")
        #expect(try alice.open(late, from: bob, now: Self.now + 120_001) == Array("sealed before the re-root landed".utf8))
        // And the re-root still lands at bob.
        #expect(try bob.open(reRoot, from: alice, now: Self.now + 120_001) == RatchetSessions.pqRootPlaintext)
    }

    /// The same for a reset toward a post-quantum peer (revision 22, F1): bob, who has locked alice in the field, refuses her
    /// classical reset and keeps sealing on the old root against her epoch 1, so the reset numbers past it and keeps her
    /// receive chains, and bob's frame still opens.
    @Test func aFrameSealedOnTheOldRootBeforeAResetTowardAPostQuantumPeerLandsStillOpens() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.sessions.pqPeer = { _ in true }
        #expect(try bob.open(try alice.seal("hello", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        let before = try #require(alice.session(with: bob))
        let late = try bob.seal("sealed before the reset landed", to: alice, now: Self.now + 1000)
        #expect(late.ratchet?.pe == 1 && late.ratchet?.initial == nil)
        let reset = try sealedReset(try alice.reset(to: bob, now: Self.now + 120_000, cause: .unreadable))
        #expect(reset.reRooted && reset.envelope.version == EncEnvelope.Version.ratchet, "classical: alice is not ready")
        #expect(reset.envelope.ratchet?.se == before.sendEpoch + 1, "numbered after the old era")
        #expect(try alice.open(late, from: bob, now: Self.now + 120_001) == Array("sealed before the reset landed".utf8))
    }

    /// A re-root over our own unanswered reset numbers past every local epoch still held, the drained root's included
    /// (revision 18): a frame bob sealed on the older root at our epoch 2 still opens, and the re-root carries the reset's
    /// `CTL_SESSION_RESET`, so bob runs his reset arm.
    @Test func aReRootOverOurOwnUnansweredResetKeepsTheOlderRootsEpochs() throws {
        let (alice, bob) = (try Side(), try Side())
        #expect(try bob.open(try alice.seal("one", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        #expect(try bob.open(try alice.seal("two", to: bob, now: Self.now + 10), from: alice, now: Self.now + 10) != nil)
        let late = try bob.seal("on the older root, at epoch 2", to: alice, now: Self.now + 20)
        #expect(late.ratchet?.pe == 2)
        _ = try sealedReset(try alice.reset(to: bob, now: Self.now + 120_000))
        #expect(alice.session(with: bob)?.sendEpoch == 1, "the reset restarted at 1")
        alice.ready(toward: bob)
        guard case .sealed(let reRoot, _) = try alice.reRoot(to: bob, now: Self.now + 240_000) else {
            Issue.record("the re-root goes")
            return
        }
        #expect(reRoot.ratchet?.se == 3, "past the older root's epoch 2")
        #expect(try alice.open(late, from: bob, now: Self.now + 240_001) == Array("on the older root, at epoch 2".utf8))
        #expect(try bob.open(reRoot, from: alice, now: Self.now + 240_001) == RatchetSessions.resetPlaintext, "the reset's ask")
    }
}
