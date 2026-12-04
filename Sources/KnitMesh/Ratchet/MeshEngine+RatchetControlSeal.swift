import KnitCrypto
import KnitStore
import KnitWire

/// One ctl DM of ours sealed with the ratchet, with the switch on: what our receipts and ticks (phase P5d), our DM
/// reactions, our sealed profile and the answer an init is owed (phase P5e) all go through, as Kotlin's `sealDmReceipt`,
/// `sealDeliveryTickEnvelope`, `sealDmReaction` and `sendCtlDm` all go through `ratchet.sealDm` (`InboundPipeline.kt:2904-2948`,
/// `MeshManager.kt:1868-1905`, `:2249-2276`, `:2916-2951`, at knit-next `cbf2a487`).
///
/// **The unit.** Each seal stands in a store unit of its own, the outermost: the peer's row is read inside it, the frame id
/// and the clock are drawn once that read is done, as Kotlin draws them after its read, the facade's `sealDm` joins it, and
/// the frame is signed once inside it and, when originated, taken into our custody inside it, as the send unit does
/// (``sendRatchet(_:to:_:purpose:riders:)``). Nothing leaves before that unit commits: the seal's settlement, the router's
/// mark and the flood all wait for ``originateSealed(_:)``. A seal asked for inside a unit its caller opened joins that
/// unit instead, and what it leaves behind stands or falls with it (``ControlSealing/joined``).
///
/// **Never v1.** A plan of `nil`, the peer cannot read one, and a facade that cannot seal (no session and no usable prekey,
/// a new epoch due with no base, a key X25519 refuses) abandon the unit, and each caller then sends its ctl's cleartext
/// form or nothing: a v1 ctl frame is an empty bubble on a build without the ratchet (`InboundPipeline.kt:2898-2900`,
/// `MeshManager.kt:2207-2209`).
extension MeshEngine {
    /// `content`, a ctl, sealed to `peer` in a store unit of its own, as the plan `readPlan` answers inside it says, in
    /// `frame` (``ControlFrame``): under a fresh frame id drawn once the plan is read, dated by the frame's stamp or by our
    /// clock's now, the facade's seal joined to the unit at our clock's now, signed once with the frame's `relay`, and an
    /// originated one taken into our custody, all inside it (`sealDeliveryTickEnvelope`, `MeshManager.kt:1868-1905`;
    /// `sendCtlDm`, `:2922-2949`). A signature that fails abandons the unit.
    ///
    /// A frame asked ``ControlFrame/Gate/confirmedOnly`` is sealed only under a confirmed session
    /// (``RatchetSessions/sealDm(to:prekey:plaintext:aad:now:v3:confirmedOnly:)``), and one asked ``ControlFrame/Gate/answer(ridesOwnFirstContact:)``
    /// only under a session the peer holds (``RatchetSessions/sealAnswer(to:prekey:plaintext:aad:now:v3:ridesOwnFirstContact:)``),
    /// which otherwise answers ``ControlSealing/declined``. One asked ``ControlFrame/Gate/tick`` is never sealed under a
    /// quiet responder session toward a peer the user has not accepted
    /// (``RatchetSessions/sealTick(to:prekey:plaintext:aad:now:v3:accepts:)``), which answers ``ControlSealing/quiet``,
    /// acceptance read inside the unit by ``acceptsUnprompted(_:)``. Every seal carries the tag of the root it committed
    /// under, out of the seal's own result (``SealedControl/rootTag``; `sealDmTagged`, `RatchetSessions.kt:367-379` at
    /// knit-next `cad69c77b`).
    func sealControl(
        _ content: MessageContent, to peer: NodeId, in frame: ControlFrame, plan readPlan: () -> RatchetOutbound.ReceiptPlan?
    ) -> ControlSealing {
        var readable = false
        var declined = false
        var quiet = false
        let unit = stores.transactor.atomically { () -> SealedControl? in
            guard let plan = readPlan() else {
                return nil
            }
            readable = true
            // The id and the clock after the read and before the seal, as Kotlin draws them (`:1876-1878`, `:2925-2926`):
            // the AAD names both. A reaction's stamp is its row's, the one last writer wins compares (`:2186-2188`).
            let id = newFrameId()
            let now = clock.wallMilliseconds()
            let stamp = frame.sentAt ?? now
            let aad = MessageCrypto.header(id: id, senderId: nodeId.string, sentAt: stamp, thread: peer.string)
            let sealing = seal(content.sealBytes(v3: plan.readsCryptoV3), under: plan, aad: aad, now: now, gate: frame.gate)
            // Joined is the one answer a seal inside our unit gives that may go, once our unit commits. The facade's
            // `unavailable`, `refusedKey`, `declined` and `quiet` abandon it, and a store that failed has failed it already.
            // A refusal abandons the facade's own unit before anything is written, so it comes back settled, nested or not
            // (``RatchetSessions/answer(_:settlement:otherwise:)``): there is no joined refusal.
            guard case .joined(.sealed(let enc, let rootTag), let settlement) = sealing else {
                declined = sealing == .settled(.declined)
                quiet = sealing == .settled(.quiet)
                return nil
            }
            let chat = ChatContent(attachmentHash: frame.attachmentHash, enc: enc)
            let envelope = chatEnvelope(id: id, sentAt: stamp, recipient: peer, group: nil, content: chat)
            return sign(envelope, relay: frame.relay).map { wire in
                // Custody keeps the first bytes stored under an id, and this id is fresh.
                let carried =
                    frame.relay
                    && custody.carryOwn(CarriedFrame(envelope: envelope, sig: wire.sig, signed: wire.signed), in: stores.custody, now: now)
                let own = SignedFrame(wire: wire, envelope: envelope)
                return SealedControl(frame: own, settlement: settlement, carried: carried, rootTag: rootTag, sealedAt: now)
            }
        }
        switch unit {
        case .committed(let sealed):
            return .sealed(sealed)
        case .joined:
            return .joined
        case .failed:
            return .failed
        case .abandoned:
            return declined ? .declined : quiet ? .quiet : readable ? .unsealable : .unreadable
        }
    }

    /// `bytes` sealed by the facade under `plan`, joined to the caller's unit, at `now`, as `gate` allows.
    private func seal(
        _ bytes: SealBytes, under plan: RatchetOutbound.ReceiptPlan, aad: [UInt8], now: Int64, gate: ControlFrame.Gate
    ) -> RatchetSessions.Answer<RatchetSessions.Sealing> {
        let v3 = bytes.scheme == EncEnvelope.Version.compactRatchet
        if gate == .tick {
            let peer = plan.bundle.nodeId
            return ratchet.sealTick(
                to: plan.bundle, prekey: plan.prekey, plaintext: bytes.plaintext, aad: aad, now: now, v3: v3
            ) { acceptsUnprompted(peer) }
        }
        guard case .answer(let rides) = gate else {
            return ratchet.sealDm(
                to: plan.bundle,
                prekey: plan.prekey,
                plaintext: bytes.plaintext,
                aad: aad,
                now: now,
                v3: v3,
                confirmedOnly: gate == .confirmedOnly
            )
        }
        return ratchet.sealAnswer(
            to: plan.bundle,
            prekey: plan.prekey,
            plaintext: bytes.plaintext,
            aad: aad,
            now: now,
            v3: v3,
            ridesOwnFirstContact: rides
        )
    }

    /// After a seal's outermost unit committed, never inside one: the floors its settlement moves, then the anchor a quiet
    /// responder's first seal leaves kept in the identity's item, through ``keepAnsweredInit(_:from:now:)``, which checks
    /// the ring in memory first (ADR 2026-10.wcex, amended by ADR 2026-11.a25p). Every seal of ours settles through here.
    func settleSeal(_ settlement: RatchetSessions.Settlement) {
        ratchet.settle(settlement)
        keepAnchorSealed(to: settlement.peer)
    }

    /// Keeps the anchor a settled seal toward `peer` left owed, if any: the facade's own outermost seals, a reset's, settle
    /// themselves, and the engine takes theirs here once they answer.
    func keepAnchorSealed(to peer: NodeId) {
        if let anchor = ratchet.takeAnchorToKeep(of: peer) {
            keepAnsweredInit(anchor, from: peer, now: clock.wallMilliseconds())
        }
    }

    /// After an originated ctl's unit committed: the floors its seal settles move, and it goes on the air at once to every
    /// neighbour, marked seen so its echo is ignored (`originateSigned`, `MeshManager.kt:3032-3062`, custody first).
    func originateSealed(_ sealed: SealedControl) {
        settleSeal(sealed.settlement)
        router.markOwn(sealed.frame.envelope.id, now: clock.monotonicMilliseconds())
        transport.send(sealed.frame.wire, to: nil)
        if sealed.carried {
            noteCustodyChanged()
        }
    }
}

/// The frame a ctl's seal goes out in (``MeshEngine/sealControl(_:to:in:plan:)``): originated (`relay`), so flooded and carried
/// in our custody, or for a live link alone; dated by `sentAt`, or by our clock's now when it names none; and with
/// `attachmentHash` beside the seal in the clear, the hash alone (knit-next ADR 035), or nothing.
internal struct ControlFrame {
    /// Whether it is originated: signed `relay = true`, carried in our custody inside the seal's unit, and flooded.
    let relay: Bool
    /// The stamp it is dated by, which the AAD names, or `nil` for our clock's now, drawn inside the unit.
    let sentAt: Int64?
    /// The hash that rides beside the seal in the clear, or `nil`.
    let attachmentHash: String?
    /// What session it may be sealed under (``Gate``).
    var gate = Gate.any

    /// What session a ctl's seal may ride.
    enum Gate: Equatable {
        /// Any, one our seal would start included.
        case any
        /// A confirmed session alone, never one our seal would start or our unanswered init or reset would carry: a ctl
        /// 11's (ADR 2026-11.prsp).
        case confirmedOnly
        /// A session the peer holds, never one our seal would start, our unanswered reset, or our unanswered first-contact
        /// init unless `ridesOwnFirstContact`: a ✓✓ that answers (``RatchetSessions/sealAnswer(to:prekey:plaintext:aad:now:v3:ridesOwnFirstContact:)``).
        case answer(ridesOwnFirstContact: Bool)
        /// Any, one our seal would start included, but a quiet responder session toward a peer the user has not accepted:
        /// our own unprompted ctls, a delivery tick and the group machinery, which would otherwise answer an init the
        /// answer gate holds (``RatchetSessions/sealTick(to:prekey:plaintext:aad:now:v3:accepts:)``; knit-ios #66, knit-next
        /// #377).
        case tick
    }

    /// A DM's receipt (phase P5d): dated now, with nothing beside the seal. A DM's sealed receipt may answer a quiet
    /// responder, as Kotlin's does (knit-next #290's DM half, ADR 2026-11.a25p's accepted cost), so its gate stays ``Gate/any``.
    static func receipt(relay: Bool) -> Self {
        Self(relay: relay, sentAt: nil, attachmentHash: nil)
    }

    /// A delivery tick's for a room post or a group message (phase P5d): dated now, with nothing beside the seal, and never
    /// sealed under a quiet responder session toward a peer the user has not accepted (``Gate/tick``), where its caller
    /// sends the cleartext tick instead (the `quiet-ticks` contract §2).
    static func tick(relay: Bool) -> Self {
        Self(relay: relay, sentAt: nil, attachmentHash: nil, gate: .tick)
    }

    /// A ✓✓ sealed as an answer only (`sealAnswer`, knit-next `927eeba98`): originated, dated now, with nothing beside the
    /// seal. The exists-gate's re-ack rides our own first-contact init (`ridesOwnFirstContact`); a held ✓✓'s flush does not
    /// (`flushHeldChunk`'s `sealTick`, `MeshManager.kt:3589-3634` at knit-next `989abec66`).
    static func answer(ridesOwnFirstContact: Bool) -> Self {
        Self(relay: true, sentAt: nil, attachmentHash: nil, gate: .answer(ridesOwnFirstContact: ridesOwnFirstContact))
    }

    /// A reaction's (phase P5e): originated, and dated by its row's `stamp`, which last writer wins compares on both phones.
    static func reaction(at stamp: Int64) -> Self {
        Self(relay: true, sentAt: stamp, attachmentHash: nil)
    }

    /// A ctl 11's (ADR 2026-11.prsp): for the proven live link alone, signed `relay = false` and never carried, dated now,
    /// with nothing beside the seal (`sealPresenceKeys`, `MeshManager.kt:4924-4949` at knit-next `cad69c77b`).
    static let presenceKeys = Self(relay: false, sentAt: nil, attachmentHash: nil, gate: .confirmedOnly)

    /// The group form's machinery (phase P6a2): a seed's ack and a key request, originated and dated now with nothing beside
    /// the seal, as Kotlin's `ackGroupSeed` and `maybeRequestGroupKey` originate theirs (`InboundPipeline.kt:1576-1584`,
    /// `:1719-1728`). Never sealed under a quiet responder session toward a peer the user has not accepted (``Gate/tick``):
    /// nothing goes then, and nothing in its place (the `quiet-ticks` contract §3; knit-ios #66, knit-next #377).
    static let machinery = Self(relay: true, sentAt: nil, attachmentHash: nil, gate: .tick)

    /// Our sealed profile's (phase P5e): originated, dated now, with our `photo`'s hash beside the seal, so a carrier that
    /// cannot read the frame can still pull the photo (`MeshManager.kt:2901-2911`).
    static func profile(photo: BlobHash?) -> Self {
        Self(relay: true, sentAt: nil, attachmentHash: photo?.string)
    }
}

/// What one ctl's seal came to (``MeshEngine/sealControl(_:to:in:plan:)``).
internal enum ControlSealing {
    /// The unit committed: the frame is signed and, when originated, carried.
    case sealed(SealedControl)
    /// The plan said the peer cannot read one: nothing was sealed.
    case unreadable
    /// The facade could not seal toward a peer who could read one, or the signature failed: nothing was written.
    case unsealable
    /// An answer's seal found no session the peer holds (``RatchetSessions/Sealing/declined``): nothing was written, and
    /// nothing goes in its place, cleartext or v1. Only a frame asked ``ControlFrame/Gate/answer(ridesOwnFirstContact:)``
    /// answers it; its caller holds what it owes for the session's answer (``RatchetPresentationState/heldTicks``).
    case declined
    /// A tick's or the machinery's seal found a quiet responder session toward a peer the user has not accepted
    /// (``RatchetSessions/Sealing/quiet``): nothing was written. Only a frame asked ``ControlFrame/Gate/tick`` answers it. A
    /// tick's caller sends the cleartext tick in its place, the machinery's sends nothing, and neither holds it.
    case quiet
    /// The seal joined a unit its caller opened, and what it wrote stays in that unit: the chain's advance and, for an
    /// originated frame, its custody row. If that unit commits, an originated frame stands in our custody unflooded and
    /// unmarked, and the next custody exchange serves it, so it reaches the peer after all. A live-link tick, never
    /// carried, leaves only the advance. No key is used twice, since the advance commits with the frame. Nothing opens a
    /// unit around these calls today, and the standing rule for P6 keeps `acknowledge` out of one.
    case joined
    /// A store failed, a read's or a write's: everything the unit wrote is undone.
    case failed
}

/// A ctl sealed inside its unit, and what the seal leaves for after the commit.
internal struct SealedControl {
    /// The frame as signed.
    let frame: SignedFrame
    /// The floors the joined seal moves once the unit commits.
    let settlement: RatchetSessions.Settlement
    /// Whether our custody stored it just now: an originated one, which is fresh.
    let carried: Bool
    /// The ``KnitCrypto/RatchetCrypto/rootTag(_:)`` of the session root the seal committed under, out of the seal's own
    /// result: the era a DM's receipt is filed under in ``DmReAckLedger`` (ADR 2026-10.8hn6).
    let rootTag: Int64
    /// Our wall clock's now the seal was drawn at, which a receipt also carries as its `sentAt`: when ``DmReAckLedger``
    /// dates the receipt.
    let sealedAt: Int64
}
