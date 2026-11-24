import KnitCrypto
public import KnitStore
public import KnitWire

/// A group's photo, as we set it (ADR 2026-11.ra3t). What arrives is the roster's (``GroupRoster``), and its bytes the blob
/// exchange's.
extension MeshEngine {
    /// Sets group `groupId`'s photo to `jpeg` (`GroupDetailsViewModel.confirmGroupPhoto`, `:185-211` at knit-next
    /// `f018bc8ce`; ADR 2026-11.ra3t): stored, decided and shown at once, then flooded in a `groupupdate` whose roster
    /// carries the new hash and clock, so every member decides it and pulls the bytes. Any member may set one, and the
    /// newest photo clock wins. Only receivers write a status line, and nothing pushes the bytes: they are pulled.
    ///
    /// Where Kotlin saves, then sends, then deletes, here the blob, its check and the row are one store unit, and only once
    /// it commits does the frame go out, the photos the row stopped naming go, and the app hear of it. A unit that fails or
    /// abandons leaves the old photo decided and nothing on the air, so a member never decides a photo nobody holds (item
    /// 7). Our photo clock is `max(now, held + 1)`, where Kotlin stamps `now`, so a member whose clock runs fast cannot keep
    /// its photo over ours at every receiver (item 8). The screening and the encoding are the app's, before this call.
    ///
    /// The photo already decided but not yet shown, its bytes still to arrive or an older photo still drawn, is kept and
    /// shown in the same unit, with the clock left as it is and nothing sent: every receiver's `photoWins` refuses the same
    /// hash at any clock. The photo it stops showing goes once the unit commits.
    ///
    /// Answers the group as it then stands: unchanged for the photo already decided and shown, which changes and sends
    /// nothing. Answers `nil`, changing nothing, for a group that is unknown, left or still a request (so the photo we set
    /// is always one our rows name), for bytes over ``FileIntake/maxAvatarBytes`` or not a JPEG, and when the unit did not
    /// commit.
    ///
    /// Top-level only: its unit must be the outermost, since the frame, the releases and the event run only once it
    /// commits. Called inside another unit it answers `nil` and sends nothing, while its writes stand or fall with that
    /// unit (shape 18).
    @discardableResult
    public func setGroupPhoto(_ groupId: String, jpeg: [UInt8]) -> GroupRecord? {
        // A JPEG opens with its SOI marker. The app encodes ours at 256 pixels and quality 90, far under the ceiling.
        guard jpeg.count <= FileIntake.maxAvatarBytes, jpeg.starts(with: Self.jpegStart) else {
            log.log(.info, "mesh refused a group photo of \(jpeg.count) bytes: over the ceiling or not a JPEG")
            return nil
        }
        let hash = BlobHash(of: jpeg)
        let now = clock.wallMilliseconds()
        let unit = stores.transactor.atomically { () -> GroupPhotoSet? in
            groupPhotoSet(groupId, to: hash, bytes: jpeg, at: now)
        }
        let outcome: GroupPhotoSet
        // Neither the group nor the hash at warning: what a Release log keeps (ADR 2026-11.ra3t).
        switch unit {
        case .committed(let committed):
            outcome = committed
        case .joined:
            // As a receipt asked for inside a unit is held back (`MeshEngine+RatchetReceipts`): no work may run before an
            // outer commit this call never sees.
            log.log(.warning, "mesh set a group's photo inside a store unit: nothing sent, the outer unit keeps its writes")
            return nil
        case .abandoned:
            log.log(.warning, "mesh left a group's photo as it was: its bytes were not kept")
            return nil
        case .failed:
            log.log(.warning, "mesh left a group's photo as it was: a store failed")
            return nil
        }
        switch outcome {
        case .refused(let why):
            log.log(.info, "mesh refused a group photo for \(groupId): \(why)")
            return nil
        case .unchanged(let group):
            return group
        case .shown(let group, let replaced):
            log.log(.info, "mesh shows \(groupId)'s decided photo \(LinkManager.shown(hash.string)) from our own pick")
            for gone in replaced {
                releaseBlob(gone)
            }
            events.append(.groupChanged(groupId))
            return group
        case .set(let group, let photoClock, let replaced):
            log.log(.info, "mesh set \(groupId)'s photo to \(LinkManager.shown(hash.string)), clock \(photoClock)")
            // The roster rides in `group`; the payload is empty, but present, as the wire requires (`MeshManager.kt:3308-3319`).
            originate(
                RelayEnvelope(type: .groupUpdate, id: newFrameId(), senderId: nodeId.string, sentAt: now, group: group.info, payload: []))
            // Each in a unit of its own, after ours committed: never nested in it.
            for gone in replaced {
                releaseBlob(gone)
            }
            events.append(.groupChanged(groupId))
            return group
        }
    }

    // A JPEG's start-of-image marker, SOI: the format's own bytes, which no name would explain.
    // swiftlint:disable:next no_magic_numbers
    private static let jpegStart: [UInt8] = [0xFF, 0xD8]

    /// ``setGroupPhoto(_:jpeg:)``'s unit: the row read and judged, then the blob kept and checked and the row saved.
    /// Answers `nil`, abandoning the unit, when the blob is not held after its insert: inside a unit a blob store's `false`
    /// may only mean doing nothing (``StoreTransactor``).
    private func groupPhotoSet(_ groupId: String, to hash: BlobHash, bytes: [UInt8], at now: Int64) -> GroupPhotoSet? {
        guard var group = stores.groups.group(groupId), !group.hasLeft else {
            return .refused("not a group we are in")
        }
        // Accepted as the photos a thread keeps are (`conversationsNamed`, blocked posters counted): the rows name a group's
        // photo only then, so a photo we set in a request would be swept.
        guard conversationsNamed(among: [groupId], Acquaintances(reading: self)).contains(groupId) else {
            return .refused("a message request")
        }
        let decided = group.photoHash.map { ExactKey($0) == ExactKey(hash.string) } ?? false
        if decided, group.photoShownHash == hash {
            return .unchanged(group)
        }
        stores.blobs.insert(bytes, hash: hash, mime: Self.avatarMime, storedAt: now)
        guard stores.blobs.contains(hash) else {
            return nil
        }
        // Everything the row stops naming, the new photo never among them.
        let stopped = decided ? [group.photoShownHash] : [group.photoHash.flatMap(BlobHash.init), group.photoShownHash]
        let replaced = Set(stopped.compactMap(\.self)).subtracting([hash]).sorted()
        group.photoShownHash = hash
        guard !decided else {
            // Already the group's photo: shown now, its clock and the air left as they are.
            stores.groups.save(group)
            return .shown(group, replaced: replaced)
        }
        let heldClock = group.photoUpdatedAt ?? 0
        group.photoHash = hash.string
        let photoClock = max(now, heldClock < .max ? heldClock + 1 : heldClock)
        group.photoUpdatedAt = photoClock
        stores.groups.save(group)
        return .set(group, clock: photoClock, replaced: replaced)
    }
}

/// What ``MeshEngine/setGroupPhoto(_:jpeg:)``'s unit came to, for the work after it commits.
internal enum GroupPhotoSet {
    /// Nothing written: why, in the words a log line takes.
    case refused(String)
    /// The photo was already the decided and shown one: nothing written and nothing to send.
    case unchanged(GroupRecord)
    /// The photo was already the decided one and is now shown too, with nothing to send; `replaced` is the photo it stopped
    /// showing, if any, never the new one.
    case shown(GroupRecord, replaced: [BlobHash])
    /// The row now decides and shows the photo at `clock`; `replaced` are the hashes it stopped naming, the new one never
    /// among them.
    case set(GroupRecord, clock: Int64, replaced: [BlobHash])
}
