import KnitStore
import KnitSync
import KnitWire

@testable import KnitMesh

/// A peer store over memory whose row and post-quantum reads can fail, as a database that cannot read its file fails them:
/// a failing read fails the open unit and answers the SQL store's fallback (no row, ``PostQuantumRead/unreadable``, no pin
/// held). Everything else goes to the store it wraps, which the unit checkpoints.
final class RefusingPeerStore: PeerStore, @unchecked Sendable {
    let held: any PeerStore
    let transactor: any StoreTransactor
    private let state = Lock(Flags())

    private struct Flags {
        var peerReads = false
        var postQuantumReads = false
        var unreadableLocks = false
        var pins = false
    }

    init(_ held: any PeerStore, transactor: any StoreTransactor) {
        self.held = held
        self.transactor = transactor
    }

    /// Whether a row read fails, inside a unit or out.
    var failsPeerReads: Bool {
        get { state.withLock { $0.peerReads } }
        set { state.withLock { $0.peerReads = newValue } }
    }

    /// Whether a post-quantum read fails: a row's columns, or whether any pin is held.
    var failsPostQuantumReads: Bool {
        get { state.withLock { $0.postQuantumReads } }
        set { state.withLock { $0.postQuantumReads = newValue } }
    }

    /// Whether a row's post-quantum columns answer ``PostQuantumRead/unreadable`` without failing the unit, as a store that
    /// reads a row it cannot decode might.
    var answersUnreadableLocks: Bool {
        get { state.withLock { $0.unreadableLocks } }
        set { state.withLock { $0.unreadableLocks = newValue } }
    }

    /// Whether a pin's write fails, failing the unit it runs in.
    var failsPins: Bool {
        get { state.withLock { $0.pins } }
        set { state.withLock { $0.pins = newValue } }
    }

    private func fail() {
        (transactor as? MemoryTransactor)?.failCurrentUnit()
    }

    func peer(_ nodeId: NodeId) -> PeerRecord? {
        guard !failsPeerReads else {
            fail()
            return nil
        }
        return held.peer(nodeId)
    }

    func postQuantum(of nodeId: NodeId) -> PostQuantumRead {
        guard !failsPostQuantumReads else {
            fail()
            return .unreadable
        }
        return answersUnreadableLocks ? .unreadable : held.postQuantum(of: nodeId)
    }

    func holdsPostQuantumPin() -> Bool {
        guard !failsPostQuantumReads else {
            fail()
            return false
        }
        return held.holdsPostQuantumPin()
    }

    func upsert(_ peer: PeerRecord) { held.upsert(peer) }
    func verifiedNodeIds() -> Set<NodeId> { held.verifiedNodeIds() }
    func allPeers() -> [PeerRecord] { held.allPeers() }
    func recordProfileFrame(_ frame: WireEnvelope, of nodeId: NodeId, sentAt: Int64) {
        held.recordProfileFrame(frame, of: nodeId, sentAt: sentAt)
    }
    func profileFrame(of nodeId: NodeId) -> WireEnvelope? { held.profileFrame(of: nodeId) }
    func deleteProfileFrames(longerThan maxSignedBytes: Int) -> Int { held.deleteProfileFrames(longerThan: maxSignedBytes) }
    func markSeen(_ stamps: [NodeId: Int64], gate: Int64) -> Set<NodeId>? { held.markSeen(stamps, gate: gate) }
    func lastSeenStamps() -> [NodeId: Int64] { held.lastSeenStamps() }
    func notePostQuantumProfile(_ nodeId: NodeId, pqv: Int64) { held.notePostQuantumProfile(nodeId, pqv: pqv) }
    func pinPostQuantum(_ nodeId: NodeId, identityKey: [UInt8], kem: PeerKemPrekey, version: Int64, at: Int64) -> PqPinOutcome {
        guard !failsPins else {
            fail()
            return .failed
        }
        return held.pinPostQuantum(nodeId, identityKey: identityKey, kem: kem, version: version, at: at)
    }
    func pqKeysFrame(of nodeId: NodeId) -> StoredPqKeysFrame? { held.pqKeysFrame(of: nodeId) }
    func keepPqKeysFrame(_ frame: WireEnvelope, of nodeId: NodeId, version: Int64, storedAt: Int64) -> Bool {
        held.keepPqKeysFrame(frame, of: nodeId, version: version, storedAt: storedAt)
    }
    func pqKeysFrameEntries() -> [PqKeysFrameEntry] { held.pqKeysFrameEntries() }
    func deletePqKeysFrames(of nodeIds: [NodeId]) { held.deletePqKeysFrames(of: nodeIds) }
}

extension MeshStores {
    /// Stores in memory around a ``RefusingPeerStore``, wired to fail the unit its reads run in.
    static func refusingPeers() -> (stores: Self, peers: RefusingPeerStore) {
        let base = Self.inMemory()
        let peers = RefusingPeerStore(base.peers, transactor: base.transactor)
        return (base.replacing(peers: peers), peers)
    }
}
