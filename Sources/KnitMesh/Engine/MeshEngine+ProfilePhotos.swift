import KnitStore
import KnitWire

// A verified profile's photo follow-ups, kept apart from `MeshEngine+Profiles.swift`, which is at the lint's length.
extension MeshEngine {
    /// A photo `sender`'s newer profile advertises and does not show yet, cleartext or sealed, never a blocked sender's
    /// (knit-ios #37). Held over the photo's ceiling, it is refused and let go (ADR 2026-10.r88m), so the want asks nobody.
    /// Otherwise it is wanted, of a linked sender, who pushes its own, only when `askingLinked`: our own want, reading no row,
    /// keeping a re-arm's deadline (knit-next ADR 2026-10.2drc), of a photo alone, so kept to its ceiling. Outside a unit only.
    func followAdvertisedPhoto(_ advertised: BlobHash, of sender: NodeId, askingLinked: Bool) {
        guard !isBlocked(sender) else {
            return
        }
        if isOverPhotoCeiling(advertised) {
            declinePhoto(advertised)
        }
        if askingLinked || !transport.isLinked(sender) {
            wantBlob(advertised, author: sender, via: nil, asker: nil, reach: .own(until: nil, rederived: false), kind: .photo)
        }
    }

    /// The photo moves with the presentation alone (`applyPresentationFollowUps`, `:1259-1272`). A linked peer pushes its own
    /// photo right behind its profile, so only someone else's is asked for now; a push that never came is asked for at the
    /// next re-offer. The photo `replaced` is let go once the row no longer shows it.
    func followPhoto(of record: PeerRecord, replacing replaced: BlobHash?) {
        if let advertised = record.advertisedAvatarHash, record.avatarHash != advertised {
            followAdvertisedPhoto(advertised, of: record.nodeId, askingLinked: false)
        }
        if let replaced, replaced != record.avatarHash {
            releaseBlob(replaced)
        }
    }
}
