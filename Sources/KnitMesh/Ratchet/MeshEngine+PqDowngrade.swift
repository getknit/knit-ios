import KnitCrypto
import KnitStore
import KnitWire

/// The downgrade lock's refusal and its count (the `pqxdh` contract, §8, revisions 1, 10, 11 and 13; ADR 2026-12.w2fp): a
/// classical init from a locked peer, which the engine refuses (``RatchetEngine/OpenOutcome/Failed/downgradeRefused``), and
/// a v1 DM addressed to us from one, which the door refuses before it opens.
///
/// **What counts.** A refusal counts `pqDowngradeRefused` only from a locked peer, pinned and in the keep set: a pinned
/// stranger's refused init, which only the kind rule refuses, is dropped uncounted, and a lock the store could not read
/// refuses without counting. It may go on to the threshold-one reset only when its frame is signed, its first verdict,
/// no spool's and no guarded copy's, live evidence about the session we hold, in its era, never while we hold a
/// post-quantum init of our own with the peer, and, for our own classical init still pending (the race branch) and for a
/// v1 DM, signed no earlier than the pin less the skew bound. Android's `onDowngradeRefused` (its uncommitted stage 3) is
/// the guide.
///
/// **What a counted refusal does.** It reopens its id under a guard, so the peer's re-seal of it after our reset is not
/// dropped as the copy custody served us; it raises one want for the peer's `pqkeys` when this phone is not ready toward
/// it (revision 8); and, ready, it sends our v4 reset at once within the 6 h undecryptable floor, qerd's declines and the
/// receiver's minute (``sendSessionReset(to:now:cause:)``). A re-served flagged reset counts at most once per era, through
/// the era gate and the floor.
extension MeshEngine {
    /// `open`'s frame, refused by the engine as a downgrade: counted and answered as the type's doc says, else dropped as it
    /// was (its drop is already counted).
    func downgradeRefused(_ open: DirectOpen) {
        let route = open.route
        // A lock that could not be read refused the frame without a count (brief 1); it is left for the replay, its id
        // reopened, rather than dropped, since custody's digest would hide it for good (as ``refusesV1Direct(_:_:from:route:)``).
        guard let lock = readProfileLock(of: open.sender) else {
            log.log(.warning, "mesh ratchet frame \(open.envelope.id) left for the replay: its sender's lock could not be read")
            ratchetReplay.keep(open.envelope, route: route)
            if route.signed, route.origin == .firstVerdict, route.mayBeEvidence {
                _ = router.reopen(open.envelope.id, sender: open.sender.string, now: clock.monotonicMilliseconds())
            }
            return
        }
        // Every signed refusal from a locked peer counts, before any reset gate: a re-served, a spool's or a guarded copy
        // included (the `pqxdh` contract, §10, revision 16). Only a first verdict that may be evidence goes on to the reset,
        // so a re-served flagged reset resets at most once per era (§8, revision 13).
        guard route.signed, lock == .locked else {
            return
        }
        countDowngrade(open.envelope, from: open.sender, what: "classical init")
        guard route.origin == .firstVerdict, route.mayBeEvidence, !route.isSpool, !route.guarded else {
            return
        }
        _ = router.reopen(open.envelope.id, sender: open.sender.string, now: clock.monotonicMilliseconds())
        answerDowngrade(from: open.sender, envelope: open.envelope, now: open.now)
    }

    /// Whether the door refuses `envelope`, a v1 DM addressed to us from `sender` along `route` (the `pqxdh` contract, §8,
    /// revision 1): from a locked peer it is dropped, counted, and answered as a counted refusal when signed no earlier than
    /// the pin less the skew bound. A lock the store could not read leaves the frame for the replay rather than dropping it,
    /// since custody's digest would hide it for good (the crypto design pass). A group's v1 frame never comes here.
    func refusesV1Direct(_ envelope: RelayEnvelope, _ enc: EncEnvelope, from sender: NodeId, route: RatchetInbound.Route) -> Bool {
        guard enc.version == EncEnvelope.Version.staticKeys, envelope.group == nil, envelope.recipientId.flatMap(NodeId.init) == nodeId
        else {
            return false
        }
        guard let lock = readProfileLock(of: sender) else {
            drop(.storeRefused, envelope)
            log.log(.warning, "mesh v1 DM \(envelope.id) left for the replay: its sender's lock could not be read")
            ratchetReplay.keep(envelope, route: route)
            if route.signed, route.origin == .firstVerdict, route.mayBeEvidence {
                _ = router.reopen(envelope.id, sender: envelope.senderId, now: clock.monotonicMilliseconds())
            }
            return true
        }
        guard lock == .locked else {
            return false
        }
        drop(.ratchetDowngradeRefused, envelope)
        // Only a signed one counts or answers; the unsigned door admits no v1 (``RatchetInbound/admitsUnsigned(_:)``).
        if route.signed {
            countDowngrade(envelope, from: sender, what: "v1 DM")
        }
        guard route.signed, route.origin == .firstVerdict, route.mayBeEvidence, !route.isSpool, !route.guarded,
            let pinnedAt = pinnedAt(of: sender), envelope.sentAt >= pinnedAt &- WireProtocol.maxFutureSkewMilliseconds
        else {
            return true
        }
        _ = router.reopen(envelope.id, sender: envelope.senderId, now: clock.monotonicMilliseconds())
        answerDowngrade(from: sender, envelope: envelope, now: clock.wallMilliseconds())
        return true
    }

    /// One refusal from a locked peer, counted (`pqDowngradeRefused`) and logged at info, naming its sender (knit-ios #56),
    /// once per sender and frame id (§10, revision 37): a further copy of an id already counted counts nothing.
    private func countDowngrade(_ envelope: RelayEnvelope, from sender: NodeId, what: String) {
        guard postQuantumState.countedRefusals.first(sender, id: envelope.id) else {
            return
        }
        postQuantumState.counts.pqDowngradeRefused += 1
        log.log(.info, "mesh refused a \(what) from \(sender) (\(envelope.id)): its post-quantum key is pinned")
    }

    /// A counted refusal's answer, past its route's gates: the session layer's era and init gates, then our v4 reset through
    /// the owed-downgrade path (``oweResetAfterRefusal(from:envelope:now:)``), which asks for the peer's `pqkeys` when this
    /// phone is not ready toward it and keeps the reset owed whenever it does not go (the `pqxdh` contract, §8, revision 37).
    private func answerDowngrade(from sender: NodeId, envelope: RelayEnvelope, now: Int64) {
        // A pin row read again: one that is gone, or a read that fails, answers nothing.
        guard pinnedAt(of: sender) != nil else {
            return
        }
        let evidence = ratchet.downgradeEvidence(from: sender, sentAt: envelope.sentAt, now: now)
        guard evidence == .resets || evidence == .floored else {
            log.log(.debug, "mesh downgrade gate: \(envelope.id) from \(sender): \(evidence)")
            return
        }
        oweResetAfterRefusal(from: sender, envelope: envelope, now: now)
    }

    /// What one attempt at an owed reset came to (``sendOwedDowngradeReset(to:frame:remnant:counts:now:)``).
    enum OwedResetAttempt: Equatable {
        /// Sent: nothing is owed any more.
        case sent
        /// Not ready toward the peer, or our undecryptable floor shut: it waits, with no back-off.
        case waiting
        /// Declined, by qerd or past the roster's budget: it backs off.
        case declined
    }

    /// The owed downgrade reset toward `sender` (the `pqxdh` contract, §8, revisions 28 and 37): a counted refusal's, or the
    /// one a classical `remnant` made owed (``oweResetAfterRemnant(_:_:)``), past its evidence gate. One want for the peer's
    /// `pqkeys` when we are not ready, which its pin answers; our 6 h undecryptable floor; the roster's budget; and qerd's
    /// declines in ``sendSessionReset(to:now:cause:)``. `frame` is the frame's id and signed time; `counts` only on a
    /// refusal's first sight, which alone counts a roster decline. A refusal's id is reopened at the router before the
    /// reset, so the peer's re-seal of it under the same id is not deduped.
    func sendOwedDowngradeReset(
        to sender: NodeId, frame: (id: String, sentAt: Int64), remnant: Bool, counts: Bool, now: Int64
    ) -> OwedResetAttempt {
        guard readPostQuantumTarget(of: sender).kem != nil else {
            log.log(.debug, "mesh downgrade gate: not ready toward \(sender), asking for its pqkeys")
            wantPqKeys(of: sender, reason: .refusedClassicalInit)
            return .waiting
        }
        guard ratchet.undecryptableFloorOpen(of: sender, now: now) else {
            log.log(.info, "mesh the reset owed \(sender) waits for our undecryptable floor")
            return .waiting
        }
        if !remnant {
            _ = router.reopen(frame.id, sender: sender.string, now: clock.monotonicMilliseconds())
        }
        return sendDowngradeReset(to: sender, frame: frame, remnant: remnant, counts: counts, now: now)
    }

    /// Our v4 reset toward `sender` for the refusal or `remnant` of the frame `frame` names, within the roster's budget. Past
    /// it, a refusal goes to the 3-frame heuristic, counted, and is settled; a remnant's frame opened and is no evidence for
    /// the heuristic, so it is declined, uncounted, and stays owed (Android's `downgradeGates`, `InboundPipeline.kt:4485-4497`
    /// at knit-next's uncommitted stage 3).
    private func sendDowngradeReset(
        to sender: NodeId, frame: (id: String, sentAt: Int64), remnant: Bool, counts: Bool, now: Int64
    ) -> OwedResetAttempt {
        // A direct contact is reset at once; a peer in the keep set only through a group roster draws on one budget of 4 an
        // hour, past which it falls back to the 3-frame heuristic, counted (the `pqxdh` contract, §8, revision 16).
        let direct = isDirectContact(sender)
        let monotonic = clock.monotonicMilliseconds()
        guard direct || postQuantumState.rosterResets.available(now: monotonic) else {
            guard !remnant else {
                log.log(.info, "mesh the reset owed \(sender) waits on the roster's hour")
                return .declined
            }
            if counts {
                postQuantumState.counts.pqRosterResetsDeclined += 1
            }
            log.log(.info, "mesh downgrade gate: the roster's reset budget is spent; \(sender) falls back to the heuristic")
            guard ratchet.noteUndecryptable(from: sender, frameId: frame.id, sentAt: frame.sentAt, now: now) else {
                return .sent
            }
            if case .declined(let reason) = sendSessionReset(to: sender, now: now, cause: .unreadable) {
                log.log(.info, "mesh no session reset to \(sender): \(reason)")
            }
            return .sent
        }
        switch sendSessionReset(to: sender, now: now, cause: .unreadable) {
        case .sent:
            if !direct {
                postQuantumState.rosterResets.take(now: monotonic)
            }
            return .sent
        case .declined(let reason):
            log.log(.info, "mesh no post-quantum reset to \(sender): \(reason)")
            return .declined
        }
    }

    /// Whether `peer` is a direct contact (the `pqxdh` contract, §8, revision 16): its thread accepted, verified, or written
    /// in (``Acquaintances/knows(_:)``), read in a unit of its own; a read that fails says no.
    func isDirectContact(_ peer: NodeId) -> Bool {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in Acquaintances(reading: self).knows(peer) }
        guard case .committed(let direct) = read else {
            return false
        }
        return direct
    }

    /// When `peer`'s ML-DSA key was pinned, our clock, read in a unit of its own; `nil` for none or a read that failed.
    private func pinnedAt(of peer: NodeId) -> Int64? {
        let read = stores.transactor.atomically { () -> Int64?? in
            guard case .row(let quantum) = stores.peers.postQuantum(of: peer) else {
                return .some(nil)
            }
            return .some(quantum.pinnedAt)
        }
        guard case .committed(let pinnedAt) = read else {
            return nil
        }
        return pinnedAt
    }

    // MARK: The pin's follow-ups

    /// What a `pqkeys` pin of `peer` sets going, once its unit has committed (the `pqxdh` contract, §8 and §9): our DMs
    /// waiting for it go, the reinstalled-node reset it owed goes, and an active classical session toward an accepted peer
    /// re-roots at once when ours is the smaller id.
    func postQuantumPinned(_ peer: NodeId) {
        flushPendingDirect(to: peer)
        // The owed v4 reset first, then the held restore reset, whose marker would otherwise floor it for 6 h (revision 34).
        retryOwedRemnantReset(of: peer, force: true)
        releaseOwedReset(to: peer)
        reRootAtOnceIfDue(peer)
    }

    /// Whether the reinstalled-node reset toward `peer` (ADR 2026-10.wcex) is held for its `pqkeys` (the `pqxdh` contract,
    /// §8, "Restore", revisions 1, 23 and 25): post-quantum is on, `peer`'s pinned profile carries `CAP_PQ`, and this phone
    /// is not ready toward it, so the reset is never classical toward a peer that may have locked us. A read that fails
    /// holds too. Held in memory whoever the peer is: the keep set is read when it fires (``releaseOwedReset(to:)``).
    func reinstallResetWaits(for peer: NodeId) -> Bool {
        guard postQuantum.isOn else {
            return false
        }
        let now = clock.wallMilliseconds()
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in
            switch stores.peers.postQuantum(of: peer) {
            case .row(let quantum):
                quantum.capable && postQuantumTarget(of: peer, now: now).kem == nil
            case .absent:
                false
            case .unreadable:
                true
            }
        }
        let waits: Bool
        if case .committed(let held) = read {
            waits = held
        } else {
            waits = true
        }
        if waits {
            postQuantumState.owedResets.insert(peer)
            log.log(.info, "mesh reset to \(peer) waits for its post-quantum keys")
        }
        return waits
    }

    /// What writing a DM to `peer` does: ``onAccepted(_:)``, but it is no restore trigger (the `pqxdh` contract, §8,
    /// "Restore": a pin, a DM accept or verify, an unblock, "exactly these"), so neither the owed v4 reset's retry nor the
    /// held reinstalled-node reset fires on it, as Android's `onAuthoredDm` fires neither (`MeshManager.kt:2626-2639` at
    /// `138c15403`). They wait for a real trigger, or the heal's pass for the owed one.
    func onAuthoredDm(_ peer: NodeId) {
        onAccepted(peer, restores: false)
    }

    /// Sends the reinstalled-node reset held for `peer` (``reinstallResetWaits(for:)``) once it may go: this phone is ready
    /// toward `peer`, and `peer` is in the keep set or a co-member of a group we hold and have not left, a blocked one
    /// included, since ADR 010 keeps seeds flowing to it and this reset forces its seed flush (qerd). Read now, at the pin,
    /// an accept or an unblock (the `pqxdh` contract, §8, revision 25). Anyone else's stays held, never dropped, a block
    /// included, and never sent at once: sending would widen #329, and dropping would lose the peer's re-seal of the window
    /// since the backup.
    ///
    /// A release declined for a reason that will clear keeps the hold (§8, revision 38, ``heldResetClears``): our own
    /// classical reset inside its floor, no usable prekey, a failed send, or qerd's minute. It is retried at the next trigger
    /// and at each heal, backing off from 60 s, doubling to 6 h (``retryHeldResets()``). Before anything is sealed, a reset
    /// of ours that already went since the restore ends the hold, since it did the restore's job (``restoreDone(by:)``; after
    /// revision 34 the usual outcome, the owed v4 reset going first), as Android's `AFTER_WIPE` answers "already went"
    /// before it seals (`RatchetSessions.kt:1324-1327` at `138c15403`). So does our reset's ask sent again under a root we
    /// adopted (``askResetAgain(of:)``). Any other decline ends the hold too, as the reset going does, and a restart.
    func releaseOwedReset(to peer: NodeId) {
        guard postQuantumState.owedResets.contains(peer) else {
            return
        }
        let kem = readPostQuantumTarget(of: peer).kem
        guard kem != nil, owedResetMayGo(to: peer) else {
            // Not ready, or not kept: no decline, so the hold waits for a trigger as before revision 38, and the heal stops
            // reading it.
            postQuantumState.owedResetRetries[peer] = nil
            return
        }
        let pins = (prekey: stores.peers.peer(peer)?.prekey?.id, kem: kem?.id)
        if let held = ratchet.session(of: peer), Self.restoreDone(by: held, pins: pins) {
            endHeldReset(of: peer)
            log.log(.info, "mesh the reset owed \(peer) since its pqkeys pinned did not go: a reset already went since the restore")
            return
        }
        guard case .declined(let reason) = sendSessionReset(to: peer, now: clock.wallMilliseconds(), cause: .unreadable) else {
            endHeldReset(of: peer)
            return
        }
        guard Self.heldResetClears.contains(reason) else {
            endHeldReset(of: peer)
            log.log(.info, "mesh the reset owed \(peer) since its pqkeys pinned did not go: \(reason)")
            return
        }
        let monotonic = clock.monotonicMilliseconds()
        let declines = (postQuantumState.owedResetRetries[peer]?.declines ?? 0) + 1
        postQuantumState.owedResetRetries[peer] = (declines, RemnantResets.declineRetryAt(monotonic, declines: declines))
        log.log(.info, "mesh the reset owed \(peer) since its pqkeys pinned did not go: \(reason); held for a retry")
    }

    /// Whether a held reset may go to `peer`: in the keep set, or on the roster of a group we hold and have not left, read in
    /// one unit; a read that fails says no, and the reset stays held.
    private func owedResetMayGo(to peer: NodeId) -> Bool {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in
            let member = ExactKey(peer.string)
            let coMember = stores.groups.groups().contains { group in
                !group.hasLeft && group.members.contains { ExactKey($0) == member }
            }
            return coMember || inPqKeepSet(peer, blocked: stores.blocks.blockedNodeIds())
        }
        guard case .committed(let mayGo) = read else {
            return false
        }
        return mayGo
    }

    // MARK: The re-seals a race owes

    /// What an opened frame's committed unit owes on post-quantum's account: the re-seals a race owes
    /// (``resealAbandoned(_:arrival:_:)``), and the reset a classical remnant makes owed (``oweResetAfterRemnant(_:_:)``).
    func followFirstOpen(_ delta: RatchetEngine.OpenDelta?, arrival: RatchetArrival, _ open: DirectOpen) {
        resealAbandoned(delta, arrival: arrival, open)
        oweResetAfterRemnant(delta, open)
    }

    /// What an open that left our own pending init owes our sent DMs, at its first verdict alone (the `pqxdh` contract, §8,
    /// revisions 1, 10 and 11): adopting a post-quantum init over our own classical one, and a race over our own pending
    /// re-root or reset, won or lost, each re-seal our whole unacked day, coalesced with a reset's ask in the same frame, whose
    /// own re-seal covers the day, so each id is signed at most once more. When our abandoned init was a reset, its ask goes
    /// again: a `CTL_SESSION_RESET` sealed under the adopted root, as responder, which the peer's own ctl arm answers.
    func resealAbandoned(_ delta: RatchetEngine.OpenDelta?, arrival: RatchetArrival, _ open: DirectOpen) {
        guard open.route.origin == .firstVerdict, let delta, delta.abandonedOwnInitAt != nil else {
            return
        }
        // The whole unacked day, whatever `at` says: a DM that waited for a key or a pin and was flushed under the abandoned
        // init carries its earlier `sentAt`, and a cut by time would lose it for good. Each id is signed at most once more,
        // and the receiver keeps one row per id.
        if !arrival.resealsUnacked {
            resealRecentDirectMessages(to: open.sender)
        }
        if delta.abandonedOwnReset {
            askResetAgain(of: open.sender)
        }
        // The ✓✓ that rode our abandoned classical init, which nothing of the peer's re-sends (revision 22, F2).
        if let abandoned = delta.abandonedOwnRootTag {
            reAckAbandonedEra(of: open.sender, abandoning: abandoned)
        }
    }

    /// Our abandoned reset's ask, sealed again under the session now held, as responder, and originated, toward a peer in
    /// the keep set alone (the `pqxdh` contract, §8, revision 37), read in a unit of its own: a peer outside it is not
    /// locked, so it never refused our reset unread, and sealing on a never-sealed responder row would confirm it with no act
    /// of the user (ADR 2026-12.a4f2, #377). A read that fails asks nothing.
    private func askResetAgain(of peer: NodeId) {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let kept = stores.transactor.atomically { () -> Bool? in inPqKeepSet(peer, blocked: stores.blocks.blockedNodeIds()) }
        guard case .committed(true) = kept else {
            log.log(.debug, "mesh asked \(peer) nothing again: not in the keep set")
            return
        }
        let ask = MessageContent(body: "", ctl: MessageContent.Control.sessionReset)
        let sealing = sealControl(ask, to: peer, in: ControlFrame(relay: true, sentAt: nil, attachmentHash: nil)) {
            RatchetOutbound.receiptPlan(to: stores.peers.peer(peer), ratchet: true)
        }
        if case .sealed(let sealed) = sealing {
            originateSealed(sealed)
            // The peer's re-seal of its window is the restore's job: a held restore reset is done with (revision 38).
            endHeldReset(of: peer)
            log.log(.info, "mesh asked \(peer) again for its re-seal, under the root we adopted over our own reset")
        }
    }
}
