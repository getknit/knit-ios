import KnitCrypto
import KnitStore
import KnitWire

/// The DM ratchet's receive rules above the engine, pure (`InboundPipeline.decryptAndDeliver`, `decryptAndDeliverV2`,
/// `onRatchetFailure` and `applyCtlInTxn` in knit-next's `InboundPipeline.kt`, at `cbf2a487`): which frames reach the
/// ratchet, what is refused before it, how a plaintext is read, which failures feed the reset heuristic, and which ids
/// a receipt acknowledges. ``MeshEngine``'s ratchet arm applies them (ADR 2026-10.5sk9, phase P5a).
internal enum RatchetInbound {
    /// The most ids one sealed receipt, or one plain DM's inline acks, may acknowledge: twice the send side's batch
    /// (`MAX_RECEIPT_ACKS = 2 * AckSync.MAX_BATCH_ACKS`, `InboundPipeline.kt:3680`, `AckSync.kt:780`), so a hostile frame
    /// cannot loop us.
    static let maxReceiptAcks = 128

    /// The length of a v2 envelope's carried nonce (`AesGcm.IV_BYTES`).
    static let nonceByteCount = 12

    /// Where a frame the ratchet arm opens comes from, which bounds what its open may set in motion (phase P5a).
    enum Origin: Equatable, Sendable {
        /// Off a link, or the copy a failed first verdict kept, at the sweep: the frame's first verdict, as Kotlin
        /// gives every open. A failure that counts is evidence for the reset heuristic and reopens its id under a
        /// guard (``Router/reopen(_:sender:now:)``), and an init may move the session's era.
        case firstVerdict
        /// Out of our own custody at start, a frame with no row whose verdict, if it had one, came before the restart: a
        /// delivery path and nothing more. A failure counts under its reason alone, nothing is let past the router, and
        /// an init the held session has not resolved moves no era, since the pair may have left that era since. Kotlin
        /// replays nothing from its own custody, so it meets neither.
        case startReplay
    }

    /// How a sealed DM reached the inbound path: where it came from, whether it came signed, and whether this open is its
    /// first verdict.
    struct Route: Equatable, Sendable {
        /// Where a frame came from (ADR 2026-11.adrq, P4a): what its failures may set in motion, and whether a photo it
        /// carries is asked of a neighbour first.
        enum Source: Equatable, Sendable {
            /// Off a link, handed over by this neighbour.
            case link(NodeId)
            /// Out of our own custody, which kept no hop.
            case custody
            /// Pulled from a spool relay (``MeshEngine/receiveFromSpool(_:relay:)``): no neighbour handed it over, and a
            /// frame from a spool is never evidence for a reset.
            case spool
        }

        /// Where it came from.
        let source: Source
        /// Whether its signature verified; `false` only for the v3 live-link tick.
        let signed: Bool
        /// Whether this open is its first verdict.
        let origin: Origin
        /// Whether a failure of it may be evidence for the reset heuristic at all; `false` only for the backlog a floored
        /// reset's re-open replays out of our custody (``MeshEngine/replayFlooredResetBacklog(of:initEph:except:)``), which
        /// keeps a frame a spool served without saying so, and a frame from a spool is never evidence (ADR 2026-11.adrq). Such
        /// a frame still opens as a first verdict: it may be adopted and delivered.
        var mayBeEvidence = true
        /// Whether the router delivered it under a reopen guard (``Router/Admission/guarded``): a copy of an id that already
        /// failed, under the same id and signed `sentAt` as the copy that armed the guard, which before the guard would have
        /// been deduplicated and counted nowhere. Its failure counts toward no reset, so a guard a spool's copy armed never
        /// makes a radio copy count either (ADR 2026-11.adrq, P4a). It may be adopted and delivered as any first verdict.
        var guarded = false
        /// Whether the spool's door proved this copy the sender's own re-seal of a DM whose row we hold
        /// (``MeshEngine/provesReSeal(_:claimed:held:)``): the one spool copy the exists-gate acknowledges (ADR 2026-11.adrq,
        /// P9b). Only the spool's door sets it, and no radio path reads it; `false` everywhere else.
        var provenReSeal = false
        /// The frame as it came, its signature over its signed bytes, by which a reset our replacement floor refused is
        /// held whole (``FlooredResets``, knit-next ADR 2026-11.sfms); `nil` on a route that kept the envelope alone, as
        /// Kotlin's `source` is null on such a path, and a reset is then not held.
        let wire: WireEnvelope?

        /// A route from `source`, carrying `wire` when given.
        init(source: Source, signed: Bool, origin: Origin, wire: WireEnvelope?) {
            self.source = source
            self.signed = signed
            self.origin = origin
            self.wire = wire
        }

        /// A route off the link `hop`, or out of our own custody when `hop` is `nil`.
        init(hop: NodeId?, signed: Bool, origin: Origin) {
            self.init(source: hop.map(Source.link) ?? .custody, signed: signed, origin: origin, wire: nil)
        }

        /// The first verdict of `frame` off its link, signed unless it came as the unsigned tick, carrying its wire.
        init(arriving frame: InboundFrame) {
            self.init(source: .link(frame.from), signed: !frame.wire.sig.isEmpty, origin: .firstVerdict, wire: frame.wire)
        }

        /// `carried`, out of our own custody, which kept no hop, opened as `origin`, carrying its signed bytes.
        init(carried: CarriedFrame, origin: Origin) {
            self.init(
                source: .custody, signed: !carried.sig.isEmpty, origin: origin, wire: WireEnvelope(sig: carried.sig, signed: carried.signed)
            )
        }

        /// The neighbour it came over; `nil` out of our own custody or from a spool.
        var hop: NodeId? {
            guard case .link(let neighbor) = source else {
                return nil
            }
            return neighbor
        }

        /// Whether a spool served it.
        var isSpool: Bool { source == .spool }

        /// The plane it came by, the one place a source becomes a ``DeliveryPlane`` (`planeOf`, `InboundPipeline.kt:787-811`
        /// at knit-next `989abec66`): a spool's pull is the Internet, a link is Bluetooth, the port's only radio, as knit-next
        /// ADR 2026-10.e42d names the radio, and our own custody, which keeps no plane, is unknown. Kotlin replays nothing
        /// from its own custody, and records its fakes and lab transports as nearby; unknown sits in no short-range set, so
        /// a replay is never read as a radio's evidence. What a row's first write or a tick's flip records is permanent, so
        /// every delivery reads it here and no call site names a plane.
        var plane: DeliveryPlane {
            switch source {
            case .spool:
                .internet
            case .link:
                .bluetooth
            case .custody:
                .unknown
            }
        }
    }

    /// The wire rule: whether `enc` is a DM form of the ratchet, v2, v3 or v4, each of which carries the header `r`: knit-next
    /// `Wire.kt`'s `EncEnvelope.isDmRatchetVersion` (`:1168` at the pin, `f018bc8ce`, which names v2 and v3), widened to v4 by
    /// the `pqxdh` contract, §6. A v2 envelope addressed to a group is
    /// the group form instead, which the caller routes apart. What a frame of ours or a peer's is, whatever this build
    /// opens: the spool's DM scopes and the replays out of custody read it (contract §5, revision 10).
    static func isDmRatchetForm(_ enc: EncEnvelope) -> Bool {
        DmScheme(envelopeVersion: enc.version) != nil
    }

    /// The routing gate: whether this build opens `enc` through the DM ratchet arm, with its post-quantum mode at
    /// `postQuantum`: v2 and v3 always, v4 only when post-quantum is not off (the `pqxdh` contract, §2). A build whose
    /// post-quantum is off drops a v4 envelope locally as `cannotOpen`, as every shipped build does, while still carrying it.
    static func opensDirect(_ enc: EncEnvelope, postQuantum: PostQuantumMode) -> Bool {
        guard let scheme = DmScheme(envelopeVersion: enc.version) else {
            return false
        }
        return scheme != .pqInit || !postQuantum.isOff
    }

    /// Whether `enc` is a form that is the DM form by rule, so one addressed to a group is malformed, `RATCHET_BAD_HEADER`
    /// (`InboundPipeline.kt:1017-1022`): v3, and v4 where this build reads it, post-quantum not off.
    static func isDmOnly(_ enc: EncEnvelope, postQuantum: PostQuantumMode) -> Bool {
        enc.version == EncEnvelope.Version.compactRatchet || (enc.version == EncEnvelope.Version.pqInit && !postQuantum.isOff)
    }

    /// The one envelope an unsigned frame may carry (`admitsUnsigned`, `InboundPipeline.kt:1739-1740`, knit-next ADR
    /// 059): v3, the DM header, and no group header. Anything else unsigned is refused before it can reach the clear
    /// branch or the exists-gate, where anyone who overheard a DM's id could make us acknowledge it. Never one whose init
    /// carries a KEM half (the `pqxdh` contract, §6, revision 10): a sender never sends an unsigned frame with an init, a
    /// v4 one fails the version test, and an unsigned v3 one with `pq` is refused here, uncounted, before any decapsulation.
    /// An unsigned v3 tick carrying a classical init is read as before (`ratchet-v1.json` dm `ctlPlane` step 17).
    static func admitsUnsigned(_ enc: EncEnvelope?) -> Bool {
        guard let enc, let header = enc.ratchet else {
            return false
        }
        let compact = enc.version == EncEnvelope.Version.compactRatchet
        return compact && enc.groupRatchet == nil && header.initial?.pq == nil
    }

    /// The frame a DM-form envelope hands the engine, or `nil` when it is malformed before the engine, which is
    /// `RATCHET_BAD_HEADER` (`decryptAndDeliverV2`, `InboundPipeline.kt:1017-1028`; `nonceShapeValid`, `:1746-1747`): no
    /// header, a v3 or v4 nonce that is not empty, a v2 nonce that is not 12 bytes, or a v4 envelope whose `keys` is not
    /// empty (the `pqxdh` contract, §6, revision 10). The scheme is the version's, so an empty nonce is never read as v3:
    /// that would fail a v2 frame with an empty nonce as `AEAD_FAIL`, which counts toward a reset. The rest of v4's shape,
    /// its init and the init's KEM half, the engine checks before any key work.
    static func frame(_ enc: EncEnvelope, aad: [UInt8]) -> RatchetSessions.Frame? {
        guard let header = enc.ratchet, let scheme = DmScheme(envelopeVersion: enc.version) else {
            return nil
        }
        switch scheme {
        case .named:
            guard enc.nonce.count == nonceByteCount else {
                return nil
            }
            return RatchetSessions.Frame(header: header, scheme: scheme, nonce: enc.nonce, ct: enc.ct, aad: aad)
        case .compact, .pqInit:
            guard enc.nonce.isEmpty, scheme == .compact || enc.keys.isEmpty else {
                return nil
            }
            return RatchetSessions.Frame(header: header, scheme: scheme, nonce: nil, ct: enc.ct, aad: aad)
        }
    }

    /// The content a plaintext that opened holds, read by the envelope's version: the compact layout for v3, the named
    /// one for v2 and v4 (`decodePlaintext`, `InboundPipeline.kt:1750-1753`; the `pqxdh` contract, §6). `nil` when it will
    /// not decode (`DECRYPT_FAILED`) or its content version is newer than this build reads (`isSupported`,
    /// `UNKNOWN_CONTENT_VERSION`): either way Kotlin drops the frame before its commit, so the chain index stays unspent
    /// (`:1043-1052`).
    static func content(of plaintext: [UInt8], v3: Bool) -> MessageContent? {
        let content = v3 ? MessageContentV2.decode(plaintext) : try? MessageContent(decoding: plaintext)
        guard let content, content.version <= MessageContent.currentVersion else {
            return nil
        }
        return content
    }

    /// The drop a typed failure records (`onRatchetFailure`, `InboundPipeline.kt:1781-1790`).
    static func dropReason(for failure: RatchetEngine.OpenOutcome.Failed) -> DropReason {
        switch failure {
        case .noSession:
            .ratchetNoSession
        case .epochGone:
            .ratchetEpochGone
        case .duplicate:
            .ratchetDuplicate
        case .badHeader:
            .ratchetBadHeader
        case .aeadFail:
            .ratchetAeadFail
        case .resetFloored:
            .ratchetResetFloored
        case .downgradeRefused:
            .ratchetDowngradeRefused
        }
    }

    /// Whether a failure is evidence for the reset heuristic (`InboundPipeline.kt:1819-1826`): one of
    /// ``RatchetResetPolicy/triggeringFailures``, from a frame whose signature verified, at its first verdict. `AEAD_FAIL`
    /// may count only because the signature came first (knit-next `d1984ea9`); the unsigned tick never counts, or three
    /// forged frames with distinct ids would buy an attacker a reset per pair; and a start's replay never does, or the
    /// tail an era left in our custody would buy a reset at every restart past the 6 h floor. A frame from a spool is never
    /// evidence for a reset (ADR 2026-11.adrq, P4a; kept so by the reset unit, P9b), and nor is the backlog a floored reset's
    /// re-open replays from our custody, which may hold such a frame (``Route/mayBeEvidence``).
    /// A copy the router delivered under a reopen guard is never evidence either (``Route/guarded``).
    static func countsTowardReset(_ failure: RatchetEngine.OpenOutcome.Failed, route: Route) -> Bool {
        reopensOnFailure(failure, route: route) && !route.isSpool && !route.guarded
    }

    /// Whether a failure lets its id past the router again under a reopen guard (``Router/reopen(_:sender:now:)``):
    /// ``countsTowardReset(_:route:)``'s gates but the spool's and the guard's, so a spool's copy arms a guard as a radio
    /// copy does (`onRatchetFailure`, `InboundPipeline.kt:3201-3210` at knit-next `main`: `authenticated && reason in
    /// RESET_TRIGGERING_DROPS`, every plane's). Signed first: the unsigned v3 tick is admitted from any pinned sender's id by
    /// its shape alone (``MeshEngine/verify(_:)``), and a guard it armed would hold an id for a sender who never sent it.
    static func reopensOnFailure(_ failure: RatchetEngine.OpenOutcome.Failed, route: Route) -> Bool {
        route.signed && route.origin == .firstVerdict && route.mayBeEvidence && RatchetResetPolicy.triggeringFailures.contains(failure)
    }

    /// The ids a receipt acknowledges, the single `ack` first, each once by its bytes, at most ``maxReceiptAcks``
    /// (`(listOfNotNull(ack) + acks).distinct().take(MAX_RECEIPT_ACKS)`, `InboundPipeline.kt:1215-1222`). A plain DM's
    /// inline acks pass `ack` as `nil` (`applyInlineAcks`, `:1106-1116`).
    static func acknowledged(ack: String?, acks: [String]?) -> [String] {
        var seen: Set<ExactKey> = []
        var ids: [String] = []
        for id in [ack].compactMap(\.self) + (acks ?? []) where seen.insert(ExactKey(id)).inserted {
            ids.append(id)
            if ids.count == maxReceiptAcks {
                break
            }
        }
        return ids
    }
}
