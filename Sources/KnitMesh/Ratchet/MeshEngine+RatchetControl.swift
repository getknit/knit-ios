import KnitStore
import KnitWire

/// What a DM ratchet frame that opened applies, inside its open's store unit, and the work it leaves for after the
/// commit (ADR 2026-10.5sk9, phase P5a): `handleCtlDm`, `applyCtlInTxn`, `applySealedReceipt`, `applySealedReaction`,
/// `applySealedProfile` and `persistWithInlineAcks` in knit-next's `InboundPipeline.kt` (at `e63f15f4`, `:1261-1433` and
/// `:1602-1701`).
///
/// A ctl is machinery: never a row, a notification or an acknowledgement. Android has since made one exception, which
/// this port has not taken: a sealed reaction to a message we wrote posts a notification once its commit lands
/// (`handleCtlDm`, `:1349-1353`, knit-next ADR 2026-10.59fu). A profile marked as a contact request still makes no row,
/// but once its unit commits it may raise a contact request (``RatchetArrival/markedIntro``, ADR 2026-11.a25p). Inside
/// the unit everything here reads and writes stores and nothing else; the events, the drop counts, the photo's fetch and
/// the acknowledgement wait in a ``RatchetArrival`` until the unit commits.
extension MeshEngine {
    /// Applies what `content`, opened from `sender`'s `envelope`, carries, inside its open's unit, and answers the work
    /// for after the commit (`handleCtlDm`, `InboundPipeline.kt:1304-1365`, and `applyCtlInTxn`, `:1385-1433`):
    /// - a plain DM: its row, and the acks it carries inline (`CAP_INLINE_ACK`, `persistWithInlineAcks`, `:1261-1289`);
    /// - a receipt (5): our ticks flipped;
    /// - a reaction (6): applied last writer wins, at its first verdict;
    /// - a profile (8): its presentation, never its prekey, at its first verdict;
    /// - a reset (1): nothing beyond the open, whose own delta adopted it; at its first verdict, once the unit commits, our
    ///   unacked DMs to the sender are sealed again (phase P5b, ``resealRecentDirectMessages(to:)``) and our group seeds
    ///   go to it again, forced past its outbox's ack (phase P6b, ``flushPendingGroupKeys(for:force:)``);
    /// - a group key (2): its seeds adopted into the group form's store, joined to this unit, when the roster admits the
    ///   sender (phase P6a2, ``adoptGroupSeeds(_:from:)``), the ack and the custody replay after the commit;
    /// - a group key's ack (4): the seed outbox's row moved (``recordSeedAck(_:from:)``);
    /// - a presence key (11): its keys filed for the sender by era (``applyPresenceKey(_:from:under:)``), counted after the
    ///   commit;
    /// - a key request (3): nothing beyond the chain's advance; at its first verdict, once the unit commits, our current
    ///   seeds go to the requester, floored (phase P6b, ``redistributeGroupKey(in:to:)``, `:1339-1341`);
    /// - every code this build does not know: nothing beyond the chain's advance, which still commits, as Kotlin does with
    ///   one it does not know (`:1379-1384`, the no-op at `:1430`). That includes a scope config (7), which Android
    ///   applies since knit-next ADR 2026-10.8kfx (`:1425-1428`), writing the pair's spool relays in the same commit. This
    ///   port takes it as unknown on purpose: knit-next's `docs/WIRE_COMPAT.md` (`:818-828`) promises that a build without
    ///   the spool consumes ctl 7 as a chain-advancing no-op, and the spool's scopes are left out here (`crypto.md`,
    ///   "Control codes"; knit-ios #15). `aSealedScopeConfigAdvancesTheChainAndLeavesNothing` pins it.
    ///
    /// A group key and its ack apply at every origin, the start's replay included: an adoption goes by the sender's own
    /// `(epoch, mintedAt)` against the newest mint held, never a stamp of ours, so a seed opened again is acknowledged
    /// again with no chain moved, and an ack only ever raises the outbox's epoch.
    ///
    /// The start's replay (`origin`) applies no reaction and no profile, and commits only the chain's advance for them.
    /// Both are ordered by a stamp clamped to our clock at the first open (``clampFuture(_:)``), which a later open cannot
    /// reproduce: a reaction or presentation first opened from a peer running more than five minutes fast would apply
    /// again higher and outrank a newer one. Only one whose first verdict never committed is lost that way, as it is in
    /// Kotlin, which re-opens nothing from its own custody. Nor does it re-seal for a reset: that reset's first verdict,
    /// if it had one, came before the restart and re-sealed then, and the replay meets it again for a day.
    ///
    /// A presence key (11) applies at every origin, inside the unit, filed under the era the open committed (`under`,
    /// ``applyPresenceKey(_:from:under:)``): its verdict goes by the sender's own generations and the root's tag, never a
    /// stamp of ours, so one opened again changes nothing. A refusal never abandons the open, and the chain still advances.
    ///
    /// `route` is where it came from: its `origin`, and its plane (``RatchetInbound/Route/plane``), which the row records
    /// and every tick it flips, a sealed receipt's or the inline acks of the DM that carried them.
    func arrival(
        of content: MessageContent, _ envelope: RelayEnvelope, from sender: NodeId, route: RatchetInbound.Route, under: OpenedUnder
    ) -> RatchetArrival {
        let (origin, plane) = (route.origin, route.plane)
        var arrival = RatchetArrival()
        guard let ctl = content.ctl else {
            arrival.message = storeDelivered(envelope, Self.delivered(content), sender: sender, recipient: nodeId, plane: plane)
            arrival.delivered = applySealedReceipts(RatchetInbound.acknowledged(ack: nil, acks: content.acks), from: sender, via: plane)
            return arrival
        }
        switch ctl {
        case MessageContent.Control.receipt:
            arrival.delivered = applySealedReceipts(
                RatchetInbound.acknowledged(ack: content.ack, acks: content.acks), from: sender, via: plane)
        case MessageContent.Control.reaction where origin == .firstVerdict:
            (arrival.reacted, arrival.refusedReaction) = applySealedReaction(content.rp, from: sender, sentAt: envelope.sentAt)
        case MessageContent.Control.profile:
            // The mark is the frame's, at every origin; whether it raises a request is decided after the commit, on the live
            // era alone (ADR 2026-11.a25p). The presentation applies at its first verdict alone, as before.
            arrival.markedIntro = content.pr?.contactRequest == true
            if origin == .firstVerdict {
                arrival.presentation = applySealedPresentation(content.pr, from: sender)
            }
        case MessageContent.Control.groupKey:
            arrival.seeds = adoptGroupSeeds(content.gk, from: sender)
        case MessageContent.Control.groupKeyAck:
            arrival.seedAcked = recordSeedAck(content.gk, from: sender)
        case MessageContent.Control.groupKeyRequest where origin == .firstVerdict:
            // Answered after the commit, never from the start's replay, whose request was answered before the restart.
            arrival.keyRequest = content.gk?.groupId
        case MessageContent.Control.presenceKey:
            // Never fed to the reset heuristic, and counted only once the unit commits (`applyCtlInTxn`'s arm,
            // `InboundPipeline.kt:1941-1943` at knit-next `cad69c77b`).
            arrival.presenceKey = applyPresenceKey(content.pk, from: sender, under: under)
        case MessageContent.Control.sessionReset where origin == .firstVerdict:
            // However its open went: a root adopted, a race won or lost, or a marker under the session held
            // (`InboundPipeline.kt:1313-1324`). The re-seal is a send, so it waits for the commit.
            arrival.resealsUnacked = true
        case MessageContent.Control.pqRoot:
            // The post-quantum re-root (the `pqxdh` contract, §9): the replacement it rode is all. No re-seal, no seed flush,
            // no row; our answer to its init confirms the sender, with no echo.
            break
        default:
            break
        }
        return arrival
    }

    /// The work an opened frame left, once its unit has committed: the ticks it flipped and the reaction it applied are
    /// announced, a refused reaction counted, a moved profile's photo fetched or let go, a message delivered as
    /// ``deliverChat(_:_:sender:recipient:route:)``'s second half delivers one, its acknowledgement included, a reset's
    /// first verdict answered with our unacked DMs sealed again and our group seeds sent again (`handleCtlDm`'s follow-up,
    /// `InboundPipeline.kt:1316-1324`), a key request answered (`:1339-1341`), and a seed worth acknowledging acknowledged,
    /// then the sender's frames in that group our custody holds opened again (`:1327-1332`). The group facade's floor moved
    /// before this ran (``settleSeeds(_:)``).
    func finish(_ arrival: RatchetArrival, _ envelope: RelayEnvelope, from sender: NodeId, via hop: NodeId?) {
        for id in arrival.delivered {
            events.append(.delivered(messageId: id))
        }
        if let reacted = arrival.reacted {
            events.append(.reacted(reacted))
        }
        if arrival.refusedReaction {
            drop(.reactionRefused, envelope)
        }
        if let verdict = arrival.presenceKey {
            notePresenceKey(verdict, envelope)
        }
        if let presentation = arrival.presentation {
            followPresentation(presentation, of: sender)
        }
        if let message = arrival.message {
            announce(message, envelope, sender: sender, via: hop)
        }
        if let ack = arrival.seedAcked {
            groupFloors.seedAcked(in: ack.group, by: sender, epoch: ack.epoch)
        }
        if arrival.resealsUnacked {
            // Its seeds' back-off drops back first, so the forced re-send meets the first floor (ADR 2026-12.a4f2).
            groupFloors.seedsReset(by: sender)
            resealRecentDirectMessages(to: sender)
            // A ctl is never a row, so the re-seal cannot bring back a seed the wiped peer lost: forced, since its outbox
            // row's ack predates the wipe (`InboundPipeline.kt:1320-1324`).
            flushPendingGroupKeys(for: sender, force: true)
        }
        if let group = arrival.keyRequest {
            // Its back-off drops back first, so the answer meets the first floor (ADR 2026-12.a4f2).
            groupFloors.seedRequested(in: group, by: sender)
            redistributeGroupKey(in: group, to: sender)
        }
        if let seeds = arrival.seeds, let epoch = seeds.ackEpoch {
            acknowledgeSeeds(epoch, in: seeds.group, to: sender)
            // The seed, or its re-distribution, may open frames we already carry, which nobody serves us again.
            replayCustodiedGroupFrames(in: seeds.group, from: sender)
        }
    }

    /// Sealed receipts, inside the unit (`applySealedReceipt`, `InboundPipeline.kt:1669-1679`): each id flips our tick
    /// only under the forged-ack guard (``isOurs(_:acknowledgedBy:)``), and the ids whose tick moved are answered. A sealed
    /// receipt purges nothing, here or anywhere: a carrier cannot read it, so the delivered DM leaves every custody, ours
    /// included, on its TTL (ADR 2026-09.p6nb, amended). A tick that flips records `plane`, the one the frame that carried
    /// the receipt came by; one already flipped keeps the plane of the receipt that flipped it (`MessageDao.kt:190-207`).
    private func applySealedReceipts(_ ids: [String], from sender: NodeId, via plane: DeliveryPlane) -> [String] {
        ids.filter { isOurs($0, acknowledgedBy: sender.string) && stores.messages.markDelivered($0, via: plane) }
    }

    /// A sealed reaction in DM form, inside the unit (`applySealedReaction`, `InboundPipeline.kt:1689-1701`): applied last
    /// writer wins on the frame's signed `sentAt`, clamped, with the authenticated sender as the reactor, under the rule
    /// the cleartext frame meets here, one emoji of at most 32 UTF-16 units (ADR 2026-10.ehe6), which the chain's advance
    /// never waits on. Answers the reaction to announce, for a held message, and whether it was refused.
    func applySealedReaction(_ payload: ReactionContent?, from sender: NodeId, sentAt: Int64) -> (ReactionRecord?, Bool) {
        guard let payload else {
            return (nil, false)
        }
        if let emoji = payload.emoji, !TextLimits.isAcceptedReaction(emoji) {
            return (nil, true)
        }
        let reaction = ReactionRecord(messageId: payload.messageId, reactor: sender, emoji: payload.emoji, updatedAt: clampFuture(sentAt))
        guard stores.messages.applyReaction(reaction), stores.messages.message(payload.messageId)?.kind == .message else {
            return (nil, false)
        }
        return (reaction, false)
    }

    /// A sealed profile, inside the unit (`applySealedProfile`, `InboundPipeline.kt:1602-1654`): the presentation alone,
    /// on the presentation's watermark, the sender's own `version` clamped, which a re-served stale one cannot undo. It
    /// never touches the pinned key, the prekey, the device tag or the capabilities, which move only on the cleartext
    /// profile, the one that certifies itself, and it never makes a row for a sender nobody pinned. An unversioned one
    /// cannot be ordered, so it is ignored. Answers the row before and after, when it moved. Android also replaces the
    /// sender's supporter badges here since knit-next ADR 2026-10.r99s (`:1635-1646`), which this port drops
    /// (knit-ios #10).
    ///
    /// From a sender whose DM is not accepted, the photo is held (ADR 2026-11.a25p, as Android holds it): the name, status
    /// and open-to-chat apply, the row's photo fields stay as they stand, and nothing is wanted after the commit, so no blob
    /// want tells anyone that we opened their intro. The photo comes with their cleartext profile, or with their first sealed
    /// one once the user adds them. Acceptance is read inside the unit, so a store that cannot answer fails it.
    private func applySealedPresentation(_ payload: ProfilePayload?, from sender: NodeId) -> RatchetArrival.Presentation? {
        guard let payload, let existing = stores.peers.peer(sender) else {
            return nil
        }
        let version = clampFuture(payload.version)
        guard version > 0, version >= existing.updatedAt else {
            return nil
        }
        var record = existing
        // Cleaned to one line and cut, as a cleartext profile is (`InboundPipeline.kt:1662,1667`, knit-next #228).
        record.name = TextLimits.cleanReceived(payload.name, limit: TextLimits.displayName)
        record.status = TextLimits.cleanReceived(payload.status, limit: TextLimits.status)
        record.openToChat = payload.openToChat
        let photoHeld = !Acquaintances(reading: self).knows(sender)
        if !photoHeld {
            (record.advertisedAvatarHash, record.avatarHash) = photo(advertised: payload.avatarHash, over: existing)
        }
        record.updatedAt = version
        guard record != existing else {
            return nil
        }
        stores.peers.upsert(record)
        return RatchetArrival.Presentation(before: existing, after: record, photoHeld: photoHeld)
    }

    /// The photo a sealed profile leaves its sender with, by the rule a cleartext one meets (`photoFrom`, and
    /// `resolveAvatarHash`, `InboundPipeline.kt:3992-4001`): the hash it advertises, and the photo shown, which follows it
    /// once its bytes are held, no larger than the photo's ceiling (``isAdoptablePhoto(_:)``, ADR 2026-10.r88m), and
    /// otherwise stays. None clears both, and a hash that is not one leaves the shown photo. Held bytes over the ceiling are
    /// only left unshown here, inside the unit, where a release does nothing: ``followPresentation(_:of:)`` declines them
    /// once it commits.
    private func photo(advertised text: String?, over existing: PeerRecord) -> (advertised: BlobHash?, shown: BlobHash?) {
        guard let text else {
            return (nil, nil)
        }
        guard let hash = BlobHash(text) else {
            return (nil, existing.avatarHash)
        }
        return (hash, isAdoptablePhoto(hash) ? hash : existing.avatarHash)
    }

    /// After the commit, what a moved presentation earns, as a cleartext profile's does (``handleProfile(_:_:)``): the
    /// peer is announced, a photo it advertises and does not show is declined when its held bytes are over the photo's
    /// ceiling, and otherwise asked of someone other than a linked sender, who pushes its own, under that ceiling
    /// (``followAdvertisedPhoto(_:of:askingLinked:)``), and the photo it replaced is let go.
    private func followPresentation(_ presentation: RatchetArrival.Presentation, of sender: NodeId) {
        events.append(.peerUpdated(sender))
        // A photo held for a stranger is neither wanted nor let go (ADR 2026-11.a25p).
        guard !presentation.photoHeld else {
            return
        }
        let after = presentation.after
        if let advertised = after.advertisedAvatarHash, after.avatarHash != advertised {
            followAdvertisedPhoto(advertised, of: sender, askingLinked: false)
        }
        if let replaced = presentation.before.avatarHash, replaced != after.avatarHash {
            releaseBlob(replaced)
        }
    }
}

/// What a DM ratchet frame that opened leaves for after its unit commits: everything the engine does that is not a store
/// write, gathered inside the unit, where nothing may happen yet.
internal struct RatchetArrival {
    /// A sealed profile's presentation, the row before and after.
    struct Presentation {
        /// The row before.
        let before: PeerRecord
        /// The row after.
        let after: PeerRecord
        /// Whether its photo was held, its sender's DM not accepted: the photo fields did not move, and nothing is wanted.
        let photoHeld: Bool
    }

    /// The message it was, stored: announced and acknowledged after the commit. `nil` for a ctl.
    var message: StoredDelivery?
    /// Our messages whose tick a receipt, or the message's inline acks, flipped.
    var delivered: [String] = []
    /// A reaction applied to a message we hold, to announce.
    var reacted: ReactionRecord?
    /// Whether a reaction was refused, to count.
    var refusedReaction = false
    /// The presentation a sealed profile moved.
    var presentation: Presentation?
    /// Whether it was a reset's first verdict, which has us seal our unacked DMs to its sender again and send it our
    /// group seeds again.
    var resealsUnacked = false
    /// The group a key request's first verdict asks our seeds for, answered once the unit commits (phase P6b).
    var keyRequest: String?
    /// The group and epoch a key ack acknowledged, its outbox row there: the re-send floor drops back after the commit when
    /// the ack covers the epoch it was stamped with.
    var seedAcked: SeedAck?
    /// The seeds a group key adopted, joined to the unit, whose floor settles and whose ack goes once it commits.
    var seeds: SeedAdoption?
    /// Whether it was a sealed profile marked as a contact request (ADR 2026-11.a25p), at any origin: after the commit, a
    /// request may be recorded for its sender (``MeshEngine/recordContactRequest(from:initEph:now:)``).
    var markedIntro = false
    /// What a presence key did to the keys held for its sender, to count once the unit commits; `nil` for any other frame
    /// and for a ctl 11 that carries no key.
    var presenceKey: PresenceKeyPolicy.Verdict?
}

/// What one `CTL_GROUP_KEY` adopted inside its DM's unit (phase P6a2), for after that unit commits.
internal struct SeedAdoption {
    /// The group its seeds are for, as the payload names it.
    let group: String
    /// The highest epoch worth acknowledging, or `nil` for none: a seed refused as stale or past the floor earns no ack.
    let ackEpoch: Int?
    /// How many chains were freshly adopted, to count.
    let freshChains: Int
    /// The group facade's floor, moved once the unit commits.
    let settlement: GroupRatchetSessions.Settlement
}

/// What one `CTL_GROUP_KEY_ACK` acknowledged, its outbox row found inside its DM's unit, for the seed re-send floor after
/// that unit commits (ADR 2026-12.a4f2).
internal struct SeedAck {
    /// The group the ack names.
    let group: String
    /// The epoch it acknowledges.
    let epoch: Int
}
