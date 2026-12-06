import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// `pqkeys` wants, answers and the spool's wrapper at their edges (the `pqxdh` contract, §5; ADR 2026-12.w2fp, phase 2b):
/// the heal reads the groups we hold and raises nothing when its read fails, a full table refuses, an ask whose read fails
/// or that has nobody to go to sends nothing and keeps the want, a `pq` list naming no node id or a frame we lack is
/// answered with nothing, a wrapper the store refuses rides no round, and the scope table's post-quantum read falls back.
@Suite struct MeshEnginePqWantEdgeTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)

    /// The `n`th of many distinct node ids.
    private func nodeId(_ n: Int) -> NodeId {
        guard let id = NodeId(bytes: [0xCF, UInt8(n >> 8), UInt8(n & 0xFF)] + Array(repeating: 0, count: 13)) else {
            fatalError("any 16 bytes are a node id")
        }
        return id
    }

    /// Alice with post-quantum on over `stores`, and Bob pinned from a profile carrying `CAP_PQ` and a `pqv` she holds no
    /// frame for, accepted: a peer she wants the frame of.
    private func wanting(_ stores: MeshStores = .inMemory()) throws -> EngineFixture {
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let now = alices.clock.wallMilliseconds()
        alices.stores.conversations.accept(bob.nodeId.string)
        alices.deliver(try bob.profile(publishedAt: now, capabilities: Capabilities.pq.rawValue, pqv: now), from: bob)
        return alices
    }

    @Test func theHealReadsTheGroupsWeHold() throws {
        let alices = try wanting()
        alices.engine.keyExchange.pqWants = PqKeyWants()
        alices.stores.groups.save(
            GroupRecord(
                id: "g-held",
                createdBy: carol.nodeId.string,
                createdAt: 1,
                roster: [GroupMember(nodeId: carol.nodeId.string), GroupMember(nodeId: "not a node id")]))
        alices.engine.wantPqKeysAtHeal()
        #expect(alices.engine.keyExchange.pqWants.peers == [bob.nodeId], "Bob, and not Carol, whose row holds nothing")
    }

    @Test func aHealWhoseReadFailsRaisesNothing() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try wanting(stores)
        alices.engine.keyExchange.pqWants = PqKeyWants()
        peers.failsPostQuantumReads = true
        alices.engine.wantPqKeysAtHeal()
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty)
    }

    @Test func aFullTableRefusesTheWant() throws {
        let alices = try wanting()
        var wants = PqKeyWants()
        for n in 0..<PqKeyWants.maxWants {
            let added = wants.want(nodeId(n), atLeast: 1, reason: .keepSet, now: 0)
            #expect(added == .added)
        }
        alices.engine.keyExchange.pqWants = wants
        alices.engine.wantPqKeys(of: bob.nodeId)
        #expect(!alices.engine.keyExchange.pqWants.peers.contains(bob.nodeId))
        #expect(alices.engine.postQuantumCounts.pqKeysWantsRefused == 1)
    }

    /// An ask's read that fails asks nothing; with nobody linked nothing is asked either, and the want stands for later.
    @Test func anAskWithAFailedReadOrNobodyToAskSendsNothing() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try wanting(stores)
        #expect(alices.engine.keyExchange.pqWants.peers == [bob.nodeId])
        alices.clock.advance(PqKeyWants.graceMilliseconds)
        alices.engine.askDuePqKeys()
        #expect(alices.transport.written(.keyRequest).isEmpty && alices.engine.keyExchange.pqWants.peers == [bob.nodeId])
        alices.transport.neighbors.append(Neighbor(nodeId: carol.nodeId, capabilities: .local))
        peers.failsPostQuantumReads = true
        alices.engine.askDuePqKeys()
        #expect(alices.transport.written(.keyRequest).isEmpty && alices.engine.postQuantumCounts.pqKeysAsked == 0)
    }

    /// A `pq` list naming no node id, or the same one twice, looks up each node id once; one naming us while we keep no frame
    /// is answered with nothing.
    @Test func aPqListWeCannotAnswerServesNothing() throws {
        let alices = try EngineFixture.ratcheting(alice)
        alices.link(bob)
        alices.transport.clear()
        alices.engine.servePqKeys([PqWant(nodeId: "not a node id", version: 1)], to: bob.nodeId)
        let twice = [PqWant(nodeId: alice.nodeId.string, version: 1), PqWant(nodeId: alice.nodeId.string, version: 2)]
        #expect(KeyExchange.pqWanted(twice).map(\.version) == [1], "the first version named for it")
        alices.engine.servePqKeys(twice, to: bob.nodeId)
        #expect(alices.transport.written.isEmpty && alices.engine.postQuantumCounts.pqKeysServed == 0)
    }

    /// A wrapper the store refuses to keep never rides a round: a wrapper that rides is one a retry can push again.
    @Test func aWrapperTheStoreRefusesRidesNoRound() throws {
        let (stores, _) = MeshStores.refusingOwnProfile()
        let node = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        #expect(try node.ownPqKeys().envelope.type == .pqkeys)
        #expect(node.engine.spoolPqKeysWrapper(now: node.clock.wallMilliseconds()) == nil)
        #expect(stores.ownProfile.keptPqKeysWrapper() == .absent)
    }

    /// The scope table's `CAP_PQ` read: no sessions read means no post-quantum peers.
    @Test func aSessionListThatFailsReadsNoPqPeers() throws {
        let failable = FailableStores()
        let node = try EngineFixture.postQuantum(alice, stores: failable.stores, keychain: KeptSecretStore(alice.keys.storedForm))
        failable.ratchet.failsSessionList = true
        let inputs = node.engine.spoolTableInputs(now: node.clock.wallMilliseconds())
        #expect(inputs.dmScopes == nil && inputs.pqPeers?.isEmpty == true)
    }

    /// A DM scope's peer whose post-quantum columns read as unreadable is no `CAP_PQ` peer: our frame never rides toward it.
    @Test func aScopePeerWhoseColumnsAreUnreadableIsNoPqPeer() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let lab = try SpoolPqKeysLabTests.greeted(aliceStores: stores)
        let now = lab[0].clock.wallMilliseconds()
        #expect(lab[0].engine.spoolTableInputs(now: now).pqPeers == [bob.nodeId])
        peers.answersUnreadableLocks = true
        let inputs = lab[0].engine.spoolTableInputs(now: now)
        #expect(inputs.dmScopes?.map(\.peerId) == [bob.nodeId] && inputs.pqPeers?.isEmpty == true)
    }

    /// Holders the caller names twice sort by the spread, then by id, and the plan stays one ask per pass.
    @Test func aHolderNamedTwiceIsAskedOnce() {
        var wants = PqKeyWants()
        let author = nodeId(500)
        let holder = nodeId(501)
        let added = wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        #expect(added == .added)
        let asks = wants.plan(
            me: nodeId(0), linked: [], kept: [holder, holder], others: [], keepSet: [author], now: PqKeyWants.graceMilliseconds)
        #expect(asks == [holder: [PqWant(nodeId: author.string, version: 3)]])
    }

    /// A want remembers the newest ``PqKeyWants/maxAskedHolders`` holders it asked, so with more holders than that the one
    /// asked first is asked again before the last of them.
    @Test func aWantRemembersOnlyItsNewestHoldersAsked() {
        var wants = PqKeyWants()
        let author = nodeId(500)
        let holders = (0...PqKeyWants.maxAskedHolders + 1).map { nodeId(600 + $0) }
        let added = wants.want(author, atLeast: 3, reason: .keepSet, now: 0)
        #expect(added == .added)
        var now = PqKeyWants.graceMilliseconds
        var asked: [NodeId] = []
        for _ in 0...PqKeyWants.maxAskedHolders + 1 {
            wants.want(author, atLeast: 3, reason: .keepSet, now: now)
            let asks = wants.plan(me: nodeId(0), linked: [], kept: [], others: holders, keepSet: [author], now: now)
            asked += asks.keys
            now += PqKeyWants.maxCooldownMilliseconds
        }
        #expect(asked.count == PqKeyWants.maxAskedHolders + 2)
        #expect(Set(asked.prefix(PqKeyWants.maxAskedHolders + 1)).count == PqKeyWants.maxAskedHolders + 1, "each once")
        #expect(asked.last == asked.first, "the first asked, forgotten, comes round before the last holder")
    }
}
