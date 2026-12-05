public import KnitCrypto
import KnitStore

/// Where this phone stands toward a peer post-quantum, read inside the unit of the seal it decides (the `pqxdh` contract,
/// §7 and §8): what a session or a re-root started toward it takes.
public enum PostQuantumTarget: Sendable, Equatable {
    /// Neither ready nor locked: classical, as before post-quantum.
    case classical
    /// Ready: a new init is post-quantum, encapsulating to this KEM prekey.
    case ready(RatchetEngine.PeerKemKey)
    /// Not ready toward a locked peer, or what the store holds of it could not be read, which never reads as classical: no
    /// new init and no v1 go; a DM waits while this phone asks for the peer's `pqkeys`.
    case waiting

    /// The KEM prekey while ready.
    public var kem: RatchetEngine.PeerKemKey? {
        guard case .ready(let kem) = self else {
            return nil
        }
        return kem
    }
}

/// Whether this phone is ready toward a peer (the `pqxdh` contract, §7, revision 1): its post-quantum is on, and it holds
/// the peer's verified KEM prekey from a `pqkeys` frame no older than `PQ_PREKEY_MAX_AGE`, 28 days, judged by that frame's
/// `version`. That is four rotations, and the peer keeps five. `CAP_PQ` is only the hint to fetch, and a pin alone is not
/// ready: the prekey and the ML-DSA pin come from the same frame, so a pinned peer is ready until its prekey ages out.
///
/// Pure, so the session layer asks it inside the unit of the seal it decides (``RatchetSessions``'s `peerKem`). A mode
/// that is not on, ``PostQuantumMode/undecided`` among them, is never ready: it opens v4 but never initiates one.
internal enum PostQuantumReadiness {
    /// The target `read` and `lock`, the peer's lock (`nil` when it could not be read), make at `now` under `mode`: ready
    /// whenever the frame held makes this phone ready, a pinned stranger included; else waiting toward a locked peer or an
    /// unreadable read; else classical.
    static func target(_ read: PostQuantumRead, lock: MeshEngine.ProfileLock?, mode: PostQuantumMode, now: Int64) -> PostQuantumTarget {
        guard let lock, read != .unreadable else {
            return .waiting
        }
        if let kem = kem(read, mode: mode, now: now) {
            return .ready(kem)
        }
        return lock == .locked ? .waiting : .classical
    }

    /// The peer's KEM prekey as an init encapsulates to it, when `read`, the peer's post-quantum row, makes this phone
    /// ready toward it at `now` under `mode`; else `nil`. A row the store could not read is not ready.
    static func kem(_ read: PostQuantumRead, mode: PostQuantumMode, now: Int64) -> RatchetEngine.PeerKemKey? {
        guard mode.isOn, case .row(let quantum) = read, quantum.isPinned, let kem = quantum.kem else {
            return nil
        }
        let (oldest, behind) = now.subtractingReportingOverflow(PqKeyWants.prekeyMaxAgeMilliseconds)
        guard behind || quantum.version >= oldest else {
            return nil
        }
        return RatchetEngine.PeerKemKey(id: kem.id, publicKey: kem.pub)
    }
}
