import KnitCrypto
import KnitMesh
import KnitStore
import KnitWire

/// The JSON shapes of what a reply or an event names: a peer, a message, a carried frame, the mesh's tables.
internal enum ControlLines {
    /// A pinned peer, with the name Android would show, the safety number both sides should read, whether we blocked
    /// them, and the id of the ratchet prekey we pinned for them, or `null` (ADR 2026-10.5sk9). `bundle` is ours.
    static func fields(of peer: PeerRecord, bundle: PublicKeyBundle, blocked: Bool) -> [String: JSONValue] {
        let node = peer.nodeId.string
        return [
            "peer": .string(node),
            "name": .string(peer.name),
            "displayName": .string(Alias.displayName(stored: peer.name, nodeId: node)),
            "alias": .string(Alias.alias(for: node)),
            "status": .string(peer.status),
            "openToChat": .bool(peer.openToChat),
            "verified": .bool(peer.verified),
            "blocked": .bool(blocked),
            "capabilities": .text(peer.capabilities.map { Capabilities(rawValue: $0).hex }),
            "prekeyId": peer.prekey.map { .int(Int64($0.id)) } ?? .null,
            "avatarHash": .text(peer.avatarHash?.string),
            "advertisedAvatarHash": .text(peer.advertisedAvatarHash?.string),
            "safetyNumber": .string(
                SafetyNumber.compute(
                    selfNodeId: bundle.nodeId.string,
                    selfBundle: bundle.encoded,
                    peerNodeId: node,
                    peerBundle: peer.publicKey
                )
            ),
        ]
    }

    static func fields(of record: MessageRecord) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "id": .string(record.id),
            "from": .string(record.senderId.string),
            "to": .text(record.recipientId?.string),
            "conv": .string(record.conversationId),
            "body": .string(record.body),
            "sentAt": .int(record.sentAt),
            "arrivedAt": record.arrivedAt.map(JSONValue.int) ?? .null,
            "delivered": .bool(record.delivered),
            "pendingKey": .bool(record.pendingKey),
            "kind": .int(Int64(record.kind.rawValue)),
            "attachmentHash": .text(record.attachment?.hash.string),
            "attachmentMime": .text(record.attachment?.mime),
            // The `DeliveryPlane` code its first evidence came by (knit-next ADR 2026-10.e42d): the first copy stored of
            // someone else's message, the receipt that flipped our tick. A code, never a relay or a scope.
            "via": .int(record.receivedVia.rawValue),
        ]
        // The people it mentions, as it came or went (ADR 2026-10.nbhj), as Android's bridge reports them since A8.
        if !record.mentions.isEmpty {
            fields["mentions"] = .array(
                record.mentions.map { .object(["nodeId": .string($0.nodeId), "name": .string($0.name)]) })
        }
        // A reply's quote, as it came or went (ADR 2026-10.mn29); Android's bridge reports `replyToId` and `replyToAuthor`.
        if let reply = record.replyTo {
            fields["replyTo"] = .object([
                "id": .string(reply.messageId),
                "authorId": .string(reply.authorId),
                "author": .string(reply.author),
                "snippet": .string(reply.snippet),
                "hasAttachment": .bool(reply.hasAttachment),
                // How far this node checked it, and the filter's verdict on its words (knit-next ADR 2026-10.gpa3), as
                // Android's bridge reports `replyCheck` and `replyToFlagged`.
                "check": .int(Int64(record.replyCheck.rawValue)),
                "moderation": .int(Int64(record.quoteModeration.rawValue)),
            ])
        }
        return fields
    }

    /// A group as this node holds it: its name, the members still in it and those who left, in roster order, and its
    /// photos: the one it decided on and the one it shows (ADR 2026-11.ra3t). A decided hash a peer wrote is printed only
    /// when it is a blob hash, `null` otherwise.
    static func fields(of group: GroupRecord) -> [String: JSONValue] {
        [
            "id": .string(group.id),
            "name": .string(group.name),
            "createdBy": .string(group.createdBy),
            "members": .array(group.members.map(JSONValue.string)),
            "departed": .array(group.departed.map(JSONValue.string)),
            "left": .bool(group.hasLeft),
            "photoHash": .text(group.photoHash.flatMap(BlobHash.init)?.string),
            "photoShownHash": .text(group.photoShownHash?.string),
        ]
    }

    /// A carried frame's addressing, for the `custody` reply. A sealed chat also names who its keys are wrapped to,
    /// which is who can open it: for a group message, the members its sender held keys for. It also gives its seal's `v`,
    /// 1 or the ratchet's 2 and 3, and `groupForm` when it carries the group form's header, so an interop run reads the
    /// form each frame went in (ADR 2026-10.5sk9). A ratchet frame wraps no keys.
    static func describe(_ envelope: RelayEnvelope) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(envelope.id),
            "type": .string(envelope.type.rawValue),
            "from": .string(envelope.senderId),
            "to": .text(envelope.recipientId),
            "group": .text(envelope.group?.id),
            "sentAt": .int(envelope.sentAt),
        ]
        if envelope.type == .chat, let enc = (try? ChatContent(decoding: envelope.payload))?.enc {
            fields["wrappedTo"] = .array(enc.keys.map { .string($0.to) })
            fields["v"] = .int(Int64(enc.version))
            fields["groupForm"] = .bool(enc.groupRatchet != nil)
        }
        return .object(fields)
    }

    /// A `link` event for each peer that came up or went down between `before` and `after`.
    static func linkChanges(from before: [Neighbor], to after: [Neighbor]) -> [String] {
        let was = Set(before.map(\.nodeId))
        let now = Set(after.map(\.nodeId))
        let ups = after.filter { !was.contains($0.nodeId) }.map { neighbor in
            JSONValue.object([
                "event": "link", "peer": .string(neighbor.nodeId.string), "up": true,
                "version": .int(Int64(neighbor.protocolVersion)), "capabilities": .string(neighbor.capabilities.hex),
            ])
            .line
        }
        let downs = before.filter { !now.contains($0.nodeId) }.map { neighbor in
            JSONValue.object(["event": "link", "peer": .string(neighbor.nodeId.string), "up": false]).line
        }
        return ups + downs
    }

    /// The mesh's in-memory tables, which a soak watches level off.
    static func describe(_ footprint: MeshFootprint) -> JSONValue {
        [
            "seen": .int(Int64(footprint.seen)),
            "pendingRelays": .int(Int64(footprint.pendingRelays)),
            "tombstones": .int(Int64(footprint.tombstones)),
            "earlyReceipts": .int(Int64(footprint.earlyReceipts)),
            "parked": .int(Int64(footprint.parked)),
            "owedTicks": .int(Int64(footprint.owedTicks)),
            "cachedProfiles": .int(Int64(footprint.cachedProfiles)),
            "missingKeys": .int(Int64(footprint.missingKeys)),
            "channels": .int(Int64(footprint.channels)),
            "crossings": .int(Int64(footprint.crossings)),
            "wantedBlobs": .int(Int64(footprint.wantedBlobs)),
            "servedBlobs": .int(Int64(footprint.servedBlobs)),
            "arrivingFiles": .int(Int64(footprint.arrivingFiles)),
            "queuedFiles": .int(Int64(footprint.queuedFiles)),
        ]
    }

    /// What the blinded-advert reader did (ADR 2026-11.sv5t), counts only: never a tag, a key or a handle.
    static func describe(_ aliases: LinkManager.AliasCounters) -> JSONValue {
        [
            "tagsHeard": .int(Int64(aliases.tagsHeard)), "resolvedByKey": .int(Int64(aliases.resolvedByKey)),
            "resolvedByClaim": .int(Int64(aliases.resolvedByClaim)), "resolvedByHint": .int(Int64(aliases.resolvedByHint)),
            "unresolvedForms": .int(Int64(aliases.unresolvedForms)), "formsEvicted": .int(Int64(aliases.formsEvicted)),
            "tagDials": .int(Int64(aliases.tagDials)), "tagDialsProven": .int(Int64(aliases.tagDialsProven)),
            "claimsRecorded": .int(Int64(aliases.claimsRecorded)), "claimsDropped": .int(Int64(aliases.claimsDropped)),
            "claimsVoided": .int(Int64(aliases.claimsVoided)), "keyProofMismatches": .int(Int64(aliases.keyProofMismatches)),
            "tagNextTaken": .int(Int64(aliases.tagNextTaken)), "tagNextRefused": .int(Int64(aliases.tagNextRefused)),
            "contacts": .int(Int64(aliases.contacts)), "expectedTags": .int(Int64(aliases.expectedTags)),
        ]
    }

    /// What the presence keys did (ADR 2026-11.sv5t, ADR 2026-11.prsp), counts and our own current generation only: never
    /// a key or a peer. `ownGeneration` is a wall-clock millisecond value that dates our latest mint, a block's fresh pair
    /// included; it reaches only the debug bridge and knit-peer.
    static func describe(_ keys: PresenceKeyCounts) -> JSONValue {
        [
            "stored": .int(Int64(keys.stored)), "replaced": .int(Int64(keys.replaced)), "leavers": .int(Int64(keys.leavers)),
            "ownGeneration": keys.ownGeneration.map(JSONValue.int) ?? .null, "rotations": .int(Int64(keys.rotations)),
            "mintsFailed": .int(Int64(keys.mintsFailed)), "sent": .int(Int64(keys.sent)), "sendsFailed": .int(Int64(keys.sendsFailed)),
            "markWrites": .int(Int64(keys.markWrites)), "marksDurable": .int(Int64(keys.marksDurable)),
            "markRefused": .int(Int64(keys.markRefused)), "markNotFull": .int(Int64(keys.markNotFull)),
            "markFailed": .int(Int64(keys.markFailed)),
        ]
    }

    /// What the links did with FILE records: whole files in, files dropped as they streamed, files out, and of those the
    /// ones that streamed only a resuming asker's tail (knit-next ADR 2026-10.wtyc), and the files in whose stream was
    /// spliced onto a prefix we kept (knit-ios #2).
    static func describe(_ files: FileCounts) -> JSONValue {
        [
            "received": .int(Int64(files.received)), "refused": .int(Int64(files.refused)), "sent": .int(Int64(files.sent)),
            "resumedOut": .int(Int64(files.resumedOut)), "resumedIn": .int(Int64(files.resumedIn)),
        ]
    }

    /// What the blob holder query did, by Android's debug bridge's names less their `blob` prefix (knit-next ADR
    /// 2026-10.6e5t): queries sent, answered and refused, answers taken and ignored, and the fetches, confirms, fallbacks,
    /// blind asks and pulls they led to. Then the progress reports and withdrawals sent and taken (knit-next ADR
    /// 2026-10.nsr7), the echoes declined and pulls withheld (knit-next ADR 2026-10.2drc), and the spliced files that failed
    /// their hash (`splicesRefused`, knit-ios #2). Last, the echoes' fetches held back and files refused for the echo budget,
    /// and the serves not queued behind a full link (`echoFetchesHeld`, `echoFilesRefused`, `servesRefused`, knit-ios #20),
    /// and the holders passed over for a profile photo past its ceiling (`photosOverCeiling`, ADR 2026-10.r88m).
    static func describe(_ blobs: BlobCounts) -> JSONValue {
        [
            "queriesSent": .int(Int64(blobs.queriesSent)),
            "queriesAnswered": .int(Int64(blobs.queriesAnswered)),
            "queriesRefused": .int(Int64(blobs.queriesRefused)),
            "answersTaken": .int(Int64(blobs.answersTaken)),
            "answersIgnored": .int(Int64(blobs.answersIgnored)),
            "fetches": .int(Int64(blobs.fetches)),
            "confirms": .int(Int64(blobs.confirms)),
            "fallbacks": .int(Int64(blobs.fallbacks)),
            "blindAsks": .int(Int64(blobs.blindAsks)),
            "pullThroughs": .int(Int64(blobs.pullThroughs)),
            "progressSent": .int(Int64(blobs.progressSent)),
            "progressTaken": .int(Int64(blobs.progressTaken)),
            "cancelsSent": .int(Int64(blobs.cancelsSent)),
            "cancelsTaken": .int(Int64(blobs.cancelsTaken)),
            "asksParked": .int(Int64(blobs.asksParked)),
            "echoesDeclined": .int(Int64(blobs.echoesDeclined)),
            "pullsWithheld": .int(Int64(blobs.pullsWithheld)),
            "splicesRefused": .int(Int64(blobs.splicesRefused)),
            "echoFetchesHeld": .int(Int64(blobs.echoFetchesHeld)),
            "echoFilesRefused": .int(Int64(blobs.echoFilesRefused)),
            "servesRefused": .int(Int64(blobs.servesRefused)),
            "photosOverCeiling": .int(Int64(blobs.photosOverCeiling)),
        ]
    }

    static func describe(_ counters: Router.Counters) -> JSONValue {
        [
            "admitted": .int(Int64(counters.admitted)),
            "deduplicated": .int(Int64(counters.deduplicated)),
            "refused": .int(Int64(counters.refused)),
            "nonCanonical": .int(Int64(counters.nonCanonical)),
            "relayed": .int(Int64(counters.relayed)),
            "suppressed": .int(Int64(counters.suppressed)),
            "handedOn": .int(Int64(counters.handedOn)),
            "reopenGuardsArmed": .int(Int64(counters.reopenGuardsArmed)),
            "guardedDelivered": .int(Int64(counters.guardedDelivered)),
            "reopenedUnverified": .int(Int64(counters.reopenedUnverified)),
            "reopenedSpent": .int(Int64(counters.reopenedSpent)),
            "reopenedUnread": .int(Int64(counters.reopenedUnread)),
        ]
    }
}
