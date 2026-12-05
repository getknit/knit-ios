import KnitCrypto
import KnitStore
import KnitWire

/// The spool's door into the engine (ADR 2026-11.adrq, P4a): a candidate a heal loop opened becomes a frame, is delivered
/// with no link, and is settled in the same turn. Kotlin hands a pulled frame to `MeshRouter.handleInbound` under the
/// source `"spool:<url>"` (`ScopeSync.kt:3026-3047`, `MeshManager.kt:1185` at knit-next `0832b8462`); this port keeps
/// ``InboundFrame`` link-only, so no transport can build a spool-sourced frame, and this is the one door.
extension MeshEngine {
    /// What the router's answer leaves the door to do.
    enum PulledAdmission: Equatable {
        /// First sight: carry, deliver, and bridge when this delivery newly carried it and it delivered.
        case new
        /// Already seen, and custody does not hold it: carry and deliver, never bridge.
        case unheld
        /// An id under a reopen guard, under bytes custody does not hold: the guard's sender's copy, a try left, is carried and
        /// delivered, never marked or bridged (``pulledUnderGuard(_:proven:now:wall:)``).
        case guarded
        /// Already seen, custody holds the id under other bytes, and the door proved this copy a re-seal
        /// (``provesReSeal(_:claimed:held:)``): delivered to the exists-gate for its receipt, never carried (custody keeps the first
        /// bytes under an id anyway), marked again or bridged.
        case reSeal
        /// Settled now.
        case settled(ScopeHeal.Settlement)
    }

    /// What custody held under a candidate's id before the door carried it.
    enum HeldCopy: Equatable {
        /// Nothing live.
        case absent
        /// A live frame, by its signed bytes and its envelope's `senderId` as custody keeps them.
        case held(signed: [UInt8], sender: String)

        /// The signed bytes held, `nil` for none.
        var signed: [UInt8]? {
            guard case .held(let signed, _) = self else {
                return nil
            }
            return signed
        }
    }

    /// Verifies, delivers and settles one candidate `relay`'s heal loop raised, in one synchronous turn, in this order:
    /// 1. A profile over custody's profile cap, or a `pqkeys` frame over its own, is refused before anything reads it
    ///    (``refusesOversize(type:id:signedCount:)``): `.delivered(keptLive: false)`, so the heal accounts it, with nothing
    ///    marked seen, pinned or bridged, and counted once, as an oversize profile or in `pqKeysDoorRefused`.
    /// 2. The signature, against ``verifierBundle(for:)``'s key (ours, a profile's own, the pinned one) read in a store unit
    ///    of its own, never through ``verify(_:)``: no key or a bad signature is `.unopenable`, with nothing marked seen, no
    ///    key request and nothing held in ``PendingInbound``; a unit that did not commit is `.notTaken`.
    /// 3. What custody held under the id before, read in a unit of its own; a failed read is `.notTaken`. From it and the
    ///    row, the proof that this copy is the sender's re-seal of a DM we hold (``provesReSeal(_:claimed:held:)``), the one
    ///    spool copy the exists-gate acknowledges.
    /// 4. The carry gate (``isCarriable(_:)``) and ``Router/admitPulled(envelope:now:)``: no ingress budget, no overhear
    ///    (``pulledAdmission(_:held:served:proven:)``). A copy the router already saw is carried and delivered when custody
    ///    does not hold it, and settles `.delivered(keptLive: true)` with nothing else done when it does. A copy under a reopen guard
    ///    settles the same way when custody holds its very bytes, which this node already judged, and is otherwise met as
    ///    the radios' door meets it (``pulledUnderGuard(_:proven:now:wall:)``). A copy already seen that is a proven re-seal
    ///    goes to the exists-gate uncarried (``PulledAdmission/reSeal``).
    /// 5. Custody's carry, then delivery through the shared core with no link: a chat's route is
    ///    ``RatchetInbound/Route/Source/spool``, its hop `nil`, and ``RatchetInbound/Route/provenReSeal`` the proof. A custody
    ///    write that failed is `.notTaken`, nothing delivered, and the router's mark taken back when this turn made it
    ///    (``Router/reopenPulled(_:)``).
    /// 6. `keptLive`, read in a unit of its own; a failed read is `.notTaken`, the mark taken back as above.
    /// 7. The mark, which this turn's admission left: a ratchet open refused with a failure that would trigger a reset
    ///    reopens its id under a guard as a radio copy's does (``Router/reopen(_:sender:now:)``, knit-next `bfdbad276`), which takes
    ///    it out of both sets, so the bytes that failed never stop the re-seal under that id; any other failure keeps it.
    /// 8. Every custody outcome, refusals included, is `.delivered(keptLive:)`.
    /// 9. The bridge, only for a first sight that delivered and that this delivery newly carried (not
    ///    held before, custody changed, held after) and that is not late (``ScopeFrame/bridges``), and only while the
    ///    engine's one bridge budget has a token (``SpoolBridgeBudget``). Otherwise ``Router`` schedules nothing.
    ///
    /// A `pqkeys` frame leaves after step 2 (``pulledPqKeys(_:)``): handled, never carried, marked or bridged.
    ///
    /// No presence is recorded from a spool frame, and nothing link-only (a key request, the blob controls, a hand-on) is
    /// reachable from here: the frame rule admits a DM-form chat, a profile and a `pqkeys` frame alone.
    /// Its lines say `spool` and name neither the relay nor the scope (P4b1).
    func receiveFromSpool(_ candidate: ScopeCandidate, relay _: SpoolRelayHandle) -> ScopeHeal.Settlement {
        let settlement = spoolSettlement(candidate)
        spoolInbound.note(settlement)
        return settlement
    }

    private func spoolSettlement(_ candidate: ScopeCandidate) -> ScopeHeal.Settlement {
        let id = candidate.frameId
        guard !refusesOversizeAtDoor(candidate) else {
            return .delivered(keptLive: false)
        }
        guard let verified = verifiedInUnit(candidate) else {
            return .notTaken
        }
        guard let frame = verified else {
            log.log(.debug, "spool unopenable \(id.prefix(CustodySync.idCharacters)): no key or a bad signature")
            return .unopenable
        }
        // Outside the verdict's unit, before the admission: the same signed frame and `sentAt` the radio would stamp, and
        // the bank keeps the newest, so a copy the router already saw costs nothing (knit-next ADR 2026-10.k8ge).
        noteHeard(frame.wire, frame.envelope, sender: candidate.claimedSender)
        if frame.envelope.type == .pqkeys {
            return pulledPqKeys(frame)
        }
        let wall = clock.wallMilliseconds()
        guard let held = custodyCopy(id, now: wall) else {
            return .notTaken
        }
        let heldBefore = held != .absent
        let proven = provesReSeal(frame, claimed: candidate.claimedSender, held: held)
        let now = clock.monotonicMilliseconds()
        let admission = isCarriable(frame.envelope) ? router.admitPulled(envelope: frame.envelope, now: now) : nil
        if admission == .duplicate {
            spoolInbound.noteDuplicate()
        }
        let pulled = Self.pulledAdmission(admission, held: held, served: frame.wire.signed, proven: proven)
        if let settled = settledApart(pulled, frame, proven: proven, now: now, wall: wall) {
            return settled
        }
        // `fresh`: this turn's admission marked the id, and it may be bridged once it delivers.
        let fresh = pulled == .new
        // A spool relay is no link peer: the frame has no source the ledger could count.
        let carry = custody.carrying(frame.carried, in: stores.custody, now: wall) { true }
        noteCustodyWrite(carry, of: frame.envelope, from: nil)
        guard carry?.refusal != CustodyRefusal.writeFailed, case let delivered = deliverPulled(frame, proven: proven),
            let keptLive = custodyHolds(id, now: wall)
        else {
            // Only an insert this turn made is taken back.
            if fresh {
                router.reopenPulled(id)
            }
            return .notTaken
        }
        let newlyCarried = fresh && delivered && !heldBefore && carry?.changed == true && keptLive
        if newlyCarried, frame.bridges, router.relaysPulled(frame.wire), spoolInbound.takesBridgeToken(now: now) {
            _ = router.relayPulled(frame.wire, id: id, jitter: drawJitter(), now: now)
        }
        return .delivered(keptLive: keptLive)
    }

    /// How `pulled` settles a copy that is neither a first sight nor one custody lacks, or `nil` for those two: a settlement
    /// already decided, a copy under a reopen guard (``pulledUnderGuard(_:proven:now:wall:)``), or a proven re-seal the
    /// router already saw, delivered to the exists-gate for its receipt and never carried, marked or bridged.
    private func settledApart(
        _ pulled: PulledAdmission, _ frame: ScopeFrame, proven: Bool, now: Int64, wall: Int64
    ) -> ScopeHeal.Settlement? {
        switch pulled {
        case .settled(let settled):
            return settled
        case .guarded:
            return pulledUnderGuard(frame, proven: proven, now: now, wall: wall)
        case .reSeal:
            _ = deliverPulled(frame, proven: true)
            guard let keptLive = custodyHolds(frame.envelope.id, now: wall) else {
                return .notTaken
            }
            return .delivered(keptLive: keptLive)
        case .new, .unheld:
            return nil
        }
    }

    /// A verified copy under a reopen guard whose bytes custody does not hold (knit-next `bfdbad276`, `MeshRouter.handleGuarded` at
    /// knit-next `main`, which a pull reaches through `ScopeSync.kt:3389`), never marked or bridged and never `.notTaken`,
    /// which would pull it again every round for the guard's 22 minutes:
    /// - not the guarded sender's DM to us, by the verified envelope's own `senderId` (``isGuardedShape(_:_:now:)``): not
    ///   carried, no try spent, `.delivered(keptLive:)` as custody stands;
    /// - the guarded sender's, its signature's tries spent: carried, since custody keeps the first bytes under an id and these
    ///   are authentic, and not delivered;
    /// - delivered on a try, as any copy is, along a guarded spool route carrying the door's proof: marked only when it opens
    ///   or meets the row it names (``settleGuard(_:sender:route:)``).
    /// A custody write or read that fails is `.notTaken`, as anywhere at the door; the write comes before the try, so a
    /// failed one spends none.
    private func pulledUnderGuard(_ frame: ScopeFrame, proven: Bool, now: Int64, wall: Int64) -> ScopeHeal.Settlement {
        let id = frame.envelope.id
        let check: Router.GuardedCheck =
            isGuardedShape(frame.wire, frame.envelope, now: now) ? .verified(signature: frame.wire.sig) : .unverified
        // Carried before the try: a custody write that fails is `.notTaken` and costs the signature no try.
        if check != .unverified {
            let carry = custody.carrying(frame.carried, in: stores.custody, now: wall) { true }
            noteCustodyWrite(carry, of: frame.envelope, from: nil)
            guard carry?.refusal != CustodyRefusal.writeFailed else {
                return .notTaken
            }
        }
        let taken = router.takeGuarded(id, check, now: now)
        if !taken {
            noteGuardedDrop(id, check)
        }
        if taken {
            spoolInbound.beginDelivery()
            var route = RatchetInbound.Route(source: .spool, signed: true, origin: .firstVerdict, wire: frame.wire)
            route.guarded = true
            route.provenReSeal = proven
            handleChat(frame.envelope, route: route)
            _ = spoolInbound.takeUndelivered(id)
        }
        guard let keptLive = custodyHolds(id, now: wall) else {
            return .notTaken
        }
        return .delivered(keptLive: keptLive)
    }

    /// Whether `candidate` is a profile or a `pqkeys` frame over its type's cap (``refusesOversize(type:id:signedCount:)``),
    /// counted once: a profile as an oversize profile, and a `pqkeys` frame in `pqKeysDoorRefused` alone.
    private func refusesOversizeAtDoor(_ candidate: ScopeCandidate) -> Bool {
        guard refusesOversize(type: candidate.claimedType, id: candidate.frameId, signedCount: candidate.signedByteCount) else {
            return false
        }
        if candidate.claimedType == .profile {
            spoolInbound.noteOversizeProfile()
        }
        return true
    }

    /// A `pqkeys` frame a spool served, its signature verified (the `pqxdh` contract, §5, "The spool"): handed to its handler
    /// as the radio's copy is, which keeps or pins it by its version, and nothing else. It is not custodial, so it is never
    /// carried; it is never marked seen, so a radio copy under the same id is still judged by its version; and it is never
    /// bridged onto the radios (``ScopeFrame/bridges`` says the same). Settled `.delivered(keptLive: false)`, which accounts
    /// it: our own old wrapper, served back, settles so too, unread by the handler, and so does a refusal, the churn
    /// limit's included. A store unit that failed is `.notTaken`, so a later pull may bring it again.
    private func pulledPqKeys(_ frame: ScopeFrame) -> ScopeHeal.Settlement {
        handlePqKeys(frame.wire, frame.envelope) ? .delivered(keptLive: false) : .notTaken
    }

    /// Tells the spool's door that `envelope`, along `route`, delivered nothing: a typed failure, or a unit left for the
    /// replay, as the ratchet's inbound path reports it. The door then does not bridge it (ADR 2026-11.adrq, P7 prep). A
    /// frame off a link is no concern of the door's.
    func noteSpoolUndelivered(_ envelope: RelayEnvelope, route: RatchetInbound.Route) {
        if route.isSpool {
            spoolInbound.noteUndelivered(envelope.id)
        }
    }

    /// The candidate's frame once its signature verifies against ``verifierBundle(for:)``'s key, read in a store unit of its
    /// own: `.some(nil)` for no key or a bad signature, and `nil` when the unit did not commit.
    private func verifiedInUnit(_ candidate: ScopeCandidate) -> ScopeFrame?? {
        var committed = true
        let frame = candidate.verified { envelope in
            let read = stores.transactor.atomically { () -> PublicKeyBundle?? in .some(verifierBundle(for: envelope)) }
            guard case .committed(let bundle) = read else {
                committed = false
                return nil
            }
            return bundle
        }
        return committed ? .some(frame) : nil
    }

    /// What the router's answer `admission` leaves the door to do, given what custody `held` under the id before, the
    /// candidate's `served` signed bytes and whether the door `proven` it a re-seal: a first sight is delivered; a copy
    /// already seen is carried and delivered when custody does not hold it, goes to the exists-gate uncarried when it is a
    /// proven re-seal, and settles kept otherwise; a copy under a reopen guard settles kept when custody holds
    /// those very bytes, which this node already judged, and is met as a guarded copy otherwise; and a refusal of the
    /// frame's own bytes (`nil` when the carry gate refused it, or an id not of its type's shape) is
    /// ``ScopeHeal/Settlement/refusedByCarry``, with nothing marked seen. The frame rule and the candidate's open make that
    /// last unreachable; it stays as defence.
    static func pulledAdmission(_ admission: Router.Admission?, held: HeldCopy, served: [UInt8], proven: Bool) -> PulledAdmission {
        switch admission {
        case .new:
            .new
        case .duplicate, .refused:
            held == .absent ? .unheld : proven ? .reSeal : .settled(.delivered(keptLive: true))
        case .guarded:
            // The port's own saving: custody keeps the first bytes under an id, so these are the bytes that failed. A heal
            // settlement only, which never settles the guard, or a stale original would mark the id.
            held.signed == served ? .settled(.delivered(keptLive: true)) : .guarded
        case .nonCanonical, nil:
            .settled(.refusedByCarry)
        }
    }

    /// The shared delivery core for a frame no link handed over: a profile as any is, and a chat along a spool's route
    /// carrying the door's proof, the one other type the frame rule admits into a DM scope. Answers whether it delivered:
    /// `false` when its ratchet open was refused with a typed failure or left for the replay
    /// (``SpoolInbound/takeUndelivered(_:)``).
    private func deliverPulled(_ frame: ScopeFrame, proven: Bool) -> Bool {
        spoolInbound.beginDelivery()
        if frame.envelope.type == .profile {
            handleProfile(frame.wire, frame.envelope)
        } else {
            var route = RatchetInbound.Route(source: .spool, signed: true, origin: .firstVerdict, wire: frame.wire)
            route.provenReSeal = proven
            handleChat(frame.envelope, route: route)
        }
        return !spoolInbound.takeUndelivered(frame.envelope.id)
    }

    /// Whether `frame` is the sender's own re-seal of a DM to us whose row we hold (ADR 2026-11.adrq, P9b): the one spool
    /// copy the exists-gate acknowledges, so a re-seal the peer sent after a reset earns its ✓✓ over the relay, bounded
    /// per era by ``answeredInEra(_:author:)`` as a radio copy's is. Custody keeps the first bytes under an id, so custody
    /// holding the id live under other bytes signed by the same sender is the re-seal, and the same bytes are our own
    /// history served back (a cold launch's re-pull, a second relay), which earns nothing. The stored row's sender, the
    /// held copy's and the copy's own all agree, by their bytes (ADR 2026-09.jc2x).
    ///
    /// `false` for anything else, and for any read that cannot answer: no live copy in custody (one it dropped included,
    /// a limit recorded in ADR 2026-11.adrq), a row read whose unit failed, a frame not a DM to us. Knit for Android
    /// acknowledges every copy at the exists-gate (`InboundPipeline.kt:1849-1869` at knit-next `989abec66`); this port's
    /// accounted set and re-ack ledger live in memory, so that would seal one receipt per re-pulled DM at every cold launch.
    func provesReSeal(_ frame: ScopeFrame, claimed: NodeId, held: HeldCopy) -> Bool {
        let id = frame.envelope.id
        return Self.reSealProven(frame, claimed: claimed, held: held, me: nodeId) {
            let read = stores.transactor.atomically { () -> String?? in .some(stores.messages.message(id)?.senderId.string) }
            guard case .committed(let row) = read else {
                return .failed
            }
            return row.map(ReSealRow.sender) ?? .absent
        }
    }

    /// What the proof's row read answered: the stored row's sender, no row, or a unit that failed.
    enum ReSealRow: Equatable {
        case sender(String)
        case absent
        case failed
    }

    /// ``provesReSeal(_:claimed:held:)``'s rule over its inputs, pure: the served `frame`, the `claimed` sender the copy
    /// verified against, custody's `held` copy, this node `me`, and the row's sender, which `row` reads only once every
    /// other part holds. Each part is required: custody holds other bytes, the frame is a chat to `me`, and the envelope's
    /// sender, custody's copy's and the row's are `claimed`, all by their bytes.
    static func reSealProven(_ frame: ScopeFrame, claimed: NodeId, held: HeldCopy, me: NodeId, row: () -> ReSealRow) -> Bool {
        let envelope = frame.envelope
        let sender = ExactKey(claimed.string)
        guard case .held(let signed, let holder) = held, signed != frame.wire.signed, envelope.type == .chat,
            envelope.recipientId.map({ ExactKey($0) }) == ExactKey(me.string), ExactKey(envelope.senderId) == sender,
            ExactKey(holder) == sender
        else {
            return false
        }
        guard case .sender(let rowSender) = row() else {
            return false
        }
        return ExactKey(rowSender) == sender
    }

    /// What custody holds under `id` live at `now`, read in a store unit of its own; `nil` when the unit failed, which a SQL
    /// store would otherwise answer as "not held" (ADR 2026-09.nyya).
    func custodyCopy(_ id: String, now: Int64) -> HeldCopy? {
        let read = stores.transactor.atomically { () -> HeldCopy? in
            stores.custody.frame(id, now: now).map { .held(signed: $0.signed, sender: $0.envelope.senderId) } ?? HeldCopy.absent
        }
        guard case .committed(let held) = read else {
            return nil
        }
        return held
    }

    /// Whether custody holds `id` live at `now`, read in a store unit of its own, never nested in another; `nil` when the
    /// unit failed, which a SQL store would otherwise answer as "not held" (ADR 2026-09.nyya).
    func custodyHolds(_ id: String, now: Int64) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        // `nil` is the failed unit, which must never read as "not held".
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in stores.custody.frame(id, now: now) != nil }
        guard case .committed(let held) = read else {
            return nil
        }
        return held
    }
}
