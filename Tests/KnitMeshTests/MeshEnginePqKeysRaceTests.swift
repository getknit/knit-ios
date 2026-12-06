import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A `pqkeys` frame whose write meets a store that moved since the engine's read (the `pqxdh` contract, §4; ADR
/// 2026-12.w2fp): a pin that lost a race moves nothing, an off build's keep that the pool refuses or whose unit fails, the
/// pool's ranking of every kind of sender once it is over its cap, a profile whose row cannot be written, and the bounds
/// on the churn limit's and an off build's memory.
@Suite struct MeshEnginePqKeysRaceTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)

    /// The `n`th of many distinct node ids.
    private func nodeId(_ n: Int) -> NodeId {
        guard let id = NodeId(bytes: [0xCE, UInt8(n >> 8), UInt8(n & 0xFF)] + Array(repeating: 0, count: 13)) else {
            fatalError("any 16 bytes are a node id")
        }
        return id
    }

    /// The store answers a pin with what a frame that raced another past the read meets: nothing is pinned or kept, and
    /// only another key pinned is counted as refused.
    @Test(arguments: [PqPinOutcome.keyDiffers, .stale, .absent, .failed])
    func aPinThatLostARaceMovesNothing(outcome: PqPinOutcome) throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        peers.pinOutcome = outcome
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("raced"), sentAt: now), from: bob)
        let counts = alices.engine.postQuantumCounts
        #expect(counts.pqKeysChecked == 1 && counts.pqKeysPinned == 0)
        #expect(counts.pqPinRefused == (outcome == .keyDiffers ? 1 : 0))
        #expect(alices.postQuantum(of: bob)?.identityKey == nil && stores.peers.pqKeysFrame(of: bob.nodeId) == nil)
    }

    /// An off build's keep the pool refuses keeps nothing and notes no watermark; one whose unit fails hands its churn
    /// admission back, so the next copy is checked at once and kept.
    @Test func anOffBuildsKeepRefusedOrFailedKeepsNothing() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try EngineFixture.postQuantum(
            alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), configuration: MeshConfiguration(ratchet: true))
        try alices.pin(bob)
        let now = alices.clock.wallMilliseconds()
        peers.frameKeeps = .refused
        alices.deliver(try bob.pqKeys(version: now - 2, id: frameIdOf("refused"), sentAt: now), from: bob)
        #expect(stores.peers.pqKeysFrame(of: bob.nodeId) == nil)
        #expect(alices.engine.postQuantumState.unpinnedVersions.highest(of: bob.nodeId) == 0, "no watermark noted")
        alices.clock.advance(PqKeysChurn.limitMilliseconds)
        peers.frameKeeps = .failed
        alices.deliver(try bob.pqKeys(version: now - 1, id: frameIdOf("failed"), sentAt: now), from: bob)
        #expect(stores.peers.pqKeysFrame(of: bob.nodeId) == nil)
        peers.frameKeeps = .held
        alices.deliver(try bob.pqKeys(version: now - 1, id: frameIdOf("again"), sentAt: now), from: bob)
        #expect(stores.peers.pqKeysFrame(of: bob.nodeId)?.version == now - 1)
        #expect(alices.engine.postQuantumCounts.pqKeysChecked == 3 && alices.engine.postQuantumCounts.pqKeysChurnRefused == 0)
    }

    /// Over the pool's cap, the ranking reads every kind of sender: a blocked one is a stranger and goes first, an accepted
    /// one is a direct contact and outside the pool, and an accepted group's co-member is in the roster tier (revision 39),
    /// outside it too.
    @Test func thePoolRanksBlockedAcceptedAndCoMembersApart() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        let blocked = nodeId(1)
        let accepted = nodeId(2)
        let member = nodeId(3)
        let strangers = (10..<37).map(nodeId)
        alices.stores.blocks.block(blocked, deviceTag: nil)
        alices.stores.conversations.accept(accepted.string)
        alices.stores.groups.save(
            GroupRecord(id: "g-pool", createdBy: member.string, createdAt: 1, roster: [GroupMember(nodeId: member.string)]))
        alices.stores.conversations.accept("g-pool")
        for (index, sender) in ([blocked, accepted, member] + strangers).enumerated() {
            let filler = WireEnvelope(relay: false, sig: fixtureBytes(64, seed: index), signed: fixtureBytes(9000, seed: index + 100))
            #expect(alices.stores.peers.keepPqKeysFrame(filler, of: sender, version: 1, storedAt: Int64(index + 1)))
        }
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("over"), sentAt: now), from: bob)
        let held = Set(alices.stores.peers.pqKeysFrameEntries().map(\.nodeId))
        #expect(!held.contains(blocked), "the blocked sender, oldest of the strangers, went first")
        #expect(held.isSuperset(of: [accepted, member, bob.nodeId]) && held.isSuperset(of: strangers))
    }

    /// A profile whose row the store refuses writes nothing, and nothing follows it.
    @Test func aProfileWhoseRowCannotBeWrittenLeavesNoRow() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        peers.failsUpserts = true
        try alices.pin(bob)
        #expect(stores.peers.peer(bob.nodeId) == nil)
        peers.failsUpserts = false
        alices.clock.advance(1000)
        try alices.pin(bob)
        #expect(stores.peers.peer(bob.nodeId) != nil, "the next publish writes it")
    }

    /// The lock over no row held is the row given, and bits neither row carries read as none.
    @Test func theLockOverNoRowIsTheRowGiven() {
        let record = PeerRecord(nodeId: bob.nodeId, name: "Bob", status: "", publicKey: bob.keys.bundle.encoded, updatedAt: 5)
        #expect(MeshEngine.keepingLock(record, over: nil) == record)
        let kept = MeshEngine.keepingLock(record, over: record)
        #expect(kept.capabilities == 0 && kept.prekey == nil)
    }

    /// The churn limit refuses its newest sender again inside the interval once past its bound. The eviction of the oldest
    /// is exercised for coverage but not observable through `admits()`: refilling the bucket for that many admissions
    /// outlasts the interval.
    @Test func theChurnLimitKeepsItsNewestSenders() {
        var churn = PqKeysChurn()
        var now: Int64 = 0
        for n in 0...PqKeysChurn.maxSenders {
            let admitted = churn.admits(nodeId(n), now: now)
            #expect(admitted)
            now += PqKeysChurn.refillMilliseconds
        }
        let again = churn.admits(nodeId(PqKeysChurn.maxSenders), now: now)
        #expect(!again, "the newest is still inside its interval")
    }

    /// An off build's watermarks keep the newest 1,024 senders, the lowest version going first.
    @Test func theWatermarksForgetTheLowestPastTheirBound() {
        var marks = PqKeysWatermarks()
        for n in 0...PqKeysWatermarks.maxSenders {
            marks.note(nodeId(n), version: Int64(n + 1))
        }
        #expect(marks.highest(of: nodeId(0)) == 0, "the lowest went")
        #expect(marks.highest(of: nodeId(1)) == 2 && marks.highest(of: nodeId(PqKeysWatermarks.maxSenders)) == 1025)
    }
}
