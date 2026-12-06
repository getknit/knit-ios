import KnitCrypto
import KnitStore
import KnitWire

/// The post-quantum re-root of a classical session (the `pqxdh` contract, §9, revisions 1, 7, 10 and 11; brief 14 to 18):
/// a v4 init flagged `FLAG_RESET` carrying `CTL_PQ_ROOT`, which the peer takes through its replacement path, and which its
/// answer to the init confirms, with no echo.
///
/// - **At the next seal**, for every session: the next DM the user sends toward a peer this phone is ready toward, a
///   waiting DM's flush included, re-roots a classical session first, in the DM's own send unit, and the DM then seals on
///   the new session. Never a ctl, a tick, a seed or an answer.
/// - **At once**, for the smaller node id alone, toward an accepted peer (the keep set), on an active session: one that
///   sealed or opened a DM in the last 7 days. Paced (``PqRootPacer``): 4 in flight, 30 an hour. Asked when the peer's
///   `pqkeys` pin, when the user accepts the peer, and at each heal.
/// - **The session layer's own rules** decline it otherwise: no classical session or not ready, the minute over our own
///   reset still unanswered, the responder's skew wait (revision 11), and the peer's floors.
extension MeshEngine {
    /// How long a session counts as active for the at-once re-root: a DM sealed or opened in it this recently (§9, revision 10).
    static let activeSessionMilliseconds: Int64 = 604_800_000

    /// Re-roots our classical session with `peer` at once when ours is the smaller id, the peer is accepted, the session is
    /// active and the pacer has a slot; the session layer decides the rest inside its unit.
    func reRootAtOnceIfDue(_ peer: NodeId) {
        guard configuration.ratchet, postQuantum.isOn, nodeId < peer, let held = ratchet.session(of: peer), !held.pq.postQuantum,
            atOnceEligible(peer)
        else {
            return
        }
        let monotonic = clock.monotonicMilliseconds()
        settlePacer(now: monotonic)
        guard postQuantumState.pacer.tryStart(peer, now: monotonic) else {
            log.log(.debug, "mesh post-quantum re-root to \(peer) waits for a slot")
            return
        }
        switch sendPqRoot(to: peer, now: clock.wallMilliseconds()) {
        case .sent:
            postQuantumState.pacer.started(peer, rootTag: ratchet.rootTag(of: peer))
        case .declined(let reason):
            postQuantumState.pacer.cancel(peer)
            log.log(.debug, "mesh no post-quantum re-root to \(peer): \(reason)")
        }
    }

    /// Every classical session's at-once re-root, at the heal, confirmed or not, as Android's tick covers every one
    /// (`MeshManager.kt:3055` at `138c15403`): an unconfirmed one whose re-root a full pacer refused is retried here too,
    /// and the session layer's own rules decline what must wait (the minute over our own reset, the responder's skew wait).
    func reRootAtOnceSweep() {
        guard configuration.ratchet, postQuantum.isOn, let peers = ratchet.classicalSessionPeers() else {
            return
        }
        for peer in peers where nodeId < peer {
            reRootAtOnceIfDue(peer)
        }
    }

    /// Whether `peer` takes an at-once re-root: this phone ready toward it, in the keep set, accepted and never blocked, with
    /// its thread's newest DM, sealed or opened, from the last 7 days, read in a unit of its own; a read that fails says no.
    private func atOnceEligible(_ peer: NodeId) -> Bool {
        let now = clock.wallMilliseconds()
        let since = now &- Self.activeSessionMilliseconds
        let thread = ExactKey(peer.string)
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in
            guard postQuantumTarget(of: peer, now: now).kem != nil, inPqKeepSet(peer, blocked: stores.blocks.blockedNodeIds()) else {
                return false
            }
            let newest = stores.messages.threadHeads(excludingSenders: []).first { ExactKey($0.conversationId) == thread }
            return newest.map { $0.sentAt >= since } ?? false
        }
        guard case .committed(let eligible) = read else {
            return false
        }
        return eligible
    }

    /// Frees the pacer's slots whose re-root no longer waits: the session confirmed, or its root moved another way.
    private func settlePacer(now: Int64) {
        postQuantumState.pacer.settle(now: now) { peer, tag in
            guard let held = ratchet.session(of: peer) else {
                return false
            }
            return !held.confirmed && tag.map { $0 == RatchetCrypto.rootTag(held.root) } ?? true
        }
    }

    /// The re-root our next DM to `recipient` owes, sealed inside the caller's send unit with a fresh id at `now`, signed and
    /// carried, or `nil` when none is owed or the session layer declined it: a classical session held toward a peer this
    /// phone is ready toward. Its frame goes on the air before the DM's, once the unit commits.
    func reRootAtSeal(to recipient: NodeId, _ plan: RatchetOutbound.Ratcheted, now: Int64) -> ReRootSend? {
        guard postQuantum.isOn, let prekey = plan.prekey, let held = ratchet.session(of: recipient), !held.pq.postQuantum,
            postQuantumTarget(of: recipient, now: now).kem != nil
        else {
            return nil
        }
        let id = newFrameId()
        let aad = MessageCrypto.header(id: id, senderId: nodeId.string, sentAt: now, thread: recipient.string)
        let sealing = ratchet.sealResetDm(
            to: plan.bundle, prekey: prekey, plaintext: RatchetSessions.pqRootPlaintext, aad: aad, now: now, cause: .pqRoot)
        guard case .joined(.sealed(let enc, _), let settlement) = sealing else {
            return nil
        }
        let envelope = chatEnvelope(id: id, sentAt: now, recipient: recipient, group: nil, content: ChatContent(enc: enc))
        return sign(envelope, relay: true).map { wire in
            let carried = custody.carryOwn(
                CarriedFrame(envelope: envelope, sig: wire.sig, signed: wire.signed), in: stores.custody, now: now)
            return ReRootSend(
                frame: SignedFrame(wire: wire, envelope: envelope),
                settlement: settlement,
                carried: carried,
                overPendingClassicalInit: held.weAreInitiator && !held.confirmed,
                abandonedRootTag: held.weAreInitiator && !held.confirmed ? RatchetCrypto.rootTag(held.root) : nil
            )
        }
    }

    /// After the send unit committed, before the DM: the re-root's floors settle, and its frame goes on the air.
    func fly(_ reRoot: ReRootSend, to recipient: NodeId) {
        settleSeal(reRoot.settlement)
        router.markOwn(reRoot.frame.envelope.id, now: clock.monotonicMilliseconds())
        transport.send(reRoot.frame.wire, to: nil)
        if reRoot.carried {
            noteCustodyChanged()
        }
        postQuantumState.counts.pqReRootsSent += 1
        log.log(.info, "ratchet post-quantum re-root to \(recipient) sent as \(reRoot.frame.envelope.id) before our DM")
        // The ✓✓ that rode the classical init it replaced (the `pqxdh` contract, §9, revision 22, F2): once committed.
        if let abandoned = reRoot.abandonedRootTag {
            reAckAbandonedEra(of: recipient, abandoning: abandoned)
        }
    }
}

/// A re-root sealed in a DM's send unit, ahead of the DM, and what it leaves for after the commit.
internal struct ReRootSend {
    /// The frame as signed.
    let frame: SignedFrame
    /// The floors it moves once the unit commits.
    let settlement: RatchetSessions.Settlement
    /// Whether custody took it.
    let carried: Bool
    /// Whether it replaced our own pending classical init, a reset or a first contact, whose DMs the peer may never read.
    let overPendingClassicalInit: Bool
    /// With ``overPendingClassicalInit``, the root tag of the classical init it replaced, whose ✓✓ are re-sent (F2).
    let abandonedRootTag: Int64?
}

extension RatchetSessions {
    /// The peers we hold a classical session with, confirmed or not, in node id order, read in a unit of its own: the at-once
    /// re-root's candidates at the heal (`classicalSessionPeers`, knit-next `RatchetSessions.kt:1670` at `138c15403`; the
    /// `pqxdh` contract, §9). `nil` when a store failed, and when asked inside a caller's unit.
    func classicalSessionPeers() -> [NodeId]? {
        let unit = transactor.atomically { () -> [NodeId]? in
            store.sessionPeerIds().filter { store.session($0).map { !$0.postQuantum } ?? false }
        }
        guard case .committed(let peers) = unit else {
            return nil
        }
        return peers
    }
}
