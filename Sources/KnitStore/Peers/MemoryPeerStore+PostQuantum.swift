import KnitSync
public import KnitWire

/// What ``MemoryPeerStore`` holds of its peers' post-quantum keys, apart from the rows its upsert writes whole, as
/// `SQLPeerStore` keeps them in columns no upsert names and a table of its own.
internal struct PostQuantumState: Sendable {
    /// One kept `pqkeys` frame.
    struct KeptFrame: Sendable {
        let frame: WireEnvelope
        let version: Int64
        let storedAt: Int64
    }

    /// Each peer's post-quantum columns, for a peer whose row holds any.
    var rows: [NodeId: PeerPostQuantum] = [:]
    /// The `pqkeys` frames kept to serve.
    var frames: [NodeId: KeptFrame] = [:]
}

extension MemoryPeerStore {
    /// ``PeerStore/postQuantum(of:)``: the row held, never unreadable.
    public func postQuantum(of nodeId: NodeId) -> PostQuantumRead {
        guard peer(nodeId) != nil else {
            return .absent
        }
        return .row(postQuantum.withLock { $0.rows[nodeId] } ?? .nothingHeld)
    }

    /// ``PeerStore/holdsPostQuantumPin()``.
    public func holdsPostQuantumPin() -> Bool {
        postQuantum.withLock { $0.rows.values.contains(where: \.isPinned) }
    }

    /// ``PeerStore/notePostQuantumProfile(_:pqv:)``.
    public func notePostQuantumProfile(_ nodeId: NodeId, pqv: Int64) {
        guard peer(nodeId) != nil else {
            return
        }
        postQuantum.withLock { state in
            var row = state.rows[nodeId] ?? .nothingHeld
            row.capable = true
            row.pqv = max(row.pqv, pqv)
            state.rows[nodeId] = row
        }
    }

    /// ``PeerStore/pinPostQuantum(_:identityKey:kem:version:at:)``: never ``PqPinOutcome/failed``.
    public func pinPostQuantum(_ nodeId: NodeId, identityKey: [UInt8], kem: PeerKemPrekey, version: Int64, at: Int64) -> PqPinOutcome {
        guard peer(nodeId) != nil else {
            return .absent
        }
        return postQuantum.withLock { state in
            var row = state.rows[nodeId] ?? .nothingHeld
            if let pinned = row.identityKey, pinned != identityKey {
                return .keyDiffers
            }
            guard row.version < version || (row.version == version && row.kem == nil) else {
                return .stale
            }
            let first = row.identityKey == nil
            row.identityKey = row.identityKey ?? identityKey
            row.pinnedAt = row.pinnedAt ?? at
            row.kem = kem
            row.version = version
            state.rows[nodeId] = row
            return first ? .firstPin : .renewed
        }
    }

    /// ``PeerStore/pqKeysFrame(of:)``.
    public func pqKeysFrame(of nodeId: NodeId) -> StoredPqKeysFrame? {
        postQuantum.withLock { $0.frames[nodeId] }.map { StoredPqKeysFrame(frame: $0.frame, version: $0.version) }
    }

    /// ``PeerStore/keepPqKeysFrame(_:of:version:storedAt:)``.
    @discardableResult
    public func keepPqKeysFrame(_ frame: WireEnvelope, of nodeId: NodeId, version: Int64, storedAt: Int64) -> Bool {
        guard frame.signed.count <= PqKeysContent.maxSignedBytes else {
            return false
        }
        return postQuantum.withLock { state in
            if let held = state.frames[nodeId], held.version >= version {
                return false
            }
            let kept = WireEnvelope(relay: false, sig: frame.sig, signed: frame.signed)
            state.frames[nodeId] = PostQuantumState.KeptFrame(frame: kept, version: version, storedAt: storedAt)
            return true
        }
    }

    /// ``PeerStore/pqKeysFrameEntries()``.
    public func pqKeysFrameEntries() -> [PqKeysFrameEntry] {
        postQuantum.withLock { state in
            state.frames.map { nodeId, kept in
                PqKeysFrameEntry(nodeId: nodeId, byteCount: kept.frame.signed.count + kept.frame.sig.count, storedAt: kept.storedAt)
            }
        }
    }

    /// ``PeerStore/deletePqKeysFrames(of:)``.
    public func deletePqKeysFrames(of nodeIds: [NodeId]) {
        postQuantum.withLock { state in
            for nodeId in nodeIds {
                state.frames[nodeId] = nil
            }
        }
    }
}
