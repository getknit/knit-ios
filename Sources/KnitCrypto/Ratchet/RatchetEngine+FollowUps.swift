import KnitWire

extension RatchetEngine {
    /// A locked peer's unflagged classical init, offered read-only under the root it derives (the `pqxdh` contract, §8,
    /// revisions 22, 25 and 26, F4): the follow-ups of a classical reset the lock refused, which carry its init without the
    /// flag. Their content was already sealed classically on the air by the peer, so it is read, never adopted, anchored,
    /// confirmed or counted, and its chain kept under its own tag, so a re-serve reads `DUPLICATE`. Offered at all three
    /// refusal sites, the start replay's, the race branch's and the replacement's, before any staleness check, for a frame
    /// sealed against our prekey (`pe = 0`) with that prekey held. Gated on the lock alone: the race remnant
    /// (``remnantCandidates``) is the separate, ungated rule (revision 13), and a flagged init is adopted or refused, never
    /// read. A root we already offer is not offered twice.
    func followUpCandidates(
        _ session: SessionState,
        header: RatchetHeader,
        initial: RatchetInit,
        context: OpenContext
    ) throws(RatchetCryptoError) -> [RootCandidate] {
        guard context.peerLocked, initial.pq == nil, !context.resetRequested, header.pe == 0,
            let keys = context.responderKeys(for: initial)
        else {
            return []
        }
        let root = try respond(context, keys: keys, initial: initial)
        guard root != session.root, root != session.prevRoot else {
            return []
        }
        return [RootCandidate(root: root, senderIsInitiator: true, active: false)]
    }
}
