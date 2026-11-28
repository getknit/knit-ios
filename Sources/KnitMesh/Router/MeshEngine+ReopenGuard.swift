import KnitCrypto
import KnitStore
import KnitWire

/// The doors' side of the reopen guard (knit-next `bfdbad276`; ``ReopenGuards``): what a copy under a guarded id
/// must be before it is delivered, and the settle that ends a guard.
extension MeshEngine {
    /// What a door found of `wire` under guarded `envelope.id` (`InboundPipeline.signedBySender`, `InboundPipeline.kt:1130-1139`
    /// at knit-next `main`, wired at `MeshManager.kt:2155`), in this order, each check before anything costs more:
    /// 1. its shape: a chat to us by bytes, in no group, from someone other than us, carrying a signature, so a forged copy
    ///    costs no store read and ``verifierBundle(for:)``'s own and profile branches are never reached;
    /// 2. its sender is the guard's, by bytes (Kotlin's `envelope.senderId != guard.sender`, `MeshRouter.kt:197`);
    /// 3. its signature, against the sender's pinned key read in a store unit of its own, never through ``verify(_:)``:
    ///    no key request, nothing held in ``PendingInbound``, and no unsigned tick, which ``verify(_:)`` admits by its
    ///    shape alone. A unit that does not commit is ``Router/GuardedCheck/unread``, never the ordinary path.
    ///
    /// Only a verified copy reaches ``Router/takeGuarded(_:_:now:)``'s try, keyed on the signature's bytes: a copy claiming the
    /// guarded sender under another signature, or that sender's real signature over other bytes, spends nothing.
    func guardedCheck(_ wire: WireEnvelope, _ envelope: RelayEnvelope, now: Int64) -> Router.GuardedCheck {
        guard isGuardedShape(wire, envelope, now: now) else {
            return .unverified
        }
        let read = stores.transactor.atomically { () -> PublicKeyBundle?? in .some(verifierBundle(for: envelope)) }
        guard case .committed(let bundle) = read else {
            return .unread
        }
        guard let bundle, ExactKey(bundle.nodeId.string) == ExactKey(envelope.senderId), bundle.isValidSignature(wire.sig, for: wire.signed)
        else {
            return .unverified
        }
        return .verified(signature: wire.sig)
    }

    /// ``guardedCheck(_:_:now:)``'s first two steps, which read no store: the shape of the guarded sender's signed DM to us,
    /// and that sender, by bytes, named by the live guard on the id. The spool's door, which verified the signature before
    /// the router's read, asks only this, of the verified envelope's own `senderId`.
    func isGuardedShape(_ wire: WireEnvelope, _ envelope: RelayEnvelope, now: Int64) -> Bool {
        let me = ExactKey(nodeId.string)
        return envelope.type == .chat && envelope.group == nil && envelope.recipientId.map(ExactKey.init) == me
            && ExactKey(envelope.senderId) != me && !wire.sig.isEmpty && router.guards(envelope.id, sender: envelope.senderId, now: now)
    }

    /// A copy off a link under a guarded id (``Router/Admission/guarded``, `MeshRouter.handleGuarded`, `MeshRouter.kt:187-218`
    /// at knit-next `main`): delivered through ``deliverGuarded(_:)`` once ``guardedCheck(_:_:now:)`` and a try
    /// let it through, and otherwise dropped. Either way never marked, relayed or counted as an overhear: the id is marked
    /// when a copy opens (``settleGuard(_:sender:route:)``), and no neighbour needs our copy of a DM to us. Kotlin takes
    /// turns on a per-id lock; this engine is synchronous, so one copy is decided before the next arrives.
    func receiveGuarded(_ frame: InboundFrame, now: Int64) {
        let check = guardedCheck(frame.wire, frame.envelope, now: now)
        guard router.takeGuarded(frame.envelope.id, check, now: now) else {
            noteGuardedDrop(frame.envelope.id, check)
            return
        }
        deliverGuarded(frame)
    }

    /// ``deliver(_:from:)``'s half after the verdict, for the one type a guarded copy can be: the bank, custody's carry, and
    /// the chat door along a guarded route. Its signature was checked side-effect free (``guardedCheck(_:_:now:)``), so it
    /// never reaches ``verify(_:)``'s key request or ``PendingInbound``, and its open counts toward no reset
    /// (``RatchetInbound/Route/guarded``). Kotlin hands it to the same `onDeliver` a first sight gets (`MeshRouter.kt:215`).
    private func deliverGuarded(_ frame: InboundFrame) {
        let envelope = frame.envelope
        if let sender = NodeId(envelope.senderId) {
            noteHeard(frame.wire, envelope, sender: sender)
        }
        if envelope.type.isCustodial, frame.wire.relay {
            carryDelivered(frame, from: frame.from)
        }
        var route = RatchetInbound.Route(arriving: frame)
        route.guarded = true
        handleChat(envelope, route: route)
    }

    /// The line for a copy a guard dropped: at `.debug`, its id cut to custody's prefix and no sender, as the spool's lines
    /// are, so no line puts an id beside a node id. The counts are the router's (``Router/Counters``).
    func noteGuardedDrop(_ id: String, _ check: Router.GuardedCheck) {
        let reason =
            switch check {
            case .unverified:
                "unverified"
            case .unread:
                "a store failed"
            case .verified:
                "its tries are spent"
            }
        log.log(.debug, "mesh guarded drop \(id.prefix(CustodySync.idCharacters)): \(reason)")
    }

    /// The exists-gate's question, a signed frame whose id names a row already held, and on a true answer the settle: the DM
    /// is held, by its sender or another's, so a reopen guard on its id has nothing left to wait for (`settleOpened` at
    /// `InboundPipeline.kt:1867` and `:1900` at knit-next `main`), whatever the route. Never on a ratchet `DUPLICATE`, which
    /// says nothing about whether this id opened.
    func holdsRowSettlingGuard(_ envelope: RelayEnvelope, sender: NodeId, route: RatchetInbound.Route) -> Bool {
        guard route.signed, stores.messages.contains(envelope.id) else {
            return false
        }
        settleGuard(envelope.id, sender: sender, route: route)
        return true
    }

    /// A DM ratchet open of `id` from `sender` committed, or its id names a row already held: a reopen guard naming `sender`
    /// ends and the id is marked, in the spool's set for a copy along a spool's `route` and in the radios' for every other
    /// (``Router/settle(_:sender:spool:now:)``). A no-op without such a guard.
    func settleGuard(_ id: String, sender: NodeId, route: RatchetInbound.Route) {
        router.settle(id, sender: sender.string, spool: route.isSpool, now: clock.monotonicMilliseconds())
    }
}
