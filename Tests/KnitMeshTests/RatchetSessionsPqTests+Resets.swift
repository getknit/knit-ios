import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// A reset toward a post-quantum peer keeps the re-root's bookkeeping (the `pqxdh` contract, §9, revision 22, F1): whatever
/// its cause, it numbers its send epochs past every local epoch still held and keeps our receive state, so a frame the peer
/// sealed on the old root, against our old epoch, still opens. A reset toward a classical peer restarts at 1 and purges, as
/// knit-next ADR 027 has it.
extension RatchetSessionsPqTests {
    /// A peer whose profile carried `CAP_PQ` and one whose ML-DSA key is pinned read alike here: the session layer's one read.
    @Test(arguments: [RatchetResetPolicy.Cause.onDemand, .unreadable])
    func aResetTowardAPostQuantumPeerNumbersPastAndKeepsReceiveState(cause: RatchetResetPolicy.Cause) throws {
        let (alice, bob) = (try Side(), try Side())
        alice.sessions.pqPeer = { $0 == bob.identity.nodeId }
        #expect(try bob.open(try alice.seal("one", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        #expect(try bob.open(try alice.seal("two", to: bob, now: Self.now + 10), from: alice, now: Self.now + 10) != nil)
        // Bob, who refuses our reset in the field, keeps sealing on the old root against our epoch 2.
        let late = try bob.seal("on the old root, at epoch 2", to: alice, now: Self.now + 20)
        #expect(late.ratchet?.pe == 2)
        let receiving = alice.store.records(of: bob.identity.nodeId).recvEpochs
        #expect(!receiving.isEmpty)
        let reset = try sealedReset(try alice.reset(to: bob, now: Self.now + 120_000, cause: cause))
        #expect(reset.reRooted)
        #expect(reset.envelope.ratchet?.se == 3, "numbered past the held epochs 1 and 2, never restarted at 1")
        #expect(alice.store.records(of: bob.identity.nodeId).recvEpochs == receiving, "our receive state stays")
        #expect(try alice.open(late, from: bob, now: Self.now + 120_001) == Array("on the old root, at epoch 2".utf8))
        // And the reset still lands at bob, who is not locked here.
        #expect(try bob.open(reset.envelope, from: alice, now: Self.now + 120_001) == RatchetSessions.resetPlaintext)
    }

    /// Toward a classical peer, nothing moves: the reset restarts at 1 and purges our receive state (knit-next ADR 027).
    @Test func aResetTowardAClassicalPeerStillRestartsAtOneAndPurges() throws {
        let (alice, bob) = (try Side(), try Side())
        #expect(try bob.open(try alice.seal("one", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        #expect(try bob.open(try alice.seal("two", to: bob, now: Self.now + 10), from: alice, now: Self.now + 10) != nil)
        #expect(alice.store.records(of: bob.identity.nodeId).recvEpochs.isEmpty == false)
        let reset = try sealedReset(try alice.reset(to: bob, now: Self.now + 120_000))
        #expect(reset.reRooted)
        #expect(reset.envelope.ratchet?.se == 1)
        #expect(alice.store.records(of: bob.identity.nodeId).recvEpochs.isEmpty == true, "purged with the era we leave")
    }

    /// While the re-root's previous root drains, the sweep retires none of our old epochs as acked past (the `pqxdh` contract,
    /// §9, revisions 22 and 25, F3): bob's frame sealed against our epoch 1 days ago, still in custody, opens two hours after
    /// the re-root, its chain long swept. Once the drain is over, the epoch goes.
    @Test func aQuietPairsOldEpochOutlivesTheAckWhileTheReRootDrains() throws {
        let (alice, bob) = (try Side(), try Side())
        let day: Int64 = 86_400_000
        #expect(try bob.open(try alice.seal("m1", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("r1", to: alice), from: bob) != nil)
        let late = try bob.seal("late, against epoch 1", to: alice)
        #expect(late.ratchet?.pe == 1)
        for round in 2...4 {
            #expect(try bob.open(try alice.seal("m\(round)", to: bob), from: alice) != nil)
            #expect(try alice.open(try bob.seal("r\(round)", to: alice), from: bob) != nil)
        }
        #expect(alice.store.records(of: bob.identity.nodeId).localEpochs.count >= 4)
        let reRooted = Self.now + 3 * day
        alice.ready(toward: bob)
        guard case .sealed(let reRoot, _) = try alice.reRoot(to: bob, now: reRooted) else {
            Issue.record("the re-root goes")
            return
        }
        #expect(try bob.open(reRoot, from: alice, now: reRooted + 1) != nil)
        #expect(try alice.open(try bob.seal("on the new root", to: alice, now: reRooted + 2), from: bob, now: reRooted + 2) != nil)
        let acked = alice.store.records(of: bob.identity.nodeId).session?.highestPeAcked ?? 0
        #expect(acked > 2, "bob is past our old epochs")
        alice.store.sweep(now: reRooted + 2 * 3_600_000)
        #expect(alice.store.records(of: bob.identity.nodeId).localEpochs.contains { $0.epoch == 1 }, "held while the drain runs")
        let opened = try alice.open(late, from: bob, now: reRooted + 2 * 3_600_000)
        #expect(opened == Array("late, against epoch 1".utf8))
        alice.store.sweep(now: reRooted + 2 * day + 1)
        #expect(!alice.store.records(of: bob.identity.nodeId).localEpochs.contains { $0.epoch == 1 }, "the drain over")
    }
}
