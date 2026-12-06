import KnitCrypto
import KnitWire

/// The held reinstalled-node reset's retry (the `pqxdh` contract, §8, "Restore", revision 38): a release declined for a reason
/// that will clear keeps the hold, retried at the next trigger and at each heal past its back-off (``releaseOwedReset(to:)``).
extension MeshEngine {
    /// The heal's retry of the held resets whose release was declined for a reason that will clear, once each one's back-off
    /// has passed (§8, revision 38). Only such a hold: the heal is no trigger, so a hold never released waits for one.
    func retryHeldResets() {
        let monotonic = clock.monotonicMilliseconds()
        for peer in postQuantumState.owedResetRetries.filter({ monotonic >= $0.value.retryAt }).keys.sorted() {
            // The owed downgrade retry first, as at every trigger (revision 34; Android's periodic `retryOwedDowngrades(force)`).
            retryOwedRemnantReset(of: peer, force: true)
            releaseOwedReset(to: peer)
        }
    }

    /// The declines of a held reset's release that will clear, and so keep the hold (§8, revision 38): our own reset still
    /// inside its floor, no usable prekey, a failed send, and qerd's minute after the peer adopted an init or a reset of
    /// ours, which this port meets because its restore reset's cause is `UNREADABLE`. Any other ends it.
    static let heldResetClears: Set<String> = [
        "our reset is still on its way", "no pinned prekey id", "no pinned prekey pub", "sealResetDm refused (unusable prekey)",
        "the store failed", "the peer adopted our init under a minute ago", "the peer adopted our reset under a minute ago",
    ]

    /// Whether `session` shows a reset of ours went since the restore and did its job: stamped by a reset, in either role,
    /// and not our own pending classical reset, which a locked peer refuses and whose floor the hold waits out (revision 38;
    /// Android's `AFTER_WIPE`, which §7 judges after the in-floor wait and the classical re-root), nor our own pending init
    /// on a prekey the peer no longer pins, its `pkid` against `pins.prekey` or a v4 init's `kpkid` against `pins.kem`: §7's
    /// first rule comes before "already went", and the reset re-roots it. A database a reinstall emptied holds no stamp
    /// from before it.
    static func restoreDone(by session: RatchetEngine.SessionState, pins: (prekey: Int?, kem: Int?)) -> Bool {
        let pending = session.weAreInitiator && !session.confirmed
        let superseded = pending && (session.initPkid != pins.prekey || (session.pq.postQuantum && session.pq.kpkid != pins.kem))
        return session.lastResetSentAt > 0 && !superseded && !RatchetEngine.isPendingClassicalReset(session)
    }

    /// `peer`'s held reset is done with.
    func endHeldReset(of peer: NodeId) {
        postQuantumState.owedResets.remove(peer)
        postQuantumState.owedResetRetries[peer] = nil
    }
}
