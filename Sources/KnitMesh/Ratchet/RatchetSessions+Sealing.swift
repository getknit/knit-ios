public import KnitCrypto
import KnitStore
import KnitWire

extension RatchetSessions {
    /// A reset's plaintext, always the named layout: `MessageContent(body = "", ctl = CTL_SESSION_RESET)`
    /// (`InboundPipeline.kt:1927`), which makes the peer re-seal its recent unacked DMs to us and re-send its group seeds.
    public static let resetPlaintext = MessageContent(body: "", ctl: MessageContent.Control.sessionReset).encoded

    /// The post-quantum re-root's plaintext (the `pqxdh` contract, §9): `CTL_PQ_ROOT` and no other field, the named layout v4
    /// seals. It asks nothing of the peer: the replacement it rides is all.
    public static let pqRootPlaintext = MessageContent(body: "", ctl: MessageContent.Control.pqRoot).encoded

    /// A session an initiation started, and its first send epoch.
    typealias Initiated = RatchetEngine.Initiation

    /// What a seal is asked for, the same for a DM and a reset: the plaintext in every layout it is offered in, since the
    /// session row picks the scheme inside the unit (the `pqxdh` contract, §6, revision 1).
    struct SealRequest {
        let plaintext: SealPlaintext
        let aad: [UInt8]
        let prekey: PeerPrekey?
        let now: Int64
    }

    /// Seals one DM to `peer`, the pinned bundle whose node id is the peer's, starting a session by X3DH against its
    /// verified `prekey` on first use (`sealDm`, `RatchetSessions.kt:223-277`). The advanced chain, and any epoch the seal
    /// or the initiation minted, are persisted before the envelope is answered: a frame that left with its chain lost
    /// would have the next seal reuse its message key.
    ///
    /// `plaintext` offers the compact layout, `MessageContentV2`, for a peer whose pinned profile carries `CAP_CRYPTO_V3`
    /// (``CryptoScheme``), and the named one always. The session row picks among them inside the unit
    /// (``RatchetEngine/sealScheme(_:compactOffered:)``): v4, named, while our own post-quantum init is unconfirmed,
    /// whatever is offered, then v3 when the compact form is, else v2. A v3 or v4 envelope carries an empty nonce, so a
    /// build before it decodes and carries it.
    ///
    /// A session started here is post-quantum when this phone is ready toward the peer, as the reader it was built with
    /// answers inside the unit (the `pqxdh` contract, §7): no session and ready, v4.
    ///
    /// `confirmedOnly` seals only under a session the unit reads as confirmed, and otherwise answers
    /// ``Sealing/unavailable`` with nothing changed (`sealDmTagged`'s `confirmedOnly`, `RatchetSessions.kt:367-379` at
    /// knit-next `cad69c77b`): decided here, inside the seal's own unit, never by a caller's read before it. A ctl 11 asks
    /// it, so it never starts a session and never rides our own unanswered init or reset, an unflagged copy of which would
    /// put the peer in its hour-long floor (knit-next #90, knit-next ADR 2026-10.j67x; ADR 2026-11.prsp).
    public func sealDm(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: SealPlaintext,
        aad: [UInt8],
        now: Int64,
        confirmedOnly: Bool = false
    ) -> Answer<Sealing> {
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now)
        return seal(request, to: peer, gate: confirmedOnly ? .confirmedOnly : .any)
    }

    /// Seals a ctl that answers the peer, a ✓✓ for a DM we already hold, only under a session the peer already holds: one we
    /// hold as responder, or ours once it was answered (`sealAnswer`, knit-next `RatchetSessions.kt:413-437` at `989abec66`,
    /// its `927eeba98`). Decided here, inside the seal's own unit, never by a caller's read before it. With no session it
    /// starts none, whatever `prekey` says, and under our own unanswered init it answers ``Sealing/declined`` with nothing
    /// changed (``declinesOwnInit(_:ridesOwnFirstContact:)``), which its caller holds and never sends in another form.
    /// Under a session it may seal, a seal that still fails answers ``Sealing/unavailable`` or ``Sealing/refusedKey``, as
    /// ``sealDm(to:prekey:plaintext:aad:now:confirmedOnly:)`` does (`CannotSeal`).
    ///
    /// `ridesOwnFirstContact` is the exists-gate's re-ack alone: it may ride our own first-contact init, which carries an
    /// init the peer already has in custody and starts no race (ADR 2026-10.8hn6's rule 5), never our reset.
    public func sealAnswer(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: SealPlaintext,
        aad: [UInt8],
        now: Int64,
        ridesOwnFirstContact: Bool = false
    ) -> Answer<Sealing> {
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now)
        return seal(request, to: peer, gate: .answer(ridesOwnFirstContact: ridesOwnFirstContact))
    }

    /// Seals one of our own unprompted ctls to `peer`: a delivery tick for a room post or a group message, a seed's ack, a
    /// key request (the `quiet-ticks` contract §2-§3; knit-ios #66, knit-next #377). As
    /// ``sealDm(to:prekey:plaintext:aad:now:confirmedOnly:)`` does, a session with no row is started from `prekey`, but
    /// under a quiet responder session (``QuietSession/quietToward(_:accepts:)``) toward a peer `accepts` says the user has not
    /// accepted, it answers ``Sealing/quiet`` with nothing changed: such a seal would confirm the peer's init and end our
    /// quiet, so the answer gate (ADR 2026-11.a25p) would pass with no act of the user's. Decided here, inside the seal's own
    /// unit, from the row the seal would use. `accepts` reads the engine's stores inside that unit, so a read that fails fails
    /// it, and it is asked only when the row held is quiet. A stale yes costs at most one seal; `sendEpoch` only rises.
    public func sealTick( // swiftlint:disable:this function_parameter_count - `sealDm`'s request, and its gate's read
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: SealPlaintext,
        aad: [UInt8],
        now: Int64,
        accepts: () -> Bool
    ) -> Answer<Sealing> {
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now)
        // The read is used only inside this call's unit; the optional parameter merely lets the other gates pass none.
        return withoutActuallyEscaping(accepts) { accepts in
            seal(request, to: peer, gate: .tick, accepts: accepts)
        }
    }

    /// Whether an answer's seal declines under `held`, a session we hold: only while our own init is unanswered, and with
    /// `ridesOwnFirstContact` only while that init is a reset's, re-rooted, marked or an after-wipe one, its stamp set
    /// (`declinesOwnInit`, knit-next `RatchetSessions.kt:438-451` at `989abec66`). A plain first seal's init leaves
    /// `lastResetSentAt` 0, and so does a race-kept winner's: nothing on the row tells the two apart, and declining both
    /// would turn rule 5 off again.
    static func declinesOwnInit(_ held: RatchetEngine.SessionState, ridesOwnFirstContact: Bool) -> Bool {
        held.weAreInitiator && !held.confirmed && (!ridesOwnFirstContact || held.lastResetSentAt > 0)
    }

    /// What a DM seal may ride: anything, a session `sealDm` would start included; a confirmed session alone (a ctl 11's);
    /// a session the peer holds (an answer's); or anything but a quiet responder toward a peer not accepted (a tick's or
    /// the group machinery's, ``sealTick(to:prekey:plaintext:aad:now:accepts:)``).
    enum SealGate: Equatable {
        case any
        case confirmedOnly
        case answer(ridesOwnFirstContact: Bool)
        case tick
    }

    /// What `gate` answers, with nothing changed, under the session `held`, or `nil` when the seal may go on: a confirmed-only
    /// seal finds no confirmed session (``Sealing/unavailable``), an answer's no session the peer holds
    /// (``Sealing/declined``), or a tick's a quiet responder toward a peer `accepts` refuses (``Sealing/quiet``). `accepts`
    /// is asked by the tick's gate alone, and only of a quiet session; the other gates pass none, and a tick's gate given
    /// none reads every peer as accepted.
    static func refusal(by gate: SealGate, held: RatchetEngine.SessionState?, accepts: (() -> Bool)?) -> Sealing? {
        switch gate {
        case .any:
            return nil
        case .tick:
            return accepts.map { QuietSession.quietToward(held, accepts: $0) } == true ? .quiet : nil
        case .confirmedOnly:
            return held?.confirmed == true ? nil : .unavailable
        case .answer(let rides):
            guard let held, !declinesOwnInit(held, ridesOwnFirstContact: rides) else {
                return .declined
            }
            return nil
        }
    }

    /// ``sealDm(to:prekey:plaintext:aad:now:confirmedOnly:)``, ``sealAnswer(to:prekey:plaintext:aad:now:ridesOwnFirstContact:)``
    /// and ``sealTick(to:prekey:plaintext:aad:now:accepts:)``, gated by `gate` on the session the unit reads, `accepts`
    /// read inside the unit for the tick's gate.
    private func seal(
        _ request: SealRequest, to peer: PublicKeyBundle, gate: SealGate, accepts: (() -> Bool)? = nil
    ) -> Answer<Sealing> {
        let (prekey, now) = (request.prekey, request.now)
        var unsealed = Sealing.unavailable
        var settlement = Settlement.unchanged(peer.nodeId)
        let unit = transactor.atomically { () -> Sealing? in
            let held = store.session(peer.nodeId).map(RatchetRecords.session)
            if let refusal = Self.refusal(by: gate, held: held, accepts: accepts) {
                unsealed = refusal
                return nil
            }
            do {
                var initiation: RatchetEngine.Initiation?
                if held == nil {
                    switch try start(toward: peer, prekey: prekey, now: now) {
                    case .started(let started):
                        initiation = started
                    case .refused(let refusal):
                        unsealed = refusal ?? unsealed
                        return nil
                    }
                }
                guard let session = initiation?.session ?? held,
                    let sealed = try commitSeal(session, minted: initiation?.epoch, request: request, stamp: nil)
                else {
                    return nil
                }
                // The first seal under a session we answer ends its quiet: its anchor is now one the identity's item keeps
                // (ADR 2026-10.wcex, amended by ADR 2026-11.a25p), read off the row this unit already holds.
                settlement.keepsAnchor = QuietSession.anchorKept(by: sealed.session, over: held)
                // Our own v4 init minted by this seal counts once it commits (the `pqxdh` contract, §10).
                settlement.pqRoot = initiation?.session.pq.postQuantum == true
                // The tag of the root this seal committed under, out of its own result (ADR 2026-10.8hn6).
                return .sealed(Self.envelope(sealed), rootTag: RatchetCrypto.rootTag(sealed.session.root))
            } catch {
                unsealed = .refusedKey
                refused(peer.nodeId, error)
                return nil
            }
        }
        return answer(unit, settlement: settlement, otherwise: unsealed)
    }

    /// What a seal with no session held starts: an initiation, or a refusal that leaves the unit untouched (`nil` for
    /// ``Sealing/unavailable``).
    private enum Start {
        case started(RatchetEngine.Initiation)
        case refused(Sealing?)
    }

    /// The session a seal with none held starts toward `peer` from its verified `prekey`, as the post-quantum target read in
    /// this unit allows (the `pqxdh` contract, §7, §8): v4 toward a ready peer, classical toward one neither ready nor locked,
    /// and nothing toward a locked peer this phone is not ready toward (``Sealing/waitsForPostQuantum``), never a classical
    /// init or v1. A tick or a key request starts one as any seal does, accepted peer or not, as the `quiet-ticks` contract
    /// pins and Android does (§7 as written).
    private func start(toward peer: PublicKeyBundle, prekey: PeerPrekey?, now: Int64) throws(RatchetCryptoError) -> Start {
        guard let prekey else {
            return .refused(nil)
        }
        switch pqTarget(peer.nodeId, now) {
        case .waiting:
            return .refused(.waitsForPostQuantum)
        case .ready(let kem):
            return .started(try initiate(toward: peer, prekey, kem: kem, now: now))
        case .classical:
            return .started(try initiate(toward: peer, prekey, kem: nil, now: now))
        }
    }

    /// Seals a session reset toward `peer`, the marker ``resetPlaintext`` names, unless the peer would refuse it
    /// (`sealResetDm`, `RatchetSessions.kt:313-384`, knit-next ADR 2026-09.qerd): ``RatchetResetPolicy/plan(for:prekeyId:now:cause:answeredAt:replacedAt:readyKpkid:)``
    /// decides from the session held, its persisted `lastResetSentAt`, when the peer answered our own init, and when it took
    /// one as a replacement.
    ///
    /// - A re-root is a fresh X3DH init replacing the session, flagged `FLAG_RESET`, the old root draining as `prevRoot` for
    ///   48 h. Toward a classical peer our numbering restarts at 1 and our receive state goes with the era (knit-next ADR
    ///   027); toward a post-quantum peer (``pqPeer``) it numbers past every epoch held and keeps it (revision 22, F1).
    /// - A mark is the marker sealed under the session held, its header flagged only while an init rides, the one place a
    ///   receiver reads the flag.
    ///
    /// Every reset seals the named layout, v2, the most compatible form toward a peer that may have reinstalled
    /// (`RatchetSessions.kt:471-492`), but v4 whenever the row's init is post-quantum (the `pqxdh` contract, §7, revision 1):
    /// a re-root toward a peer this phone is ready toward mints a v4 init, and a mark under our own pending v4 init goes v4.
    /// Either way `FLAG_RESET` is bound before the AEAD. It stamps `lastResetSentAt`, on the row and in memory. `plaintext`
    /// is ``resetPlaintext`` but for a test.
    public func sealResetDm(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        cause: RatchetResetPolicy.Cause = .onDemand
    ) -> Answer<ResetSealing> {
        guard let prekey else {
            return .settled(.noPrekey)
        }
        var request = SealRequest(plaintext: SealPlaintext(named: plaintext), aad: aad, prekey: prekey, now: now)
        var unsealed = ResetSealing.noPrekey
        var settlement = Settlement.unchanged(peer.nodeId)
        let unit = transactor.atomically { () -> ResetSealing? in
            let held = store.session(peer.nodeId).map(RatchetRecords.session)
            let target = pqTarget(peer.nodeId, now)
            let plan = resetPlan(for: held, toward: peer.nodeId, prekey: prekey, target: target, cause: cause, now: now)
            if case .decline(let reason) = plan.action {
                unsealed = .declined(reason: reason, plan: plan)
                return nil
            }
            do {
                let stamp = cause == .pqRoot ? ResetStamp.pqRoot(now) : .reset(now)
                // A re-root over our own pending classical reset asks what that reset asked (§9, revisions 18 and 37): it
                // carries `CTL_SESSION_RESET`, so the peer runs its reset arm, the day's re-seal and the seed flush, whatever
                // the previous-root slot holds, so a restore's after-wipe mark on a pending first contact asks it too.
                if cause == .pqRoot, let held, RatchetResetPolicy.isPendingClassicalReset(held) {
                    request = SealRequest(plaintext: SealPlaintext(named: Self.resetPlaintext), aad: aad, prekey: prekey, now: now)
                }
                guard let reset = try sealReset(plan, held: held, to: peer, prekey: prekey, kem: target.kem, request: request, stamp: stamp)
                else {
                    return nil
                }
                settlement = .reset(to: peer.nodeId, at: now, reRooted: reset.reRooted, unreadable: cause != .pqRoot)
                settlement.pqRoot = reset.reRooted && reset.sealed.session.pq.postQuantum
                // A reset sealed by a quiet responder ends its quiet, re-root or mark: the peer may adopt it, so the init we
                // left is kept, or a reinstall would rebuild that root afresh (ADR 2026-10.wcex, amended by ADR 2026-11.a25p).
                if let held, !QuietSession.keepsAnchor(held) {
                    settlement.keepsAnchor = held.peerInitEphPub
                }
                // The flag rides only with an init, the one place a receiver reads it (`RatchetSessions.kt:436`): the engine set
                // it on the header before the AEAD, which v4 binds.
                return .sealed(Self.envelope(reset.sealed), plan: plan)
            } catch {
                unsealed = .refusedKey
                refused(peer.nodeId, error)
                return nil
            }
        }
        return answer(unit, settlement: settlement, otherwise: unsealed)
    }

    /// A session started toward `peer` from its verified `prekey`, post-quantum while this phone is ready toward it, as the
    /// reader answers inside the caller's unit (the `pqxdh` contract, §7).
    private func initiate(
        toward peer: PublicKeyBundle, _ prekey: PeerPrekey, kem: RatchetEngine.PeerKemKey?, now: Int64
    ) throws(RatchetCryptoError) -> Initiated {
        try engine.initiate(peerId: peer.nodeId, identity: identity, peerIdentity: peer, peerPrekey: prekey, peerKem: kem, now: now)
    }

    /// The reset `plan` decided, sealed and committed inside the caller's unit: the marker under the session `held`
    /// (`markReset`, `RatchetSessions.kt:424-438`), or a fresh initiation replacing it (`reRoot`, `:440-469`), which keeps
    /// the old root draining for 48 h and, toward a classical peer, purges our receive state with the era we leave. `nil`
    /// when the engine will not seal under the session held.
    ///
    /// Over our own reset, still unanswered and still draining the root it replaced (``pendingResetInit(_:)``), a re-root
    /// keeps that drained root in the slot, with its role, and restarts its 48 h: the one root the peer is provably on, and
    /// the one it still drains if it did adopt the first reset. The first reset's root goes, since the peer may never have
    /// derived it; an answer sealed under it is lost, and the peer adopts the second reset under its one-minute floor
    /// (`reRoot`, knit-next `RatchetSessions.kt:750-786` at `f018bc8ce`, its ADR 2026-10.j67x's rule 3). The drain restarts on
    /// each such re-root, uncapped: the reset floors bound the chain.
    ///
    /// With `kem`, the peer's KEM prekey while this phone is ready toward it, the re-root's init is post-quantum, v4 (the
    /// `pqxdh` contract, §7). The drained slot's post-quantum kind follows the root it keeps: the held drained root's when
    /// that is what stays, else the held root's (crypto's phase 3 design pass).
    private func sealReset( // swiftlint:disable:this function_parameter_count - the plan, the row, both prekeys and the stamp
        _ plan: RatchetResetPolicy.Plan,
        held: RatchetEngine.SessionState?,
        to peer: PublicKeyBundle,
        prekey: PeerPrekey,
        kem: RatchetEngine.PeerKemKey?,
        request: SealRequest,
        stamp: ResetStamp
    ) throws(RatchetCryptoError) -> (sealed: RatchetEngine.SealResult, reRooted: Bool)? {
        if plan.action == .mark, let held {
            return try commitSeal(held, minted: nil, request: request, stamp: stamp).map { (sealed: $0, reRooted: false) }
        }
        // A re-root keeps the old root readable while it drains (the `pqxdh` contract, §9, revisions 15 and 18): its epochs
        // number on past every local epoch still held for the peer, a drained root's too (a re-root over our own unanswered
        // reset keeps the older root, which the reset renumbered from 1), and our receive state stays. So does a reset toward a
        // post-quantum peer (revision 22, F1; Android's `keepsEras`), which may have locked us and keep sealing on the root it
        // replaced, against our old epochs. A classical peer's reset restarts at 1 and purges (knit-next ADR 027).
        let reRoot: Bool
        if case .pqRoot = stamp {
            reRoot = true
        } else {
            reRoot = false
        }
        let keepsEras = reRoot || pqPeer(peer.nodeId)
        let heldEpochs = max(held?.sendEpoch ?? 0, store.records(of: peer.nodeId).localEpochs.map(\.epoch).max() ?? 0)
        let initiation = try engine.initiate(
            peerId: peer.nodeId,
            identity: identity,
            peerIdentity: peer,
            peerPrekey: prekey,
            peerKem: kem,
            afterEpoch: keepsEras ? heldEpochs : 0,
            now: request.now
        )
        var fresh = initiation.session
        if let held, Self.pendingResetInit(held) != nil, held.prevRootExpiresAt > request.now {
            fresh.prevRoot = held.prevRoot
            fresh.prevRootWeAreInitiator = held.prevRootWeAreInitiator
            fresh.pq.previousPostQuantum = held.pq.previousPostQuantum
        } else {
            fresh.prevRoot = held?.root
            fresh.prevRootWeAreInitiator = held?.weAreInitiator ?? false
            fresh.pq.previousPostQuantum = held?.pq.postQuantum ?? false
        }
        fresh.prevRootExpiresAt = held == nil ? 0 : request.now &+ RatchetEngine.previousRootMilliseconds
        // Our own undecryptable floor outlives the root it was stamped under: a re-root stamps no new one (§9), so the last
        // reset's stays on the row, as Android's does (`dmV4`'s `reRootOverOwnReset`, step 10), and a restart cannot reopen
        // the floor early. A reset's own stamp overwrites it in `commitSeal`.
        fresh.lastUnreadableResetAt = held?.lastUnreadableResetAt ?? 0
        // Our reset is no race lost: whatever the slot holds now is never ours to reclaim, the drained root included, since a
        // reset over our own first contact's lost race abandons that init for good (`:771-774`, knit-next ADR 2026-10.4mjm).
        fresh.prevRootOwnInitAt = nil
        // A reset abandons our receive side with the root, as the peer drops its rows when it adopts this init
        // (`RatchetSessions.kt:459-463`); since the root tag this is hygiene. A re-root keeps it, and so does a reset toward a
        // post-quantum peer: the peer's frames on the old root still on their way open there, on chains tagged with it.
        if !keepsEras {
            store.purgeReceiveState(peer.nodeId)
        }
        return try commitSeal(fresh, minted: initiation.epoch, request: request, stamp: stamp).map { (sealed: $0, reRooted: true) }
    }

    /// The init ephemeral of our own reset, still unanswered, over a root it replaced; `nil` for every other session
    /// (`pendingResetInit`, knit-next `RatchetSessions.kt:1040-1068` at `f018bc8ce`, its ADR 2026-10.j67x). Read off the row
    /// alone: we initiated, nobody has answered, so the init still rides, the init was minted by a reset's re-root
    /// (`lastResetSentAt == establishedAt`: `initiate` stamps the one and the re-root the other with the same `now`, a plain
    /// first seal leaves the reset stamp 0, and a mark stamps it past the init), and the re-root kept a root to drain. A reset
    /// from no session has no `prevRoot` and is not one. The re-root's slot rule reads it, and so do the spool scopes of such
    /// a reset (j67x's rule 1, ``exports(_:)`` and ``dmScopes(now:)``).
    static func pendingResetInit(_ session: RatchetEngine.SessionState) -> [UInt8]? {
        guard session.weAreInitiator, !session.confirmed, session.prevRoot != nil, session.lastResetSentAt > 0,
            session.lastResetSentAt == session.establishedAt
        else {
            return nil
        }
        return session.initEphPub
    }

    /// Logs a seal toward `peer` that X25519 refused a key for (`refusedAsNull`, knit-next `RatchetSessions.kt:508-526` at
    /// `4f3cd995`, #172): a peer can sign a low-order point as its prekey, or publish one as its identity key. The seal
    /// answers ``Sealing/refusedKey`` with nothing persisted, so its caller takes the fallback it takes without a prekey. So
    /// does a KEM prekey the encapsulation refuses (the `pqxdh` contract, §6), which the error names; never the key. At info,
    /// since it names the peer (knit-ios #56).
    private func refused(_ peer: NodeId, _ error: any Error) {
        log.log(.info, "mesh cannot seal to \(peer): a peer key was refused (\(error))")
    }

    /// The envelope a seal goes out in (`RatchetSessions.kt:260-276`, `:472-492`): the version of the scheme the row picked,
    /// and the header as the engine sealed it, a reset's flag included, since v3 and v4 bind it. `nonce` and `keys` are
    /// written empty for v3 and v4, never left out, so every shipped build still decodes and carries it (the `pqxdh`
    /// contract, §6).
    static func envelope(_ sealed: RatchetEngine.SealResult) -> EncEnvelope {
        EncEnvelope(version: sealed.scheme.envelopeVersion, nonce: sealed.nonce ?? [], ct: sealed.ct, keys: [], ratchet: sealed.header)
    }
}
