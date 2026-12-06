import KnitCrypto
import KnitStore
public import KnitWire

/// Adding someone sends them a request to add us back (ADR 2026-11.a25p; the `one-sided-adds` contract, knit-next's
/// `IntroSync.kt` and `MeshManager.kt` at `989abec66`), with the ratchet's switch on:
/// - **The intro** (``wantIntro(_:)``, ``IntroDriver``): a peer the user added, by link or by scan, gets our sealed
///   profile marked as a contact request, whose X3DH init rides each copy, until the session confirms (`sendIntroTo`,
///   `MeshManager.kt:6173-6193`).
/// - **The request** (``recordContactRequest(from:initEph:now:)``): such an intro from someone we have not accepted raises
///   one, kept in ``MeshStores/contactRequests``; the user adds, blocks or dismisses it.
/// - **The answer** waits for the user (``answer(_:of:)``'s gate): a sender we have not accepted gets nothing from us
///   until the user does (``onAccepted(_:)``).
///
/// With the switch off, nothing here seals or reads the ratchet's tables; an accept still clears a request.
extension MeshEngine {
    // MARK: The intro

    /// Registers an intro to `peer`, whom the user added, and sends it if it is due (`want`, `IntroSync.kt:132-151`):
    /// nothing for us, a blocked peer (whose intro is withdrawn, the security pass's rule), or a peer whose session is
    /// confirmed; withdrawn for a peer whose pinned profile lacks the ratchet; and nothing more for one already pending.
    /// Past ``KnitStore/IntroBounds/maxPending`` the oldest registration goes. A session read that fails decides nothing.
    func wantIntro(_ peer: NodeId) {
        guard configuration.ratchet, peer != nodeId else {
            return
        }
        guard !isBlocked(peer) else {
            cancelIntro(peer)
            return
        }
        guard let held = ratchet.heldSession(of: peer) else {
            return
        }
        if case .held(let session) = held, session.confirmed {
            return
        }
        if let row = stores.peers.peer(peer), RatchetOutbound.isRatchetless(row) {
            cancelIntro(peer)
            return
        }
        let now = clock.wallMilliseconds()
        guard stores.intros.register(peer, at: now) else {
            return
        }
        // An eviction's floor goes with it (`IntroSync.kt:145`).
        presentation.intros.keep(Set(stores.intros.pending().map(\.peer)))
        sendIntroIfDue(to: peer, now: now)
    }

    /// Withdraws a pending intro to `peer` (`cancel`, `IntroSync.kt:170-178`): a block, or a profile without the ratchet.
    func cancelIntro(_ peer: NodeId) {
        stores.intros.remove(peer)
        presentation.intros.forget(peer)
    }

    /// The heal's pass (`retry`, `IntroSync.kt:246-265`): each pending intro is withdrawn when its peer is blocked or their
    /// profile lacks the ratchet, settled when the session confirmed, and otherwise sent again once its floor has passed.
    func retryIntros() {
        guard configuration.ratchet else {
            return
        }
        let now = clock.wallMilliseconds()
        for intro in stores.intros.pending() {
            if isBlocked(intro.peer) || stores.peers.peer(intro.peer).map(RatchetOutbound.isRatchetless) == true {
                cancelIntro(intro.peer)
            } else if !settleIntro(intro.peer) {
                sendIntroIfDue(to: intro.peer, now: now)
            }
        }
    }

    /// A cleartext profile of `peer`'s pinned as `record` (`onProfilePinned`'s intro half, `IntroSync.kt:185-194`): one
    /// without the ratchet withdraws the intro, and otherwise a pending intro goes now unless the session confirmed.
    func introProfilePinned(of peer: NodeId, pinned record: PeerRecord) {
        guard configuration.ratchet, stores.intros.intro(to: peer) != nil else {
            return
        }
        if RatchetOutbound.isRatchetless(record) || isBlocked(peer) {
            cancelIntro(peer)
        } else if !settleIntro(peer) {
            sendIntroIfDue(to: peer, now: clock.wallMilliseconds())
        }
    }

    /// Drops the intro to `peer` once our session with them confirmed (`settle`, `IntroSync.kt:289-301`), and answers
    /// whether it is settled: no intro needs sending. One that is not pending reads nothing.
    @discardableResult
    func settleIntro(_ peer: NodeId) -> Bool {
        guard stores.intros.intro(to: peer) != nil else {
            return true
        }
        guard case .held(let session) = ratchet.heldSession(of: peer), session.confirmed else {
            return false
        }
        cancelIntro(peer)
        log.log(.info, "mesh intro to \(peer) settled: the session confirmed")
        return true
    }

    /// One copy of the intro pending to `peer`, if it is due at `now` (``IntroDriver/isDue(_:now:)``): our sealed profile
    /// marked as a contact request, sealed with gate `.any` once their profile pinned `CAP_RATCHET` and a prekey
    /// (`canSeal`, ``RatchetOutbound/answerPlan(to:ratchet:)``), so with no session it starts one and our unanswered init
    /// rides it, as `sendIntroTo` does (`MeshManager.kt:6173-6193`). The floor is recorded on a seal alone, in memory and
    /// in the store. It leaves the fan-out's dedupe alone, as Kotlin's does: once the session confirms, the next heal seals
    /// our current version to the peer once, which carries the photo their request's hold kept back.
    private func sendIntroIfDue(to peer: NodeId, now: Int64) {
        guard let intro = stores.intros.intro(to: peer), presentation.intros.isDue(intro, now: now) else {
            return
        }
        guard let own = stores.ownProfile.loadIfReadable() else {
            log.log(.warning, "mesh intro not sent: our profile could not be read")
            return
        }
        var content = RatchetOutbound.profile(of: own)
        content.pr?.contactRequest = true
        let sealing = sealProfile(content, photo: own.avatarHash, to: peer) {
            RatchetOutbound.answerPlan(to: stores.peers.peer(peer), ratchet: true)
        }
        switch sealing {
        case .sealed(let sealed):
            originateSealed(sealed)
            presentation.intros.sent(to: peer, at: now)
            stores.intros.markSent(peer, at: now)
            log.log(.info, "mesh intro to \(peer) sent as \(sealed.frame.envelope.id)")
        case .unreadable:
            log.log(.debug, "mesh intro to \(peer) waits for their prekey")
        case .unsealable, .declined, .quiet, .failed, .joined:
            // Left for the next cue: a seal the facade could not make, a store that failed, or a unit a caller opened. An
            // intro never asks a tick's gate, so it is never quiet.
            log.log(.info, "mesh intro to \(peer) not sent: \(sealing)")
        }
    }

    // MARK: Accepting

    /// Whether we may answer `peer`'s init (the `one-sided-adds` contract §4, widened as knit-next ADR 2026-11.sc3w has it;
    /// `IntroSync.answerGate`, `IntroSync.kt:553-558`, wired at `MeshManager.kt:802-815`, at knit-next `046b66a05`): not us,
    /// not blocked, and any of
    /// - our session row with them has sealed before (``QuietSession/sparedByFanOut(_:)`` false, Kotlin's `neverSealed`):
    ///   a race loser's adopted root, which would otherwise leave the winner unconfirmed for good;
    /// - their DM is accepted, verified or written in (``Acquaintances/knows(_:)``);
    /// - they are on the roster of a group we have not left whose thread is accepted, its blocked senders left out
    ///   (``acceptsGroupPhoto(_:decidedBy:_:blocked:)``'s rule): a co-member's root-only first contact adopts no seed, so
    ///   no ack would answer it. A stranger's group does not count.
    ///
    /// The session is read in its own unit and the rest in another; either failing holds the answer.
    func mayAnswer(_ peer: NodeId) -> Bool {
        guard peer != nodeId, let held = ratchet.heldSession(of: peer) else {
            return false
        }
        let sealedBefore = if case .held(let session) = held { !QuietSession.sparedByFanOut(session) } else { false }
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let unit = stores.transactor.atomically { () -> Bool? in
            let blocked = stores.blocks.blockedNodeIds()
            guard !blocked.contains(peer) else {
                return false
            }
            if sealedBefore {
                return true
            }
            return isAccepted(peer, Acquaintances(reading: self), blocked: blocked)
        }
        guard case .committed(let may) = unit else {
            return false
        }
        return may
    }

    /// The acceptance half of ``mayAnswer(_:)``, the one both it and the quiet test of our unprompted seals read, so the two
    /// never drift (the `quiet-ticks` contract §1, revision 1): `peer`'s DM is accepted, verified or written in, or `peer` is
    /// on the roster of a group we have not left whose thread is accepted, `blocked` senders left out. `blocked` is read as
    /// ``mayAnswer(_:)`` reads it, `stores.blocks.blockedNodeIds()`. Only inside a unit (``Acquaintances``).
    func isAccepted(_ peer: NodeId, _ known: Acquaintances, blocked: Set<NodeId>) -> Bool {
        known.knows(peer) || isAcceptedGroupMember(peer, known, blocked: blocked)
    }

    /// Whether `peer` counts as accepted for our own unprompted seals toward it, a delivery tick and the group machinery
    /// (``ControlFrame/Gate/tick``; knit-ios #66, knit-next #377): ``isAccepted(_:_:blocked:)`` on the stores as they stand,
    /// read inside the seal's unit, so a read that fails fails it. Never ``mayAnswer(_:)`` there, whose own unit would join
    /// the seal's and answer no. `peer`'s own block plays no part in whether we seal to `peer`: a block never shows on the
    /// air (`TickSealing`'s "No blocked gate"). Blocked senders are left out of a group's senders as ``mayAnswer(_:)`` leaves
    /// them out, so a third party's block can turn a sealed tick to a quiet co-member into a cleartext one until our first
    /// seal to them (the contract §5's accepted cost).
    func acceptsUnprompted(_ peer: NodeId) -> Bool {
        isAccepted(peer, Acquaintances(reading: self), blocked: stores.blocks.blockedNodeIds())
    }

    /// Whether `peer` is on the roster of a group we hold and have not left whose thread is accepted (`groups.active()`
    /// and `snapshotOnce().isAccepted(it.groupId)`, `MeshManager.kt:811-813` at knit-next `046b66a05`).
    private func isAcceptedGroupMember(_ peer: NodeId, _ known: Acquaintances, blocked: Set<NodeId>) -> Bool {
        let member = ExactKey(peer.string)
        return stores.groups.groups().contains { group in
            !group.hasLeft && group.members.contains { ExactKey($0) == member }
                && acceptsGroupPhoto(group.id, decidedBy: nil, known, blocked: blocked)
        }
    }

    /// The user just accepted `peer`, after the write that did it (`onAccepted`, ADR 2026-11.a25p): an accepted request, an
    /// add by link or scan, a verify, or a DM written to them. Their contact request goes, and with the switch on the
    /// answer they wait for goes now:
    /// 1. an answer owed in this process is answered (``answer(_:of:)``);
    /// 2. otherwise, on a session we answer and have sealed nothing on under its current root
    ///    (``QuietSession/owesAnswerOnAccept(_:)``), a restart having lost the debt, our sealed profile goes as its answer
    ///    (``answerOnAccept(_:)``);
    /// 3. with no session at all (a restore) and their request standing, an intro is registered, as any add does
    ///    (``wantIntro(_:)``); the peer has us accepted, so it raises no request there. With no request, nobody added us,
    ///    so an accept of a DM request or a verify sends no intro, as Android's `onAccepted(peer, mayRegister = peer in
    ///    requesters)` sends none (`MeshManager.kt:2333` on its branch). An add by link or scan registers its own.
    ///
    /// Then, whichever step ran, our own seed re-sends held toward the peer while we were quiet toward them go under their
    /// floors (``flushPendingGroupKeys(for:force:)``; the `quiet-ticks` contract §3, revision 7). No seed ack goes here:
    /// the answer confirms the session, and the ack follows the peer's next copy of its seed.
    ///
    /// Steps 1 and 2 are keyed on the session, never on a request, which is the user's view alone: an unmarked init, a
    /// dismissed request and one the cap dropped are answered alike. A session read that fails does nothing more.
    func onAccepted(_ peer: NodeId) {
        onAccepted(peer, restores: true)
    }

    /// ``onAccepted(_:)``; with `restores` false, for a DM written to them (``onAuthoredDm(_:)``), no restore trigger fires.
    func onAccepted(_ peer: NodeId, restores: Bool) {
        guard peer != nodeId else {
            return
        }
        let held = configuration.ratchet ? ratchet.heldSession(of: peer) : nil
        let requested = stores.contactRequests.request(of: peer) != nil
        stores.contactRequests.clear(peer)
        guard configuration.ratchet else {
            return
        }
        // Once the answer below is done, whichever way it went: our own seed re-sends held toward the peer go under their
        // floors, at once rather than at the next trigger (the `quiet-ticks` contract §3, revision 7). No seed ack goes. And
        // entering the keep set locks the peer, so a classical session with it re-roots (the `pqxdh` contract, §8, §9).
        defer {
            flushPendingGroupKeys(for: peer, force: false)
            // The ✓✓ of an abandoned init of ours held apart while we were quiet toward them (the `pqxdh` contract, §9, F2).
            releaseQuietReAcks(of: peer, accepted: true)
            // A reinstalled-node reset held for a peer outside the keep set goes now that it is in (§8, revision 25), after the
            // owed v4 reset, which its marker would otherwise floor (revision 34).
            if restores {
                retryOwedRemnantReset(of: peer, force: true)
                releaseOwedReset(to: peer)
            }
            // The re-root last, as at the pin and in Android's tick: first, its stamp would decline the held reset as "still on
            // its way", after `releaseOwedReset` had taken it, and drop it (§8: never dropped).
            reRootAtOnceIfDue(peer)
        }
        if let debt = presentation.answers.takeDebt(of: peer) {
            answer(debt, of: peer)
            return
        }
        guard let held else {
            return
        }
        switch held {
        case .held(let session) where QuietSession.owesAnswerOnAccept(session):
            answerOnAccept(session)
        case .absent where requested:
            wantIntro(peer)
        case .held, .absent:
            break
        }
    }

    /// The start's replays, the DMs first and then the group frames, and then ``answerAcceptedQuietResponders()``.
    func replayCustodiedAndAnswerAccepted() {
        replayCustodiedRatchetMessages()
        replayCustodiedGroupFrames(in: nil, from: nil)
        answerAcceptedQuietResponders()
    }

    /// At start, the answer every accepted peer is owed on a session we answer and have sealed nothing on under its root
    /// (``QuietSession/owesAnswerOnAccept(_:)``), through ``answerOnAccept(_:)``: a debt held in memory when the process
    /// ended dies with it, and the user's accept came before (`onAcceptanceMoved`'s first pass, `MeshManager.kt:2337-2344`
    /// at knit-next `046b66a05`). The accepted peers are the direct contacts, blocks left out, read in a unit of their own.
    func answerAcceptedQuietResponders() {
        guard configuration.ratchet else {
            return
        }
        let unit = stores.transactor.atomically { () -> [NodeId]? in directContacts().sorted() }
        guard case .committed(let peers) = unit else {
            return
        }
        for peer in peers {
            if case .held(let session)? = ratchet.heldSession(of: peer), QuietSession.owesAnswerOnAccept(session) {
                answerOnAccept(session)
            }
        }
    }

    /// ``onAccepted(_:)`` for the thread `conversationId` the user accepted, when it is a DM: its peer is added back. When it
    /// is a group, the seeds we hold from its members are acknowledged now (``acknowledgeHeldSeeds(in:)``).
    func onAccepted(conversation conversationId: String) {
        if let peer = DirectContacts.dmPeer(conversationId) {
            onAccepted(peer)
            return
        }
        acknowledgeHeldSeeds(in: conversationId)
    }

    /// Our sealed profile, unmarked, as the answer to `session`, one we answer and have sealed nothing on under its root
    /// (``onAccepted(_:)``'s step 2): sealed with the answer's gate, which never starts a session, under a receipt's plan,
    /// which needs no prekey since it never initiates. Sealed, the peer's init is stamped answered, so its next copy meets
    /// the floor, and the fan-out's dedupe is marked. With no `CAP_RATCHET` or bundle pinned yet, the init is owed, unless
    /// a newer one is, so the pin answers it.
    func answerOnAccept(_ session: RatchetEngine.SessionState) {
        let peer = session.peerId
        guard mayAnswer(peer) else {
            return
        }
        guard let own = stores.ownProfile.loadIfReadable() else {
            log.log(.warning, "mesh answer on accept not sent: our profile could not be read")
            return
        }
        let frame = ControlFrame(
            relay: true, sentAt: nil, attachmentHash: own.avatarHash?.string, gate: .answer(ridesOwnFirstContact: false))
        let sealing = sealControl(RatchetOutbound.profile(of: own), to: peer, in: frame) {
            RatchetOutbound.receiptPlan(to: stores.peers.peer(peer), ratchet: true)
        }
        switch sealing {
        case .sealed(let sealed):
            originateSealed(sealed)
            if let eph = session.peerInitEphPub {
                presentation.answers.answered(
                    RatchetAnswers.Init(eph: eph, resetFlagged: false), of: peer, at: clock.monotonicMilliseconds())
            }
            presentation.sealedProfileVersions[peer] = own.version
            presentation.counts.introsAnswered += 1
            log.log(.info, "mesh answered \(peer) on accept as \(sealed.frame.envelope.id)")
        case .unreadable:
            // No `CAP_RATCHET` or bundle pinned yet: owe the init, so the pin that brings them answers it
            // (`answerOnAccept`, `IntroSync.kt:399-405` at knit-next `046b66a05`).
            if let eph = session.peerInitEphPub {
                presentation.answers.oweIfAbsent(
                    RatchetAnswers.Init(eph: eph, resetFlagged: false), to: peer, now: clock.monotonicMilliseconds())
            }
        case .declined, .quiet, .unsealable, .failed, .joined:
            log.log(.info, "mesh answer to \(peer) on accept not sent: \(sealing)")
        }
    }

    // MARK: Requests

    /// Records a contact request from `sender`, whose marked intro with init ephemeral `initEph` opened under the live era
    /// and committed at `now` (the `one-sided-adds` contract §5): never from us (whom ``Acquaintances/knows(_:)`` counts),
    /// someone accepted or blocked, or an init the user dismissed. The same init standing changes nothing; a new init from
    /// a sender with a request standing replaces it silently (Android's `REPLACED`); only a request raised where none stood
    /// is announced
    /// (``MeshEvent/contactRequested(_:)``). Read and written in one unit of its own, so a store that cannot answer records
    /// nothing; such a request returns with the intro's next copy, within 20 hours.
    func recordContactRequest(from sender: NodeId, initEph: [UInt8], now: Int64) {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let unit = stores.transactor.atomically { () -> Bool? in
            let requests = stores.contactRequests
            let known = stores.blocks.blockedNodeIds().contains(sender) || Acquaintances(reading: self).knows(sender)
            guard !known, !requests.isDismissed(sender, initEph: initEph) else {
                return false
            }
            let standing = requests.request(of: sender)
            guard standing?.initEph != initEph else {
                return false
            }
            // A new init keeps the first-seen stamp and marks the row replaced, which the cap drops first (Android's
            // security review, ADR 2026-11.a25p).
            requests.record(
                ContactRequest(peer: sender, firstSeenAt: standing?.firstSeenAt ?? now, initEph: initEph, replaced: standing != nil))
            return standing == nil
        }
        guard case .committed(let raised) = unit else {
            log.log(.warning, "mesh contact request not recorded: a store failed")
            return
        }
        if raised {
            log.log(.info, "mesh contact request from \(sender)")
            events.append(.contactRequested(sender))
        }
    }

    /// Dismisses `peer`'s contact request (the `one-sided-adds` contract §5): it goes, and the intro that raised it never
    /// raises it again; a new init from them, after a reinstall or a reset, raises a new one. Nothing is sent: the answer
    /// stays held.
    public func dismissContactRequest(_ peer: NodeId) {
        stores.contactRequests.dismiss(peer, at: clock.wallMilliseconds())
    }

    /// Marks `peer` verified from a code the user scanned on their profile, which adds them (the `one-sided-adds` contract
    /// §2): verified, then the intro registered and their key asked for, as an add by link does. Nothing for a peer with no
    /// key pinned, which has nothing to verify.
    public func verifyFromScan(_ peer: NodeId) {
        guard peer != nodeId, stores.peers.peer(peer) != nil else {
            return
        }
        setVerified(peer, true)
        // `setVerified` answers nothing when they were verified already, so the accept's hook runs here too: it is a no-op
        // when nothing is owed.
        onAccepted(peer)
        wantIntro(peer)
        requestKey(peer)
    }
}
