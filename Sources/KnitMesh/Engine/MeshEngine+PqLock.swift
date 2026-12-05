import KnitStore
import KnitWire

/// The downgrade lock's profile half (the `pqxdh` contract, §8; ADR 2026-12.w2fp): once a peer's ML-DSA key is pinned, no
/// profile clears its ratchet bits or its X25519 prekey, reversing FSR §2.1's "a null prekey clears the pin" for a locked
/// peer. The lock is read in every mode, since a pin outlives a switch turned off.
extension MeshEngine {
    /// `sender`'s row and whether it is locked, read in one unit: `nil` when the unit failed or the lock read as unreadable,
    /// so a caller writes nothing,
    /// never a fresh row over a lock it could not see. Logged at that failure.
    func readProfileRow(of sender: NodeId) -> (row: PeerRecord?, locked: Bool)? {
        let read = stores.transactor.atomically { () -> (row: PeerRecord?, quantum: PostQuantumRead)? in
            (stores.peers.peer(sender), stores.peers.postQuantum(of: sender))
        }
        // A lock that cannot be read is never taken for none: the profile writes nothing (ADR 2026-09.nyya; the security
        // review).
        guard case .committed(let held) = read, held.quantum != .unreadable else {
            log.log(.warning, "mesh left a profile unread: its sender's row could not be read")
            return nil
        }
        let locked = if case .row(let quantum) = held.quantum { quantum.isLocked } else { false }
        return (held.row, locked)
    }

    /// `record` written over `held`, a locked peer's row: the ratchet's bits stay, the prekey stays when `record` carries
    /// none, and its watermark never moves back. A verified new prekey and every other bit follow `record`. The stores write
    /// the same (`SQLPeerStore`'s upsert guard, `MemoryPeerStore.keepingLock`), so a writer that skips this still keeps it.
    static func keepingLock(_ record: PeerRecord, over held: PeerRecord?) -> PeerRecord {
        guard let held else {
            return record
        }
        var kept = record
        kept.capabilities = (record.capabilities ?? 0) | ((held.capabilities ?? 0) & Capabilities.ratchetSuite.rawValue)
        kept.prekey = record.prekey ?? held.prekey
        kept.prekeyProfileAt = max(record.prekeyProfileAt, held.prekeyProfileAt)
        return kept
    }
}
