// `ProfileV2` and its labels live here so `MessageContentV2.swift` stays inside the lint's length.

/// `ProfileV2`'s labels (`:235-252`).
internal enum ProfileLabel: UInt64, CBORLabel {
    case name = 1
    case status = 2
    case avatarHash = 3
    case version = 4
    case openToChat = 5
    case loraNode = 6
    case loraKey = 7
    case badges = 8
    /// The contact request's mark (the `one-sided-adds` contract §1; ADR 2026-11.a25p). Read whatever labels 9 and 10
    /// hold, which this build skips as unknown.
    case contactRequest = 11
}

/// A sealed profile update, its hash and board key raw (`ProfileV2`, `:235-252`).
internal struct ProfileV2: CBORRepresentable {
    var name: String
    var status: String
    var avatarHash: [UInt8]?
    var version: Int64
    var openToChat: Bool
    var loraNode: Int64?
    var loraKey: [UInt8]?
    /// Written only as `true`; a received `false` reads as absent, so every content round-trips exactly.
    var contactRequest: Bool

    init(_ profile: ProfilePayload) throws(NonCanonical) {
        name = profile.name
        status = profile.status
        avatarHash = try profile.avatarHash.map(CanonicalText.hashBytes)
        version = profile.version
        openToChat = profile.openToChat
        loraNode = profile.loraNode
        // Kotlin reads this one with `b64d` (`:88`), which neither checks it round-trips nor catches a malformed key.
        // This port refuses both here, as it refuses every other key, so the content takes the named layout instead.
        loraKey = try profile.loraKey.map(CanonicalText.keyBytes)
        contactRequest = profile.contactRequest
    }

    init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORLabeledFields<ProfileLabel>(cbor, type: "ProfileV2")
        name = try fields.required(.name, .text)
        status = try fields.required(.status, .text)
        avatarHash = try fields.nullable(.avatarHash, .bytes)
        version = try fields.optional(.version, .int64) ?? 0
        openToChat = try fields.optional(.openToChat, .bool) ?? false
        loraNode = try fields.nullable(.loraNode, .int64)
        loraKey = try fields.nullable(.loraKey, .bytes)
        _ = try fields.nullable(.badges, .checked(asListOf: MessageContentV2.BadgeV2.self))
        // A `Boolean?` to kotlinx, so a value of another type fails the content (ADR 2026-11.a25p).
        contactRequest = try fields.nullable(.contactRequest, .bool) ?? false
    }

    var cbor: CBOR {
        var writer = CBORLabeledWriter<ProfileLabel>()
        writer.item(.name, .text(name))
        writer.item(.status, .text(status))
        writer.item(.avatarHash, optional: avatarHash.map(CBOR.bytes))
        if version != 0 {
            writer.item(.version, CBOR(version))
        }
        if openToChat {
            writer.item(.openToChat, .bool(true))
        }
        writer.item(.loraNode, optional: loraNode.map { CBOR($0) })
        writer.item(.loraKey, optional: loraKey.map(CBOR.bytes))
        if contactRequest {
            writer.item(.contactRequest, .bool(true))
        }
        return writer.cbor
    }

    func domain() throws(NonCanonical) -> ProfilePayload {
        ProfilePayload(
            name: name,
            status: status,
            avatarHash: try avatarHash.map(CanonicalText.hashText),
            version: version,
            openToChat: openToChat,
            loraNode: loraNode,
            loraKey: loraKey.map(CanonicalText.keyText),
            contactRequest: contactRequest
        )
    }
}
