public import KnitCrypto
import KnitStore
import KnitWire

extension RatchetSessions {
    /// A reset's plaintext, always the named v2 form: `MessageContent(body = "", ctl = CTL_SESSION_RESET)`
    /// (`InboundPipeline.kt:1927`), which makes the peer re-seal its recent unacked DMs to us and re-send its group seeds.
    public static let resetPlaintext = MessageContent(body: "", ctl: MessageContent.Control.sessionReset).encoded

    /// What a seal is asked for, the same for a DM and a reset.
    struct SealRequest {
        let plaintext: [UInt8]
        let aad: [UInt8]
        let prekey: PeerPrekey?
        let now: Int64
        let v3: Bool
    }

    /// Seals one DM to `peer`, the pinned bundle whose node id is the peer's, starting a session by X3DH against its
    /// verified `prekey` on first use (`sealDm`, `RatchetSessions.kt:223-277`). The advanced chain, and any epoch the seal
    /// or the initiation minted, are persisted before the envelope is answered: a frame that left with its chain lost
    /// would have the next seal reuse its message key.
    ///
    /// `v3` seals the compact form, for a peer whose pinned profile carries `CAP_CRYPTO_V3` (``CryptoScheme``), with
    /// `plaintext` already laid out for it, `MessageContentV2`; the envelope still carries an empty nonce, so a build
    /// before v3 decodes and carries it.
    ///
    /// `confirmedOnly` seals only under a session the unit reads as confirmed, and otherwise answers
    /// ``Sealing/unavailable`` with nothing changed (`sealDmTagged`'s `confirmedOnly`, `RatchetSessions.kt:367-379` at
    /// knit-next `cad69c77b`): decided here, inside the seal's own unit, never by a caller's read before it. A ctl 11 asks
    /// it, so it never starts a session and never rides our own unanswered init or reset, an unflagged copy of which would
    /// put the peer in its hour-long floor (knit-next #90, knit-next ADR 2026-10.j67x; ADR 2026-11.prsp).
    public func sealDm(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        v3: Bool = false,
        confirmedOnly: Bool = false
    ) -> Answer<Sealing> {
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now, v3: v3)
        return seal(request, to: peer, gate: confirmedOnly ? .confirmedOnly : .any)
    }

    /// Seals a ctl that answers the peer, a ✓✓ for a DM we already hold, only under a session the peer already holds: one we
    /// hold as responder, or ours once it was answered (`sealAnswer`, knit-next `RatchetSessions.kt:413-437` at `989abec66`,
    /// its `927eeba98`). Decided here, inside the seal's own unit, never by a caller's read before it. With no session it
    /// starts none, whatever `prekey` says, and under our own unanswered init it answers ``Sealing/declined`` with nothing
    /// changed (``declinesOwnInit(_:ridesOwnFirstContact:)``), which its caller holds and never sends in another form.
    /// Under a session it may seal, a seal that still fails answers ``Sealing/unavailable`` or ``Sealing/refusedKey``, as
    /// ``sealDm(to:prekey:plaintext:aad:now:v3:confirmedOnly:)`` does (`CannotSeal`).
    ///
    /// `ridesOwnFirstContact` is the exists-gate's re-ack alone: it may ride our own first-contact init, which carries an
    /// init the peer already has in custody and starts no race (ADR 2026-10.8hn6's rule 5), never our reset.
    public func sealAnswer(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        v3: Bool = false,
        ridesOwnFirstContact: Bool = false
    ) -> Answer<Sealing> {
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now, v3: v3)
        return seal(request, to: peer, gate: .answer(ridesOwnFirstContact: ridesOwnFirstContact))
    }

    /// Seals one of our own unprompted ctls to `peer`: a delivery tick for a room post or a group message, a seed's ack, a
    /// key request (the `quiet-ticks` contract §2-§3; knit-ios #66, knit-next #377). As
    /// ``sealDm(to:prekey:plaintext:aad:now:v3:confirmedOnly:)`` does, a session with no row is started from `prekey`, but
    /// under a quiet responder session (``QuietSession/quietToward(_:accepts:)``) toward a peer `accepts` says the user has not
    /// accepted, it answers ``Sealing/quiet`` with nothing changed: such a seal would confirm the peer's init and end our
    /// quiet, so the answer gate (ADR 2026-11.a25p) would pass with no act of the user's. Decided here, inside the seal's own
    /// unit, from the row the seal would use. `accepts` reads the engine's stores inside that unit, so a read that fails fails
    /// it, and it is asked only when the row held is quiet. A stale yes costs at most one seal; `sendEpoch` only rises.
    public func sealTick( // swiftlint:disable:this function_parameter_count - `sealDm`'s request, and its gate's read
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        v3: Bool = false,
        accepts: () -> Bool
    ) -> Answer<Sealing> {
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now, v3: v3)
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
    /// the group machinery's, ``sealTick(to:prekey:plaintext:aad:now:v3:accepts:)``).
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

    /// ``sealDm(to:prekey:plaintext:aad:now:v3:confirmedOnly:)``, ``sealAnswer(to:prekey:plaintext:aad:now:v3:ridesOwnFirstContact:)``
    /// and ``sealTick(to:prekey:plaintext:aad:now:v3:accepts:)``, gated by `gate` on the session the unit reads, `accepts`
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
                    guard let prekey else {
                        return nil
                    }
                    initiation = try engine.initiate(
                        peerId: peer.nodeId, identity: identity, peerIdentity: peer, peerPrekey: prekey, now: now)
                }
                guard let session = initiation?.session ?? held,
                    let sealed = try commitSeal(session, minted: initiation?.epoch, request: request, resetAt: nil)
                else {
                    return nil
                }
                // The first seal under a session we answer ends its quiet: its anchor is now one the identity's item keeps
                // (ADR 2026-10.wcex, amended by ADR 2026-11.a25p), read off the row this unit already holds.
                settlement.keepsAnchor = QuietSession.anchorKept(by: sealed.session, over: held)
                let version = request.v3 ? EncEnvelope.Version.compactRatchet : EncEnvelope.Version.ratchet
                // The tag of the root this seal committed under, out of its own result (ADR 2026-10.8hn6).
                return .sealed(
                    Self.envelope(sealed, version: version, flags: sealed.header.flags), rootTag: RatchetCrypto.rootTag(sealed.session.root)
                )
            } catch {
                unsealed = .refusedKey
                refused(peer.nodeId, error)
                return nil
            }
        }
        return answer(unit, settlement: settlement, otherwise: unsealed)
    }

    /// Seals a session reset toward `peer`, the marker ``resetPlaintext`` names, unless the peer would refuse it
    /// (`sealResetDm`, `RatchetSessions.kt:313-384`, knit-next ADR 2026-09.qerd): ``RatchetResetPolicy/plan(for:prekeyId:now:cause:answeredAt:replacedAt:)``
    /// decides from the session held, its persisted `lastResetSentAt`, when the peer answered our own init, and when it took
    /// one as a replacement.
    ///
    /// - A re-root is a fresh X3DH init replacing the session, flagged `FLAG_RESET`: our numbering restarts at 1, so its
    ///   first epoch replaces the dead era's key of that number (knit-next ADR 027), the old root drains as `prevRoot` for
    ///   48 h, and our receive state goes with the era we leave.
    /// - A mark is the marker sealed under the session held, its header flagged only while an init rides, the one place a
    ///   receiver reads the flag.
    ///
    /// Every reset seals v2, the most compatible form toward a peer that may have reinstalled (`RatchetSessions.kt:471-492`),
    /// and stamps `lastResetSentAt`, on the row and in memory. `plaintext` is ``resetPlaintext`` but for a test.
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
        let request = SealRequest(plaintext: plaintext, aad: aad, prekey: prekey, now: now, v3: false)
        var unsealed = ResetSealing.noPrekey
        var settlement = Settlement.unchanged(peer.nodeId)
        let unit = transactor.atomically { () -> ResetSealing? in
            let held = store.session(peer.nodeId).map(RatchetRecords.session)
            let plan = RatchetResetPolicy.plan(
                for: held,
                prekeyId: prekey.id,
                now: now,
                cause: cause,
                answeredAt: confirmedAt[peer.nodeId],
                replacedAt: replacedAt[peer.nodeId]
            )
            if case .decline(let reason) = plan.action {
                unsealed = .declined(reason: reason, plan: plan)
                return nil
            }
            do {
                guard let reset = try sealReset(plan, held: held, to: peer, prekey: prekey, request: request) else {
                    return nil
                }
                settlement = .reset(to: peer.nodeId, at: now, reRooted: reset.reRooted)
                // A reset sealed by a quiet responder ends its quiet, re-root or mark: the peer may adopt it, so the init we
                // left is kept, or a reinstall would rebuild that root afresh (ADR 2026-10.wcex, amended by ADR 2026-11.a25p).
                if let held, !QuietSession.keepsAnchor(held) {
                    settlement.keepsAnchor = held.peerInitEphPub
                }
                // The flag rides only with an init, the one place a receiver reads it (`RatchetSessions.kt:436`).
                let flags = reset.sealed.header.initial == nil ? 0 : RatchetHeader.resetFlag
                return .sealed(Self.envelope(reset.sealed, version: EncEnvelope.Version.ratchet, flags: flags), plan: plan)
            } catch {
                unsealed = .refusedKey
                refused(peer.nodeId, error)
                return nil
            }
        }
        return answer(unit, settlement: settlement, otherwise: unsealed)
    }

    /// The reset `plan` decided, sealed and committed inside the caller's unit: the marker under the session `held`
    /// (`markReset`, `RatchetSessions.kt:424-438`), or a fresh initiation replacing it (`reRoot`, `:440-469`), which keeps
    /// the old root draining for 48 h and purges our receive state with the era we leave. `nil` when the engine will not
    /// seal under the session held.
    ///
    /// Over our own reset, still unanswered and still draining the root it replaced (``pendingResetInit(_:)``), a re-root
    /// keeps that drained root in the slot, with its role, and restarts its 48 h: the one root the peer is provably on, and
    /// the one it still drains if it did adopt the first reset. The first reset's root goes, since the peer may never have
    /// derived it; an answer sealed under it is lost, and the peer adopts the second reset under its one-minute floor
    /// (`reRoot`, knit-next `RatchetSessions.kt:750-786` at `f018bc8ce`, its ADR 2026-10.j67x's rule 3). The drain restarts on
    /// each such re-root, uncapped: the reset floors bound the chain.
    private func sealReset(
        _ plan: RatchetResetPolicy.Plan,
        held: RatchetEngine.SessionState?,
        to peer: PublicKeyBundle,
        prekey: PeerPrekey,
        request: SealRequest
    ) throws(RatchetCryptoError) -> (sealed: RatchetEngine.SealResult, reRooted: Bool)? {
        if plan.action == .mark, let held {
            return try commitSeal(held, minted: nil, request: request, resetAt: request.now).map { (sealed: $0, reRooted: false) }
        }
        let initiation = try engine.initiate(
            peerId: peer.nodeId, identity: identity, peerIdentity: peer, peerPrekey: prekey, now: request.now)
        var fresh = initiation.session
        if let held, Self.pendingResetInit(held) != nil, held.prevRootExpiresAt > request.now {
            fresh.prevRoot = held.prevRoot
            fresh.prevRootWeAreInitiator = held.prevRootWeAreInitiator
        } else {
            fresh.prevRoot = held?.root
            fresh.prevRootWeAreInitiator = held?.weAreInitiator ?? false
        }
        fresh.prevRootExpiresAt = held == nil ? 0 : request.now &+ RatchetEngine.previousRootMilliseconds
        // Our reset is no race lost: whatever the slot holds now is never ours to reclaim, the drained root included, since a
        // reset over our own first contact's lost race abandons that init for good (`:771-774`, knit-next ADR 2026-10.4mjm).
        fresh.prevRootOwnInitAt = nil
        // Abandon our receive side with the root, as the peer drops its rows when it adopts this init
        // (`RatchetSessions.kt:459-463`); since the root tag this is hygiene.
        store.purgeReceiveState(peer.nodeId)
        return try commitSeal(fresh, minted: initiation.epoch, request: request, resetAt: request.now).map { (sealed: $0, reRooted: true) }
    }

    /// Seals `request` under `session` and stores the advanced session, stamped with `resetAt` for a reset, with the epoch
    /// the seal or an initiation minted, inside the caller's unit (`store.commitSend`, `RatchetSessions.kt:259`, `:433`,
    /// `:464`). `nil` when the engine will not seal: a new epoch due with no base, or a session missing its chain or init.
    ///
    /// The request's prekey reaches the engine through ``RatchetEngine/prekeyBase(_:peerPrekey:)``, as every Kotlin seal
    /// site passes it (`sealDm`, `sealResetDm`'s mark, knit-next `RatchetSessions.kt:281`, `:461` at `4f3cd995`,
    /// #174; its re-root passes the fresh session's own prekey, which the rule hands through unchanged): a row an older
    /// build initiated, holding no base, seals a new epoch only while the pinned prekey is still the one its init names,
    /// and otherwise answers `nil`, the caller's fallback.
    func commitSeal(
        _ session: RatchetEngine.SessionState,
        minted: RatchetEngine.LocalEpoch?,
        request: SealRequest,
        resetAt: Int64?
    ) throws(RatchetCryptoError) -> RatchetEngine.SealResult? {
        let sealing = try engine.seal(
            session,
            plaintext: request.plaintext,
            aad: request.aad,
            peerPrekey: RatchetEngine.prekeyBase(session, peerPrekey: request.prekey),
            now: request.now,
            v3: request.v3
        )
        guard let sealed = sealing else {
            return nil
        }
        var advanced = sealed.session
        advanced.lastResetSentAt = resetAt ?? advanced.lastResetSentAt
        // Every reset this build seals is a real one, so it starts our own undecryptable floor too; phase 3's re-root will
        // stamp `lastResetSentAt` alone (the `pqxdh` contract, §9).
        advanced.lastUnreadableResetAt = resetAt ?? advanced.lastUnreadableResetAt
        store.commitSend(RatchetRecords.record(advanced), newLocalEpoch: (minted ?? sealed.newLocalEpoch).map { RatchetRecords.record($0) })
        return sealed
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
    /// answers ``Sealing/refusedKey`` with nothing persisted, so its caller takes the fallback it takes without a prekey.
    private func refused(_ peer: NodeId, _ error: any Error) {
        log.log(.warning, "mesh cannot seal to \(peer): X25519 refused a key (\(error))")
    }

    /// The envelope a seal goes out in, its header flagged as asked: the engine writes `flags` 0, and a reset's flag is
    /// the session layer's (`RatchetSessions.kt:260-276`, `:472-492`).
    static func envelope(_ sealed: RatchetEngine.SealResult, version: Int, flags: Int) -> EncEnvelope {
        var header = sealed.header
        header.flags = flags
        return EncEnvelope(version: version, nonce: sealed.nonce ?? [], ct: sealed.ct, keys: [], ratchet: header)
    }
}
