import KnitCrypto
import KnitStore

/// Whether this phone is ready toward a peer (the `pqxdh` contract, §7, revision 1): its post-quantum is on, and it holds
/// the peer's verified KEM prekey from a `pqkeys` frame no older than `PQ_PREKEY_MAX_AGE`, 28 days, judged by that frame's
/// `version`. That is four rotations, and the peer keeps five. `CAP_PQ` is only the hint to fetch, and a pin alone is not
/// ready: the prekey and the ML-DSA pin come from the same frame, so a pinned peer is ready until its prekey ages out.
///
/// Pure, so the session layer asks it inside the unit of the seal it decides (``RatchetSessions``'s `peerKem`). A mode
/// that is not on, ``PostQuantumMode/undecided`` among them, is never ready: it opens v4 but never initiates one.
internal enum PostQuantumReadiness {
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
