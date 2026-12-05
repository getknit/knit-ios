import KnitStore
import KnitSync
import KnitWire

@testable import KnitMesh

/// A peer store over memory whose row and post-quantum reads can fail, as a database that cannot read its file fails them:
/// a failing read fails the open unit and answers the SQL store's fallback (no row, ``PostQuantumRead/unreadable``, no pin
/// held). Its pins, kept frames and row writes can be told to fail, or a pin to answer as a race would. Everything else goes
/// to the store it wraps, which the unit checkpoints.
final class RefusingPeerStore: PeerStore, @unchecked Sendable {
    let held: any PeerStore
    let transactor: any StoreTransactor
    private let state = Lock(Flags())

    private struct Flags {
        var peerReads = false
        var postQuantumReads = false
        var unreadableLocks = false
        var pins = false
        var pinOutcome: PqPinOutcome?
        var frameKeeps: FrameKeep = .held
        var upserts = false
        var postQuantumReadsLeft: Int?
        var spoiledReadsFail = false
        var verifiedReadsLeft: Int?
    }

    /// What a kept `pqkeys` frame's write does.
    enum FrameKeep {
        /// Goes to the store wrapped.
        case held
        /// Answers `false`, the unit left standing, as a version the store already holds does.
        case refused
        /// Fails the unit it runs in.
        case failed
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

    /// What a pin answers in place of the store's own, writing nothing and leaving the unit standing: what a frame that
    /// raced another past the engine's read meets, or `nil` for the store's answer.
    var pinOutcome: PqPinOutcome? {
        get { state.withLock { $0.pinOutcome } }
        set { state.withLock { $0.pinOutcome = newValue } }
    }

    /// What a kept `pqkeys` frame's write does.
    var frameKeeps: FrameKeep {
        get { state.withLock { $0.frameKeeps } }
        set { state.withLock { $0.frameKeeps = newValue } }
    }

    /// Whether a row's write fails, failing the unit it runs in.
    var failsUpserts: Bool {
        get { state.withLock { $0.upserts } }
        set { state.withLock { $0.upserts = newValue } }
    }

    /// Lets the next `reads` post-quantum reads through and spoils the one after them alone: it fails its unit when `failing`,
    /// else answers ``PostQuantumRead/unreadable`` with the unit left standing. For one read deep in a path whose other reads
    /// must succeed.
    func spoilPostQuantumReads(after reads: Int, failing: Bool) {
        state.withLock { flags in
            flags.postQuantumReadsLeft = reads
            flags.spoiledReadsFail = failing
        }
    }

    /// Lets the next `reads` reads of the verified peers through and fails the unit of the one after them alone.
    func failVerifiedReads(after reads: Int) {
        state.withLock { $0.verifiedReadsLeft = reads }
    }

    /// How the next post-quantum read goes under ``spoilPostQuantumReads(after:failing:)``: whether it is spoiled, and
    /// whether a spoiled one fails its unit.
    private func spoiledPostQuantumRead() -> (spoiled: Bool, failing: Bool) {
        state.withLock { flags in
            guard let left = flags.postQuantumReadsLeft else {
                return (false, false)
            }
            flags.postQuantumReadsLeft = left == 0 ? nil : left - 1
            return (left == 0, flags.spoiledReadsFail)
        }
    }

    /// Whether the next read of the verified peers fails, under ``failVerifiedReads(after:)``.
    private func failsVerifiedRead() -> Bool {
        state.withLock { flags in
            guard let left = flags.verifiedReadsLeft else {
                return false
            }
            flags.verifiedReadsLeft = left == 0 ? nil : left - 1
            return left == 0
        }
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
        let spoiled = spoiledPostQuantumRead()
        if spoiled.spoiled {
            if spoiled.failing {
                fail()
            }
            return .unreadable
        }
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

    func upsert(_ peer: PeerRecord) {
        guard !failsUpserts else {
            fail()
            return
        }
        held.upsert(peer)
    }
    func upsertUnlocked(_ peer: PeerRecord) {
        guard !failsUpserts else {
            fail()
            return
        }
        held.upsertUnlocked(peer)
    }
    func verifiedNodeIds() -> Set<NodeId> {
        guard !failsVerifiedRead() else {
            fail()
            return []
        }
        return held.verifiedNodeIds()
    }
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
        if let pinOutcome {
            return pinOutcome
        }
        return held.pinPostQuantum(nodeId, identityKey: identityKey, kem: kem, version: version, at: at)
    }
    func pqKeysFrame(of nodeId: NodeId) -> StoredPqKeysFrame? { held.pqKeysFrame(of: nodeId) }
    func keepPqKeysFrame(_ frame: WireEnvelope, of nodeId: NodeId, version: Int64, storedAt: Int64) -> Bool {
        switch frameKeeps {
        case .held:
            return held.keepPqKeysFrame(frame, of: nodeId, version: version, storedAt: storedAt)
        case .refused:
            return false
        case .failed:
            fail()
            return false
        }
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
