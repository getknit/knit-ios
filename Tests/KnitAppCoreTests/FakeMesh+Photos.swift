import KnitCrypto
import KnitMesh
import KnitStore
import KnitSync
import KnitWire

// The pictures a ``FakeMesh`` already holds (ADR 2026-10.f3mv), apart so `AppRig.swift` stays inside the lint's length.
extension FakeMesh {
    /// Holds `photo` as what a pick of `picked` finds (``heldPhoto(picked:)``).
    func hold(_ photo: OutgoingPhoto, pickedAs picked: [UInt8]) {
        held.withLock { $0[BlobHash(of: picked)] = photo }
    }

    func heldPhoto(picked: [UInt8]) -> OutgoingPhoto? {
        held.withLock { $0[BlobHash(of: picked)] }
    }

    /// Keeps the photo and makes it the group's decided and shown photo, as the engine does for a group we are in.
    func setGroupPhoto(_ groupId: String, jpeg: [UInt8]) -> GroupRecord? {
        guard var group = stores.groups.group(groupId), !group.hasLeft else {
            return nil
        }
        let hash = BlobHash(of: jpeg)
        stores.blobs.insert(jpeg, hash: hash, mime: "image/jpeg", storedAt: 0)
        group.photoHash = hash.string
        group.photoShownHash = hash
        group.photoUpdatedAt = clock
        stores.groups.save(group)
        return group
    }
}
