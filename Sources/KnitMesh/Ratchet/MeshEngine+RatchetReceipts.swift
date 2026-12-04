import KnitStore
import KnitWire

/// Our receipts and ticks sealed with the ratchet, with the switch on (ADR 2026-10.5sk9, phase P5d): a DM's sealed receipt
/// (`acknowledge` and `sealDmReceipt`, `InboundPipeline.kt:2831-2862` and `:2895-2958`, at knit-next `cbf2a487`), and the
/// seals behind the three seams ``AckSync`` asks (``TickSealing``; `canSealTickTo`, `sealDeliveryTickEnvelope`,
/// `sealDeliveryTick` and `originateDeliveryTick`, `MeshManager.kt:1859-1966` and `:2066-2069`).
///
/// **What goes.** Each is a `CTL_RECEIPT` DM to the author under a fresh frame id and `sentAt` now, compact for an author
/// whose pinned profile reads v3, decided by one read of that row (``RatchetOutbound/receiptPlan(to:ratchet:)``). A tick
/// carries one id in `ack` and a batch in `acks`; a DM's receipt carries the DM's id in `ack` and the room ticks riding it
/// in `acks`. The live-link tick is signed with `relay = false` and never carried. Kotlin sends a v3 one unsigned (ADR
/// 059), and this port sends none unsigned, since a signed tick verifies on Android the normal way. The escalated batch
/// and the DM's receipt are originated: signed with `relay = true`, carried in our custody and flooded, so each reaches
/// its author as the message it acknowledges does.
///
/// **The unit.** Each seal stands in a store unit of its own, the outermost: the facade's `sealDm` joins it, and the frame
/// is signed once inside it and, when originated, taken into our custody inside it, as the send unit does
/// (``sendRatchet(_:to:_:purpose:riders:)``). The frame id and the clock are drawn inside it once the author's row has
/// been read, as Kotlin draws them after its read and before its seal. Nothing leaves before that unit commits: the
/// seal's settlement, the router's mark and the flood all wait for it. A seal asked for inside a unit its caller opened
/// joins that unit instead, and what it leaves behind stands or falls with it (``ControlSealing/joined``). Every ctl of ours
/// takes this seal (``sealControl(_:to:in:plan:)``), phase P5e's reactions and profiles included.
///
/// **The fallbacks.** The cleartext form, never v1, goes where the store works and no seal can be made: toward an author
/// who cannot read a sealed one, and when the facade cannot seal (no session and no usable prekey, a new epoch due with no
/// base, a key X25519 refuses). A v1 ctl frame is an empty bubble on a build without the ratchet (`InboundPipeline.kt:2898-2900`).
/// A store that fails is another matter for a DM's receipt: its plan is read inside the unit, so a failed read fails it as
/// a failed write does, and then nothing goes, as Kotlin's throw out of `sealDmReceipt` sends nothing (`PeerRepository.kt:138`,
/// `RatchetSessions.kt:50`, `:247`, `:259`, swallowed at `InboundPipeline.kt:304`). Only a DM's cleartext receipt purges
/// the DM from our custody; the sealed one purges nothing, ours included (ADR 2026-09.p6nb, amended). A tick whose seal
/// fails on a store keeps its cleartext entry, which purges nothing.
///
/// **No blocked gate** (`MeshManager.kt:1863-1865`, knit-next ADR 010): a blocked author's tick is sealed, batched and
/// escalated like anyone's, since a cleartext tick toward a blocked author alone would show the block on the air. A
/// blocked sender's DM is never delivered, so it earns no receipt of either form (``dropBlocked(_:sender:)``).
///
/// **A quiet author's tick goes in the clear** (the `quiet-ticks` contract §2; knit-ios #66, knit-next #377). A tick is never
/// sealed under a session the author's init began and we have never sealed on while the user has not accepted the author
/// (``ControlFrame/Gate/tick``): that seal would confirm the author's session and end our quiet, so the init's answer, which
/// ADR 2026-11.a25p holds for the user, would go with no act of theirs. Both seams answer "cannot seal", and the ledger
/// sends the cleartext tick, point to point over a link, never escalated into custody. Nothing in the session moves. The
/// author's own block plays no part, so a block still never shows on the air; acceptance is the answer gate's, read with
/// a third party's block as that gate reads it (``MeshEngine/acceptsUnprompted(_:)``). The costs: an observer on the air sees
/// that tick in the clear, and a group tick to an author we never link with may never arrive. A DM's receipt is not a
/// tick and still seals (knit-next #290's DM half).
///
/// **Riders.** A DM's sealed receipt carries up to ``RatchetOutbound/maxReceiptRiders`` room ticks waiting for a ride toward
/// its author (``AckSync/takeRiding(_:limit:)``), taken before its unit, said to have ridden only once the unit commits,
/// and given back with their stamps otherwise, within this one call. The seams take none: the ledger takes the ones a
/// batch carries, since a seam that called back into the ledger would overlap the ledger's own access.
///
/// **The counts** are Android's (``RatchetReceiptCounts``): each committed seal, each seal the facade could not make toward
/// an author who could read one, each batch originated, and, in the ledger, each room tick that rode.
extension MeshEngine {
    /// How our receipts and ticks went so far, under Android's metric names (``RatchetReceiptCounts``, phase P5d), with the
    /// room ticks that rode, which the ledger counts as every carrier tells it (``AckSync/ridden``).
    public var receipts: RatchetReceiptCounts {
        var counts = receiptCounts
        counts.receiptsRidden = ackSync.ridden
        counts.receiptsHeldNow = presentation.heldTicks.count
        return counts
    }

    /// Whether `author` could read a sealed receipt or tick now (`canSealTickTo`, `MeshManager.kt:2066-2069`): the switch on,
    /// and one read of its pinned row finding `CAP_RATCHET` and a bundle that decodes. A cheap read, never a trial seal.
    func canSealTick(to author: NodeId) -> Bool {
        receiptPlan(to: author) != nil
    }

    /// One sealed tick acknowledging `ids` to `author` for its live link (`sealDeliveryTick`, `MeshManager.kt:1925-1931`):
    /// signed once with `relay = false`, and never carried. `nil` with the switch off, toward an author who cannot read
    /// one, and when the seal or its unit did not commit; the ledger then keeps the cleartext tick.
    ///
    /// Toward an author we are quiet toward (``ControlFrame/Gate/tick``), `nil`, so the ledger keeps the cleartext tick.
    func sealLiveTick(to author: NodeId, acks ids: [String]) -> WireEnvelope? {
        guard !ids.isEmpty, let plan = receiptPlan(to: author) else {
            return nil
        }
        let sealing = sealControl(RatchetOutbound.tick(acking: ids), to: author, in: .tick(relay: false)) { plan }
        switch sealing {
        case .sealed(let tick):
            settleSeal(tick.settlement)
            receiptCounts.receiptsSealed += 1
            // Whatever this tick covers is answered now (`sealTick`'s release, `MeshManager.kt:3634` at knit-next
            // `989abec66`).
            presentation.heldTicks.release(ids, for: author)
            return tick.frame.wire
        case .unsealable:
            receiptCounts.receiptsSealedFallback += 1
            return nil
        case .failed:
            log.log(.warning, "mesh tick to \(author) not sealed: a store failed, and it goes in the clear")
            return nil
        case .quiet:
            log.log(.info, "mesh tick to \(author) goes in the clear: we are quiet toward them")
            return nil
        case .unreadable, .joined, .declined:
            return nil
        }
    }

    /// One sealed tick acknowledging `ids` to `author`, originated (`originateDeliveryTick`, `MeshManager.kt:1939-1966`):
    /// signed once with `relay = true`, carried in our custody inside its unit, then marked as ours and flooded, so it
    /// reaches an absent author as the message it acknowledges does. `ids` is a batch and the room ticks riding it, which
    /// the ledger took. Answers whether it went: `false` when its unit did not commit, and the ledger then keeps the ids as
    /// cleartext entries. Toward an author we are quiet toward (``ControlFrame/Gate/tick``), `false`: the batch goes point to
    /// point in the clear, over a link, and nothing is originated into custody (the `quiet-ticks` contract §5's cost).
    func originateTick(to author: NodeId, acks ids: [String]) -> Bool {
        guard !ids.isEmpty, let plan = receiptPlan(to: author) else {
            return false
        }
        let sealing = sealControl(RatchetOutbound.tick(acking: ids), to: author, in: .tick(relay: true)) { plan }
        switch sealing {
        case .sealed(let tick):
            originateSealed(tick)
            receiptCounts.receiptsSealed += 1
            receiptCounts.receiptsCustodied += 1
            presentation.heldTicks.release(ids, for: author)
            return true
        case .unsealable:
            receiptCounts.receiptsSealedFallback += 1
            return false
        case .failed:
            log.log(.warning, "mesh tick batch to \(author) not sealed: a store failed, and it waits in the clear")
            return false
        case .quiet:
            log.log(.info, "mesh tick batch to \(author) goes in the clear: we are quiet toward them")
            return false
        case .unreadable, .joined, .declined:
            return false
        }
    }

    /// Our receipt for DM `ackId` from `author`, sealed and originated (`sealDmReceipt`, `InboundPipeline.kt:2895-2958`),
    /// with the room ticks waiting for a ride toward `author` beside it. It purges nothing, ours included: carriers cannot
    /// read it, so the DM leaves every custody on its TTL alike (ADR 2026-09.p6nb, amended). The author's row is read
    /// inside the seal's unit, so a read that fails fails the unit. A committed seal is filed in ``reAcks`` for the
    /// exists-gate to read (ADR 2026-10.8hn6), and an id held for it released (``RatchetPresentationState/heldTicks``).
    /// Answers what it came to: only ``SealedReceiptAttempt/unsealed`` asks the caller for the cleartext receipt.
    ///
    /// `answering` seals it as an answer only (``ControlFrame/answer(ridesOwnFirstContact:)``, knit-next `927eeba98`): the
    /// exists-gate's re-ack, which never starts a session and never rides our own unanswered reset, and rides our
    /// first-contact init (`acknowledge(…, reDelivery = true, rideOwnFirstContact = true)`, `InboundPipeline.kt:1865` at
    /// `989abec66`). A decline answers ``SealedReceiptAttempt/declined``, which its caller holds.
    func sendSealedReceipt(for ackId: String, to author: NodeId, answering: Bool) -> SealedReceiptAttempt {
        guard configuration.ratchet else {
            return .unsealed
        }
        // Taken before the unit, and settled within this call either way (`InboundPipeline.kt:2924`, `:2938`, `:2955`).
        let riders = ackSync.takeRiding(author, limit: RatchetOutbound.maxReceiptRiders)
        let content = RatchetOutbound.dmReceipt(acking: ackId, riders: riders)
        let frame = answering ? ControlFrame.answer(ridesOwnFirstContact: true) : .receipt(relay: true)
        let sealing = sealControl(content, to: author, in: frame) {
            RatchetOutbound.receiptPlan(to: stores.peers.peer(author), ratchet: true)
        }
        guard case .sealed(let receipt) = sealing else {
            ackSync.giveBackRiding(author, riders, now: clock.monotonicMilliseconds())
            return attempt(sealing, for: ackId)
        }
        originateSealed(receipt)
        receiptCounts.receiptsSealed += 1
        // Filed under the DM's own id alone, never the riders' (AckSync owns those), with the root this seal committed
        // under, out of its own result, once its unit committed (`sealDmReceipt`'s record, ADR 2026-10.8hn6).
        reAcks.record(
            acked: ackId, author: author.string, rootTag: receipt.rootTag, receiptId: receipt.frame.envelope.id, now: receipt.sealedAt)
        presentation.heldTicks.release([ackId], for: author)
        ackSync.rode(riders, now: clock.monotonicMilliseconds())
        return .sent
    }

    /// Holds `ackId`'s ✓✓ for `author` after its answer's seal declined (`holdDeclinedTick`, `InboundPipeline.kt:5074` at
    /// knit-next `989abec66`): no frame goes, sealed or cleartext, and the id waits for ``flushHeldTicks(for:)``.
    func holdDeclinedReceipt(_ ackId: String, for author: NodeId) {
        presentation.heldTicks.hold([ackId], for: author)
        receiptCounts.receiptsHeld += 1
    }

    /// Seals the ✓✓ held for `author` (``RatchetPresentationState/heldTicks``), the ids no receipt answered meanwhile, as
    /// answers only under the session found now (`flushHeldTicks` and `flushHeldChunk`, `MeshManager.kt:4414-4467` at
    /// knit-next `989abec66`): one originated tick per ``RatchetOutbound/maxHeldTickAcks`` ids, carrying no riders, each id
    /// filed in ``reAcks`` under the root that tick committed under. The hold is taken first and what does not settle goes
    /// back: a decline (still no session the author holds), a store that failed, or a seal asked inside a caller's unit. An
    /// id ``answeredInEra(_:author:)`` finds is settled with no frame. An author who can no longer read a sealed tick (no
    /// pin, the ratchet bit gone), or one the facade cannot seal toward, gets the cleartext receipt, the only ✓✓ such a peer
    /// reads, as Kotlin's `CANNOT_SEAL` branch sends it.
    ///
    /// An author who still reads a sealed tick but with whom we hold no session row is skipped at once, its hold whole: the
    /// answer would decline, so one read (``RatchetSessions/rootTag(of:)``, a decision read) stands in for a ledger read and
    /// a seal's unit per chunk. A store that cannot answer reads as no row, which keeps the hold, the safe side.
    func flushHeldTicks(for author: NodeId) {
        guard presentation.heldTicks.count(for: author) > 0,
            !(canSealTick(to: author) && ratchet.rootTag(of: author) == nil)
        else {
            return
        }
        let ids = presentation.heldTicks.take(for: author)
        var unsettled: [String] = []
        for start in stride(from: 0, to: ids.count, by: RatchetOutbound.maxHeldTickAcks) {
            let chunk = Array(ids[start..<min(start + RatchetOutbound.maxHeldTickAcks, ids.count)])
            let unanswered = chunk.filter { !answeredInEra($0, author: author) }
            guard !unanswered.isEmpty else {
                continue
            }
            unsettled += flushHeldChunk(unanswered, to: author)
        }
        presentation.heldTicks.hold(unsettled, for: author)
    }

    /// Every author's held ✓✓, flushed: the heal's pass (`heal`'s `flushHeldReactions`, `MeshManager.kt:2322` at knit-next
    /// `989abec66`).
    func flushAllHeldTicks() {
        for author in presentation.heldTicks.authors {
            flushHeldTicks(for: author)
        }
    }

    /// One chunk of held ✓✓ ids toward `author`, sealed as one answer and originated, and answers the ids left unsettled.
    private func flushHeldChunk(_ ids: [String], to author: NodeId) -> [String] {
        let sealing = sealControl(RatchetOutbound.tick(acking: ids), to: author, in: .answer(ridesOwnFirstContact: false)) {
            RatchetOutbound.receiptPlan(to: stores.peers.peer(author), ratchet: true)
        }
        switch sealing {
        case .sealed(let tick):
            originateSealed(tick)
            receiptCounts.receiptsSealed += 1
            receiptCounts.receiptsCustodied += 1
            // Each DM's own id filed under the root this tick committed under (`originateDeliveryTick`'s answer branch).
            for id in ids {
                reAcks.record(
                    acked: id, author: author.string, rootTag: tick.rootTag, receiptId: tick.frame.envelope.id, now: tick.sealedAt)
            }
            return []
        case .unreadable, .unsealable:
            if case .unsealable = sealing {
                receiptCounts.receiptsSealedFallback += 1
            }
            for id in ids {
                sendReceipt(for: id)
            }
            return []
        case .declined, .quiet:
            // An answer's gate never reads quiet, which only a tick's frame asks; were it to, the ids stay held.
            return ids
        case .failed, .joined:
            log.log(.warning, "mesh held ticks not sealed: a store failed, and they stay held")
            return ids
        }
    }

    /// Whether our re-delivered DM `dmId` from `author` is already answered by a sealed receipt of ours in the session's
    /// current era (`answeredInEra`, ADR 2026-10.8hn6), checked in Kotlin's order: the author can read a sealed receipt,
    /// the memo holds one under the root held now inside its floor, and that receipt is live in our custody, read with
    /// `frame`, never `contains`, which counts an expired row the sweep has not reached. All three on the wall clock, the
    /// one custody's `now` reads. Any read that cannot answer (no session, a store that fails) answers `false`: re-seal.
    func answeredInEra(_ dmId: String, author: NodeId) -> Bool {
        guard canSealTick(to: author) else {
            return false
        }
        let now = clock.wallMilliseconds()
        guard let receiptId = reAcks.heldReceipt(acked: dmId, author: author.string, currentRootTag: ratchet.rootTag(of: author), now: now)
        else {
            return false
        }
        return stores.custody.frame(receiptId, now: now) != nil
    }

    /// What a DM's receipt whose seal did not commit comes to, its riders already given back.
    private func attempt(_ sealing: ControlSealing, for ackId: String) -> SealedReceiptAttempt {
        switch sealing {
        case .unsealable:
            receiptCounts.receiptsSealedFallback += 1
            return .unsealed
        case .joined:
            log.log(.warning, "mesh receipt for \(ackId) held back: asked for inside a store unit")
            return .heldBack
        case .declined:
            return .declined
        case .failed:
            log.log(.warning, "mesh receipt for \(ackId) not sent: a store failed")
            return .failed
        case .sealed, .unreadable, .quiet:
            // A DM's receipt never asks a tick's gate, so it is never quiet (``ControlFrame/receipt(relay:)``).
            return .unsealed
        }
    }

    /// What a sealed receipt or tick toward `author` takes, from one read of its pinned row, or `nil` when it cannot read
    /// one: always `nil` with the switch off, so no seam seals and nothing reaches the ratchet's tables.
    private func receiptPlan(to author: NodeId) -> RatchetOutbound.ReceiptPlan? {
        guard configuration.ratchet else {
            return nil
        }
        return RatchetOutbound.receiptPlan(to: stores.peers.peer(author), ratchet: true)
    }
}

/// What our sealed receipt for a DM came to (``MeshEngine/sendSealedReceipt(for:to:answering:)``).
internal enum SealedReceiptAttempt: Equatable {
    /// Sealed, committed and flooded: nothing more is owed.
    case sent
    /// Not sealed, with the store working: the switch is off, the author cannot read a sealed receipt, or the facade could
    /// not seal. Nothing of it went, and the cleartext receipt goes in its place, with its self-purge.
    case unsealed
    /// Asked as an answer, and declined: no session the author holds, or our own reset still unanswered. Nothing went, and
    /// nothing goes in its place: the caller holds the id (``MeshEngine/holdDeclinedReceipt(_:for:)``) for the session's
    /// answer, and never sends the cleartext receipt, which would purge the DM from every carrier.
    case declined
    /// Asked for inside a caller's store unit, where no frame may go, so nothing goes now, sealed or cleartext, and the
    /// riders go back. Not "nothing sent" for good: the seal joined that unit (``ControlSealing/joined``), and if the unit
    /// commits, the receipt stands in our custody and goes at the next exchange, carrying the riders it also gave back,
    /// which the author then applies twice, idempotently.
    case heldBack
    /// A store failed, the author's row read or the unit: nothing goes, sealed or cleartext, nothing is purged, as
    /// Kotlin's throw sends nothing, and nothing is filed in ``MeshEngine/reAcks``. The DM's tick waits until a copy reaches
    /// us again. Our digest lists the DM while our custody holds it, so only a copy past the router's window brings one: a
    /// back-fill once our quotas evict it, or a re-flood of a copy some node took from one holder while linked to another,
    /// through whatever neighbour relays it (ADR 2026-10.5sk9's P5d amendment). That copy re-seals: the memo holds no
    /// receipt of this attempt, so the exists-gate's bound (ADR 2026-10.8hn6) answers only with an earlier one, sealed in
    /// the era held now, inside its floor and still in our custody.
    case failed
}

/// How our receipts and ticks went, under the names of Android's metrics (`MeshMetrics.Receipts`, `MeshMetrics.kt:1489-1498`,
/// at `cbf2a487`), counted where Kotlin counts them (`onReceiptSealed`, `onReceiptSealedFallback`, `onReceiptCustodied`
/// and `onReceiptRidden`, `MeshManager.kt:1887-1890`, `:1955-1957`, `:1194` and `InboundPipeline.kt:2939-2955`), with
/// `receiptsReAckSkipped` (`onReAckSkipped`, `MeshMetrics.kt` at `afdd37204`). Five of Android's nine: its `receiptsResent`
/// counts the ledger's re-sends, which this port leaves uncounted, and its coalesced, spooled and unsigned ticks have no
/// plane or form here. The control surface's `ratchet` reports them.
public struct RatchetReceiptCounts: Sendable, Equatable {
    /// Receipts and ticks sealed with the ratchet: a DM's receipt, a live-link tick and an escalated batch alike
    /// (`receiptsSealed`).
    public internal(set) var receiptsSealed = 0
    /// Seals the facade could not make toward an author who could read one, so the cleartext form went in their place
    /// (`receiptsSealedFallback`). A store that failed counts nothing, as Kotlin's throw counts nothing.
    public internal(set) var receiptsSealedFallback = 0
    /// Escalated batches originated into custody, one frame however many ids it carries (`receiptsCustodied`).
    public internal(set) var receiptsCustodied = 0
    /// Room ticks that rode a frame sealed toward their author anyway: a batch, a DM's receipt, or our DM's inline acks
    /// (`receiptsRidden`).
    public internal(set) var receiptsRidden = 0
    /// Re-delivered DMs to us that drew no new sealed receipt, since ours, sealed in the session's current era inside its
    /// re-arm floor, is still live in our custody (`receiptsReAckSkipped`, ADR 2026-10.8hn6): each one a receipt not minted.
    public internal(set) var receiptsReAckSkipped = 0
    /// Re-acks whose answer's seal declined, so the ✓✓ was held for the session's answer rather than sent
    /// (`onReceiptHeld`, knit-next `InboundPipeline.kt:5075` at `989abec66`): an aggregate, naming no peer.
    public internal(set) var receiptsHeld = 0
    /// The ids held for an answer right now, across every author (``HeldTicks``): a gauge, this port's own, naming no peer.
    public internal(set) var receiptsHeldNow = 0

    /// Counts as stated, each zero unless given: nothing sealed yet.
    public init(
        receiptsSealed: Int = 0, receiptsSealedFallback: Int = 0, receiptsCustodied: Int = 0, receiptsRidden: Int = 0,
        receiptsReAckSkipped: Int = 0, receiptsHeld: Int = 0, receiptsHeldNow: Int = 0
    ) {
        self.receiptsSealed = receiptsSealed
        self.receiptsSealedFallback = receiptsSealedFallback
        self.receiptsCustodied = receiptsCustodied
        self.receiptsRidden = receiptsRidden
        self.receiptsReAckSkipped = receiptsReAckSkipped
        self.receiptsHeld = receiptsHeld
        self.receiptsHeldNow = receiptsHeldNow
    }
}

/// The seams ``AckSync`` asks, sealing with the ratchet (``TickSealing``, phase P5d): each answers "cannot seal" by itself
/// with the switch off, since the ledger asks ``sealTick(to:acks:)`` without ``canSeal(_:)`` for a linked author, for an
/// absent one `canSeal` refused, and for a hold that goes over a link (`AckSync.kt:187`, `:586`). None reads or writes the
/// ledger: the engine's methods behind them touch its stores, its ratchet, its router, its custody bookkeeping, its counts
/// and its transport, never ``MeshEngine/ackSync``.
///
/// It holds its engine `unowned`: the engine keeps it, and it never outlives the engine.
internal struct RatchetTickSeals: TickSealing {
    unowned let engine: MeshEngine

    func canSeal(_ author: NodeId) -> Bool {
        engine.canSealTick(to: author)
    }

    func sealTick(to author: NodeId, acks ids: [String]) -> WireEnvelope? {
        engine.sealLiveTick(to: author, acks: ids)
    }

    func originateTick(to author: NodeId, acks ids: [String]) -> Bool {
        engine.originateTick(to: author, acks: ids)
    }
}
