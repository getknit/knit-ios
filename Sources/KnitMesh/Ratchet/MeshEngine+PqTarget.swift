import KnitStore
import KnitWire

/// Where this phone stands toward a peer post-quantum, as the ratchet's seals and opens read it inside their own units (the
/// `pqxdh` contract, §7 and §8): ready, waiting or classical toward a peer, and whether a peer is locked.
extension MeshEngine {
    /// Hands the session layer its two post-quantum reads, each reaching this engine weakly. An engine gone reads as waiting
    /// and locked: nothing classical is decided on a read that did not happen.
    func attachPostQuantumReads() {
        ratchet.pqTarget = { [weak self] peer, now in
            self?.postQuantumTarget(of: peer, now: now) ?? .waiting
        }
        ratchet.pqLocked = { [weak self] peer in
            self?.lockedOrUnreadable(peer) ?? true
        }
        ratchet.pqPeer = { [weak self] peer in
            self?.postQuantumPeerOrUnreadable(peer) ?? true
        }
    }

    /// Whether `peer` is a post-quantum peer as a reset reads it (the `pqxdh` contract, §9, revision 22, F1): its profile has
    /// carried `CAP_PQ`, sticky, or its ML-DSA key is pinned. A row that could not be read counts as one, the side that keeps
    /// the old root readable. Only inside a unit.
    func postQuantumPeerOrUnreadable(_ peer: NodeId) -> Bool {
        switch stores.peers.postQuantum(of: peer) {
        case .row(let quantum):
            quantum.capable || quantum.isPinned
        case .absent:
            false
        case .unreadable:
            true
        }
    }

    /// Where this phone stands toward `peer` at `now` (``PostQuantumTarget``): its post-quantum row and its lock, read in the
    /// caller's unit. Only inside a unit.
    func postQuantumTarget(of peer: NodeId, now: Int64) -> PostQuantumTarget {
        PostQuantumReadiness.target(stores.peers.postQuantum(of: peer), lock: profileLock(of: peer), mode: postQuantum, now: now)
    }

    /// Whether `peer` is locked, a lock that could not be read counting as one (brief 1). Only inside a unit.
    func lockedOrUnreadable(_ peer: NodeId) -> Bool {
        profileLock(of: peer).map { $0 == .locked } ?? true
    }

    /// `peer`'s lock read in a unit of its own, or the caller's when one is open: `nil` when the unit failed or the pin could
    /// not be read.
    func readProfileLock(of peer: NodeId) -> ProfileLock? {
        let read = stores.transactor.atomically { () -> ProfileLock?? in .some(profileLock(of: peer)) }
        switch read {
        case .committed(let lock), .joined(let lock):
            return lock
        case .abandoned, .failed:
            return nil
        }
    }

    /// Whether `peer` is locked or its lock could not be read, in a unit of its own or the caller's: what keeps v1 and a new
    /// classical init away from it (the `pqxdh` contract, §8).
    func readLockedOrUnreadable(_ peer: NodeId) -> Bool {
        readProfileLock(of: peer).map { $0 == .locked } ?? true
    }

    /// ``postQuantumTarget(of:now:)`` read in a unit of its own; waiting when the unit failed.
    func readPostQuantumTarget(of peer: NodeId) -> PostQuantumTarget {
        let now = clock.wallMilliseconds()
        let read = stores.transactor.atomically { () -> PostQuantumTarget? in postQuantumTarget(of: peer, now: now) }
        guard case .committed(let target) = read else {
            return .waiting
        }
        return target
    }
}
