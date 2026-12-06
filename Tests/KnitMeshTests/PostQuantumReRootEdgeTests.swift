import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The at-once re-root's own gates past its happy path (the `pqxdh` contract, §9, revisions 7 and 10): a thread with no DM
/// is not active, a read that fails says no, and the heal's settle frees a slot whose session is gone and keeps one whose
/// re-root went untagged. And the session layer's two reads, once their engine is gone.
@Suite struct PostQuantumReRootEdgeTests {
    /// Four peers in node id order: this phone has the smallest, so it re-roots each at once.
    private let peers = (1...4).map { TestPeer(seed: $0) }.sorted { $0.nodeId < $1.nodeId }
    private var me: TestPeer { peers[0] }
    /// More than the responder's skew wait over a classical root (revision 11).
    private static let pastSkew: Int64 = 360_000

    private func fixture(stores: MeshStores = .inMemory()) throws -> EngineFixture {
        try EngineFixture.postQuantum(me, stores: stores, keychain: KeptSecretStore(me.keys.storedForm), seed: 7)
    }

    private func pinKeys(of peer: TestPeer, on fixture: EngineFixture, tag: String) throws {
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try peer.pqKeys(version: now, id: frameIdOf("pqkeys-\(tag)"), sentAt: now), from: peer)
        #expect(fixture.postQuantum(of: peer)?.isPinned == true)
    }

    /// A classical session an unsigned tick opened leaves the thread with no DM in it: accepted and ready, the peer is not
    /// re-rooted at once, since nothing shows the session active. A read that fails says no too.
    @Test func aSessionWithNoDMInItsThreadIsNotReRootedAtOnce() throws {
        let (stores, store) = MeshStores.refusingPeers()
        let fixture = try fixture(stores: stores)
        let android = try AndroidPeer(peers[1])
        try fixture.pin(android)
        let tick = MessageContent(body: "", ctl: MessageContent.Control.receipt, ack: frameIdOf("unknown"))
        let frame = try android.dm(
            tick,
            to: me,
            prekey: try fixture.ourPrekey(),
            id: frameIdOf("tick"),
            sentAt: fixture.clock.wallMilliseconds(),
            v3: true,
            signed: false,
            relay: false
        )
        fixture.deliver(frame, from: android)
        #expect(fixture.engine.ratchet.session(of: android.nodeId)?.pq.postQuantum == false, "the tick's init opened a session")
        fixture.stores.conversations.accept(android.nodeId.string)
        fixture.advance(Self.pastSkew)
        try pinKeys(of: android.peer, on: fixture, tag: "tick")
        #expect(fixture.engine.postQuantumCounts.pqReRootsSent == 0, "no DM in the thread")
        store.failsPostQuantumReads = true
        fixture.engine.reRootAtOnceIfDue(android.nodeId)
        store.failsPostQuantumReads = false
        #expect(fixture.engine.postQuantumCounts.pqReRootsSent == 0, "a read that fails says no")
    }

    /// Two slots reserved before the heal, neither tagged with a root: one toward a peer we hold no session with, which the
    /// settle frees, and one toward a peer whose session is still unconfirmed, which it keeps as still pending.
    @Test func theSettleFreesAGoneSessionsSlotAndKeepsAnUntaggedPendingOne() throws {
        let fixture = try fixture()
        let (bob, carol, dave) = (try AndroidPeer(peers[1]), peers[2], try AndroidPeer(peers[3]))
        try fixture.pin(bob)
        try fixture.pin(dave)
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.dm("hello", to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("bob-hello"), sentAt: now), from: bob)
        fixture.stores.conversations.accept(bob.nodeId.string)
        _ = try #require(fixture.engine.sendDirectMessage("unanswered", to: dave.nodeId))
        #expect(fixture.engine.ratchet.session(of: dave.nodeId)?.confirmed == false)
        let monotonic = fixture.clock.monotonicMilliseconds()
        let reserved = [carol.nodeId, dave.nodeId].map { fixture.engine.postQuantumState.pacer.tryStart($0, now: monotonic) }
        #expect(reserved == [true, true])
        fixture.advance(Self.pastSkew)
        try pinKeys(of: bob.peer, on: fixture, tag: "bob")
        #expect(fixture.engine.postQuantumCounts.pqReRootsSent == 1)
        #expect(fixture.engine.postQuantumState.pacer.inFlightCount == 2, "dave's slot and bob's; carol's freed")
        let again = fixture.engine.postQuantumState.pacer.tryStart(dave.nodeId, now: fixture.clock.monotonicMilliseconds())
        #expect(!again, "dave's kept")
    }

    /// The heal's sweep covers every classical session, confirmed or not, as Android's tick does (`classicalSessionPeers`,
    /// `MeshManager.kt:3055`): our own plain classical init, unanswered, whose at-once re-root the pacer's hourly budget
    /// refused at the pin, is re-rooted by the first heal once the budget is back.
    @Test func theHealsSweepRetriesAnUnconfirmedClassicalSessionThePacerRefused() throws {
        let fixture = try fixture()
        let bob = try AndroidPeer(peers[1])
        try fixture.pin(bob)
        fixture.stores.conversations.accept(bob.nodeId.string)
        _ = try #require(fixture.engine.sendDirectMessage("unanswered", to: bob.nodeId))
        let held = try #require(fixture.engine.ratchet.session(of: bob.nodeId))
        #expect(!held.confirmed && !held.pq.postQuantum, "our own classical init, unanswered")
        // The hour's budget spent on peers we hold no session with, whose slots then free.
        let monotonic = fixture.clock.monotonicMilliseconds()
        for seed in 100..<(100 + PqRootPacer.maxPerHour) {
            let started = fixture.engine.postQuantumState.pacer.tryStart(TestPeer(seed: seed).nodeId, now: monotonic)
            #expect(started)
            fixture.engine.postQuantumState.pacer.settle(now: monotonic) { _, _ in false }
        }
        try pinKeys(of: bob.peer, on: fixture, tag: "bob")
        #expect(fixture.engine.postQuantumCounts.pqReRootsSent == 0, "refused at the pin: no slot")
        fixture.advance(PqRootPacer.hourMilliseconds)
        fixture.engine.heal()
        #expect(fixture.engine.postQuantumCounts.pqReRootsSent == 1, "the sweep re-rooted it")
        #expect(fixture.engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
    }

    /// The session layer reaches its engine weakly: once the engine is gone, its target reads as waiting and its peers as
    /// locked, so nothing classical is decided on a read that did not happen.
    @Test func theSessionLayersReadsOutliveTheirEngineAsWaitingAndLocked() throws {
        let sessions = try Self.orphaned(me)
        let peer = peers[1].nodeId
        #expect(sessions.pqTarget(peer, EngineFixture.start) == .waiting)
        #expect(sessions.pqLocked(peer))
        #expect(sessions.pqPeer(peer), "a reset keeps the old root readable")
    }

    /// The reset's post-quantum peer read (the `pqxdh` contract, §9, revision 22, F1): no row is a classical peer, a pinned
    /// one is post-quantum, and a row the store could not read counts as one, the side that keeps the old root readable.
    @Test func theResetsPostQuantumPeerReadKeepsErasOnAPinOrAnUnreadableRow() throws {
        let fixture = try fixture()
        let peer = peers[1]
        #expect(!fixture.engine.ratchet.pqPeer(peer.nodeId), "nothing held: classical")
        try fixture.pin(try AndroidPeer(peer))
        try pinKeys(of: peer, on: fixture, tag: "pq-peer")
        #expect(fixture.engine.ratchet.pqPeer(peer.nodeId))
        let (stores, refusing) = MeshStores.refusingPeers()
        let unreadable = try self.fixture(stores: stores)
        refusing.answersUnreadableLocks = true
        #expect(unreadable.engine.ratchet.pqPeer(peers[2].nodeId), "unreadable reads as post-quantum")
    }

    /// The session layer of an engine that is gone by the time this answers.
    private static func orphaned(_ me: TestPeer) throws -> RatchetSessions {
        let ring = try PrekeyRing.load(for: me.keys, from: KeptSecretStore(me.keys.storedForm))
        let fixture = EngineFixture(me, configuration: .postQuantumOn, prekeys: ring, started: false)
        return fixture.engine.ratchet
    }
}
