import KnitStore
import KnitWire

/// A group's photo's bytes: fetched, shown and kept (ADR 2026-11.ra3t, items 1 to 5 and 9; knit-next ADR 2026-09.nxcq).
/// The row holds two hashes: the decided photo, which a frame moves and our frames repeat, and the shown photo, which
/// follows it once the bytes are here (``GroupRecord/photoShownHash``). The row is the durable want: what is missing is
/// read from it at every re-arm, never kept.
///
/// Where Kotlin keeps and shows a photo any group row names (`countByPhotoHash`, `settleArrivedGroupPhoto` at knit-next
/// `f018bc8ce`), this port names, shows and fetches one only for a group we have not left and that is accepted, as the
/// photos a message carries are (``conversationsNamed(among:_:)``, ``conversationsFetched(among:_:)``, knit-ios #21): a
/// stranger who lists us in a group would otherwise pin a file of up to 8 MiB past the echo budget and the sweep, and draw
/// it in Requests (item 2). A group's photo keeps a face's ceiling (``FileIntake/maxAvatarBytes``, item 3), and a hash that
/// is not a ``BlobHash`` is never wanted or shown (item 5). This is local state alone: what a neighbour is asked for and
/// served is the blob exchange's as for any photo, and custody reads none of it.
extension MeshEngine {
    // MARK: Deciding

    /// The work after a roster frame's unit committed (``reconcile(_:from:_:seedPinning:origin:)``): the app told of a group
    /// that moved, the decided photo the frame replaced let go unless the row still shows it, then the photo pending.
    ///
    /// The photo pending is `decidedPhoto`, the one the frame took, or else, for a frame re-asserting it, the decided photo
    /// the row does not show yet while no want of ours stands for it, so a want lost to a restart or the sweep comes back
    /// with the group's next frame, as Kotlin's `groupPhotoDecision` re-arms its `pull` (`InboundPipeline.kt:3839-3871`).
    /// Held, it is shown under the gate every show takes (``settleGroupPhotos(_:in:releasing:)``). Not held, it is wanted
    /// as a photo of `sender` first, the member likeliest to hold it, once the group is accepted, with `sender` counted
    /// among its posters only when this frame moved the decision (`settleGroupPhotoBlobs`, `:3920-3936`): a stranger's group
    /// is a message request, whose photo waits for the accept. The bytes a want brings are shown only under the gate of the
    /// rows, which counts no frame's sender.
    func rosterCommitted(_ group: GroupRecord, over existing: GroupRecord?, decidedPhoto: BlobHash?, from sender: NodeId) {
        if group != existing {
            events.append(.groupChanged(group.id))
        }
        if decidedPhoto != nil, let replaced = existing.flatMap(Self.decidedPhoto), replaced != group.photoShownHash {
            releaseBlob(replaced)
        }
        let pending: BlobHash
        if let decidedPhoto {
            pending = decidedPhoto
        } else if let decided = Self.decidedPhoto(of: group), !blobExchange.isWanted(decided) {
            pending = decided
        } else {
            return
        }
        guard group.photoShownHash != pending, !group.hasLeft, !isRefusedPhoto(pending) else {
            return
        }
        if stores.blobs.contains(pending) {
            settleGroupPhotos(pending, in: [group.id], releasing: false)
            return
        }
        // The sender counts only for the frame that moved the decision: a re-assertion, a start's replay among them, reads the
        // rows alone, so bytes fetched for a group no post accepts yet, and swept unnamed, are fetched once per decision.
        let decider = decidedPhoto == nil ? nil : sender
        guard acceptsGroupPhoto(group.id, decidedBy: decider, Acquaintances(reading: self), blocked: stores.blocks.blockedNodeIds()) else {
            log.log(.debug, "mesh group photo \(LinkManager.shown(pending.string)) from \(sender) not fetched (message request)")
            return
        }
        // No deadline, and none moved: a group's photo reads no message's window (`PullThroughGate`).
        wantBlob(pending, author: sender, via: nil, asker: nil, reach: .own(until: nil, rederived: false), kind: .photo)
    }

    // MARK: Showing

    /// Shows `hash`, just landed, on every group we have not left that decides it and does not show it yet
    /// (`settleArrivedGroupPhoto`, `InboundPipeline.kt:3947-3964`), beside a peer's face (``adoptAvatar(_:landedAsEcho:)``):
    /// the rows say which, so a pull re-armed after a restart lands as well as one this session asked for. An echo's bytes
    /// declined as a photo stay for their asker, as a face's do.
    func adoptLandedPhoto(_ hash: BlobHash, landedAsEcho: Bool) {
        adoptAvatar(hash, landedAsEcho: landedAsEcho)
        let waiting = stores.groups.groups().filter { group in
            !group.hasLeft && Self.decidedPhoto(of: group) == hash && group.photoShownHash != hash
        }
        settleGroupPhotos(hash, in: waiting.map(\.id), releasing: !landedAsEcho)
    }

    /// Shows the held `hash` on each of `groupIds` that is accepted (``acceptsGroupPhoto(_:decidedBy:_:blocked:)``, no frame's
    /// sender counted), each row and its acceptance re-read in a unit of its own (``showGroupPhoto(_:in:)``). Bytes over the
    /// face's ceiling, held because a message or an echo names them, are never shown: once any of `groupIds` is accepted they
    /// are declined as a photo for the session, and let go when `releasing` says so (``declinePhoto(_:releasing:)``, ADR
    /// 2026-10.r88m), as Kotlin's #282 holds a group's photo to a face's ceiling. A request group moves nothing, the refusal
    /// included, so a stranger's roster cannot make us refuse a hash.
    func settleGroupPhotos(_ hash: BlobHash, in groupIds: [String], releasing: Bool) {
        guard !groupIds.isEmpty else {
            return
        }
        guard isAdoptablePhoto(hash) else {
            let known = Acquaintances(reading: self)
            let blocked = stores.blocks.blockedNodeIds()
            if !isRefusedPhoto(hash), groupIds.contains(where: { acceptsGroupPhoto($0, decidedBy: nil, known, blocked: blocked) }) {
                declinePhoto(hash, releasing: releasing)
            }
            return
        }
        for groupId in groupIds {
            showGroupPhoto(hash, in: groupId)
        }
    }

    /// Moves group `groupId`'s shown photo to `hash` in a unit of its own, which re-reads the row and its acceptance: only
    /// while we are in the group, it still decides `hash`, shows another, and is accepted, so a newer photo decided since,
    /// or a leave, wins. The photo it stops showing goes once the unit commits, and the app hears of it. A unit that does
    /// not commit shows nothing, and the next re-arm reads the row again.
    private func showGroupPhoto(_ hash: BlobHash, in groupId: String) {
        let unit = stores.transactor.atomically { () -> [BlobHash]? in
            guard var group = stores.groups.group(groupId), !group.hasLeft, Self.decidedPhoto(of: group) == hash,
                group.photoShownHash != hash,
                acceptsGroupPhoto(groupId, decidedBy: nil, Acquaintances(reading: self), blocked: stores.blocks.blockedNodeIds())
            else {
                return nil
            }
            let replaced = [group.photoShownHash].compactMap(\.self)
            group.photoShownHash = hash
            stores.groups.save(group)
            return replaced
        }
        guard case .committed(let replaced) = unit else {
            return
        }
        log.log(.info, "mesh group \(groupId) shows its photo \(LinkManager.shown(hash.string))")
        for gone in replaced {
            releaseBlob(gone)
        }
        events.append(.groupChanged(groupId))
    }

    /// Clears every group's shown photo whose held bytes are over the face's ceiling, as one shown before the ceiling was,
    /// and answers the hashes to decline (``clearOversizePhotos()``). A size that cannot be read keeps it shown.
    func clearOversizeGroupPhotos() -> Set<BlobHash> {
        var declined: Set<BlobHash> = []
        for var group in stores.groups.groups() {
            guard let shown = group.photoShownHash, isOverPhotoCeiling(shown) else {
                continue
            }
            group.photoShownHash = nil
            stores.groups.save(group)
            events.append(.groupChanged(group.id))
            declined.insert(shown)
        }
        return declined
    }

    // MARK: Wanting

    /// The re-arm's half for groups (``rewantMissingBlobs(sparing:)``, after the rows' wants as `groupPhotosToFetch` comes
    /// after them in `MeshManager.kt:3862-3866`): for each accepted group we have not left that decides a ``BlobHash``, held
    /// bytes are shown (``settleGroupPhotos(_:in:releasing:)``), so bytes that came some other way, or before the accept, show
    /// with no group frame; and bytes not held are wanted as a photo with no author, under the face's ceiling, whether or
    /// not the row shows that hash already, since a request's bytes may have been swept before the accept. Kotlin wants
    /// only a photo not yet shown (`photoHashesNeedingFetch`). A hash in `besides` is wanted already by this pass, and its
    /// want keeps its kind and deadline. Held bytes are never released here: an echo's may still be its asker's.
    ///
    /// The rows are read outside a store unit, so a failed read wants and shows nothing until the next pass. Each show
    /// re-reads its row in a unit of its own.
    func rearmGroupPhotos(besides wanted: Set<BlobHash>) -> [BlobExchange.OwnWant] {
        let known = Acquaintances(reading: self)
        let blocked = stores.blocks.blockedNodeIds()
        var held: [(hash: BlobHash, groupId: String)] = []
        var missing: [BlobHash] = []
        for group in stores.groups.groups().sorted(by: { $0.id < $1.id }) where !group.hasLeft {
            guard let decided = Self.decidedPhoto(of: group), acceptsGroupPhoto(group.id, decidedBy: nil, known, blocked: blocked) else {
                continue
            }
            if stores.blobs.contains(decided) {
                if group.photoShownHash != decided {
                    held.append((decided, group.id))
                }
            } else if !wanted.contains(decided), !missing.contains(decided) {
                missing.append(decided)
            }
        }
        for (hash, groupId) in held {
            settleGroupPhotos(hash, in: [groupId], releasing: false)
        }
        return missing.map { BlobExchange.OwnWant(hash: $0, author: nil, reach: .own(until: nil, rederived: false), kind: .photo) }
    }

    /// The decided photo of every accepted group we have not left, our posters' blocks counted as a fetch counts them: the
    /// hashes the re-arm wants, which a withdrawal made for another reason must spare, or a want withdrawn at the head of
    /// one pass is made again at its tail, every 60 s (``withdrawBlockedPhotos()``, ``withdrawLeftOutRoomPhotos()``).
    func groupPhotosFetched() -> Set<BlobHash> {
        let known = Acquaintances(reading: self)
        let blocked = stores.blocks.blockedNodeIds()
        let groups = stores.groups.groups().filter { !$0.hasLeft && acceptsGroupPhoto($0.id, decidedBy: nil, known, blocked: blocked) }
        return Set(groups.compactMap(Self.decidedPhoto))
    }

    // MARK: Naming

    /// The group photos the rows name for the collector (``blobsTheRowsName()``, item 2): the decided and the shown photo of
    /// every group we have not left that ``conversationsNamed(among:_:)`` accepts, blocked posters counted as a thread's
    /// photos count them, each only as a peer's photo names its blob (``peerPhotoNamesBlob(_:)``): held bytes over the face's
    /// ceiling name nothing, and nor does a hash not held that was refused as a photo this session. A left group and a
    /// message request name nothing, so bytes an echo brought for one count toward the echo budget and go by the sweep.
    /// Every read is the caller's, inside its unit.
    func groupPhotosTheRowsName() -> Set<BlobHash> {
        let groups = stores.groups.groups().filter { !$0.hasLeft }
        guard !groups.isEmpty else {
            return []
        }
        let accepted = conversationsNamed(among: Set(groups.map(\.id)), Acquaintances(reading: self))
        var named: Set<BlobHash> = []
        for group in groups where accepted.contains(group.id) {
            for photo in [Self.decidedPhoto(of: group), group.photoShownHash].compactMap(\.self) where peerPhotoNamesBlob(photo) {
                named.insert(photo)
            }
        }
        return named
    }

    // MARK: Reads

    /// Whether group `groupId`'s photo may be fetched and shown: the thread is accepted as a fetch reads it
    /// (``Conversations/isAccepted(_:accepted:verified:authored:groupSenders:)``), its posters in `blocked` left out, with
    /// `sender`, the member whose frame decided the photo, counted among them when given (`AcceptanceSnapshot.isAccepted`
    /// with the deciding sender, `InboundPipeline.kt:3929`).
    func acceptsGroupPhoto(_ groupId: String, decidedBy sender: NodeId?, _ known: Acquaintances, blocked: Set<NodeId>) -> Bool {
        var senders = stores.messages.senders(in: groupId)
        if let sender {
            senders.insert(sender)
        }
        return Conversations.isAccepted(
            groupId,
            accepted: known.accepted,
            verified: known.verified,
            authored: known.authored,
            groupSenders: senders.subtracting(blocked)
        )
    }

    /// `group`'s decided photo as a ``BlobHash``, or `nil` for none or a hash that is not one (item 5).
    static func decidedPhoto(of group: GroupRecord) -> BlobHash? {
        group.photoHash.flatMap(BlobHash.init)
    }
}
