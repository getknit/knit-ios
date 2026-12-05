import KnitStore
import KnitWire

/// The downgrade lock's profile half (the `pqxdh` contract, §8, revision 10; ADR 2026-12.w2fp): a peer is locked once its
/// ML-DSA key is pinned and it is in the keep set, never blocked. From then on no profile clears its ratchet bits or its X25519
/// prekey, reversing FSR §2.1's "a null prekey clears the pin" for a locked peer. A pinned stranger is not locked: its profile
/// clears them as today, until the moment it enters the keep set. The lock is read in every mode, since a pin outlives a
/// switch turned off.
extension MeshEngine {
    /// Where a profile's sender stands against the lock.
    enum ProfileLock: Equatable {
        /// No ML-DSA key is pinned for it.
        case unpinned
        /// Its key is pinned and it is outside the keep set: written whole, past the store's guard.
        case pinnedStranger
        /// Its key is pinned and it is in the keep set.
        case locked
    }

    /// `sender`'s row, read in one unit with where it stands against the lock: `nil` when the unit failed or the pin read
    /// as unreadable, so a caller writes nothing, never a fresh row over a lock it could not see. Logged at that failure. The
    /// write reads the lock again in its own unit (``writeProfileRow(_:was:carrying:)``), so nothing landing between the two
    /// can clear a just-accepted peer's bits.
    func readProfileRow(of sender: NodeId) -> PeerRecord?? {
        let read = stores.transactor.atomically { () -> PeerRecord?? in
            profileLock(of: sender) == nil ? nil : .some(stores.peers.peer(sender))
        }
        // A lock that cannot be read is never taken for none: the profile writes nothing (ADR 2026-09.nyya; the security
        // review).
        guard case .committed(let row) = read else {
            log.log(.warning, "mesh left a profile unread: its sender's row could not be read")
            return nil
        }
        return .some(row)
    }

    /// Where `sender` stands against the lock: its pin and the keep set, read together. `nil` when the pin reads as
    /// unreadable. Only inside a unit, whose failure a failed keep-set read makes.
    func profileLock(of sender: NodeId) -> ProfileLock? {
        switch stores.peers.postQuantum(of: sender) {
        case .unreadable:
            nil
        case .row(let quantum) where quantum.isPinned:
            inPqKeepSet(sender, blocked: stores.blocks.blockedNodeIds()) ? .locked : .pinnedStranger
        case .row, .absent:
            .unpinned
        }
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
