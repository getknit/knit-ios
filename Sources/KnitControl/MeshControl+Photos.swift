import Foundation
import KnitMesh
import KnitStore
import KnitWire

// A sent message's reply, a photo sent as a pick would be (ADR 2026-10.f3mv), and the photo commands, ours and a
// group's (ADR 2026-11.ra3t), apart so `MeshControl` stays inside the lint's length.
extension MeshControl {
    /// A sent message's reply: its id, whether it waits for a key, the blob its photo is kept under, and for a photo
    /// whether it went as a picture this node already held.
    static func sent(_ record: MessageRecord, reusing photo: OutgoingPhoto?) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "id": .string(record.id), "pendingKey": .bool(record.pendingKey), "attachmentHash": .text(record.attachment?.hash.string),
        ]
        if let photo {
            fields["reused"] = .bool(photo.identity != nil)
        }
        return fields
    }

    /// `photo` as the picture this node already holds it as, the way a pick goes (ADR 2026-10.f3mv), or as given.
    func identified(_ photo: OutgoingPhoto?) async -> OutgoingPhoto? {
        guard let photo else {
            return nil
        }
        return await actions.heldPhoto(picked: photo.bytes) ?? photo
    }

    /// Sets our photo from where the command says, and answers its hash, or `null` once cleared.
    func setAvatar(from source: AvatarSource) async -> Result<[String: JSONValue], ControlError> {
        let jpeg: [UInt8]?
        switch photo(from: source) {
        case .success(let bytes):
            jpeg = bytes
        case .failure(let error):
            return .failure(error)
        }
        await actions.setAvatar(jpeg)
        keepAvatar?(jpeg)
        return .success(["avatarHash": .text(stores.ownProfile.load().avatarHash?.string)])
    }

    /// Sets group `groupId`'s photo from where the command says, and answers the group as it now stands.
    func setGroupPhoto(_ groupId: String, from source: AvatarSource) async -> Result<[String: JSONValue], ControlError> {
        let jpeg: [UInt8]
        switch photo(from: source) {
        case .success(let bytes?):
            jpeg = bytes
        case .success(nil):
            return .failure(.invalid("clear"))
        case .failure(let error):
            return .failure(error)
        }
        guard let group = await actions.setGroupPhoto(groupId, jpeg: jpeg) else {
            return .failure(.refused("a group we left or have not accepted, or a photo that is no JPEG or over 1 MiB, is not set"))
        }
        return .success(ControlLines.fields(of: group))
    }

    /// A photo command's bytes, `nil` for `clear`. A file is read only where ``readsFiles`` allows it.
    private func photo(from source: AvatarSource) -> Result<[UInt8]?, ControlError> {
        switch source {
        case .bytes(let bytes):
            return .success(bytes)
        case .file(let path):
            guard readsFiles else {
                return .failure(.refused("this node reads no files: send the photo as jpeg"))
            }
            guard let data = FileManager.default.contents(atPath: path) else {
                return .failure(.refused("cannot read \(path)"))
            }
            return .success([UInt8](data))
        case .clear:
            return .success(nil)
        }
    }
}
