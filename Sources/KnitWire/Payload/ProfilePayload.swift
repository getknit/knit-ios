/// A sealed profile update, ``MessageContent/pr`` under ``MessageContent/Control/profile`` (`ProfilePayload` in
/// knit-next's `Wire.kt:700-709`).
///
/// The presentation fields only. The key and the prekey ride the cleartext signed profile alone: a re-pin must be
/// authenticated by that frame, and a prekey starts the session this would ride (`Wire.kt:682-686`). ``version`` is
/// the sender's own profile version, the one number the sealed and the cleartext paths both order by.
public struct ProfilePayload: CBORRepresentable, Equatable {
    /// The display name.
    public var name: String
    /// The status line; may be empty, never absent.
    public var status: String
    /// The avatar's content hash.
    public var avatarHash: String?
    /// The sender's profile version, omitted while 0.
    public var version: Int64
    /// Whether the person is open to chat, omitted while off.
    public var openToChat: Bool
    /// A bound Meshtastic board's node number.
    public var loraNode: Int64?
    /// A bound Meshtastic board's signing key, base64.
    public var loraKey: String?
    /// Whether this frame is an intro its sender's user asked for by adding us, a contact request (`contactRequest`, the
    /// `one-sided-adds` contract §1; ADR 2026-11.a25p): a property of the frame, never stored as presentation. Written only
    /// as `true` and absent otherwise, so kotlinx's `Boolean? = null` is a plain flag here: a receiver reads absent and
    /// `false` alike. Sealed-only: it never rides the cleartext ``ProfileContent``.
    public var contactRequest: Bool

    /// Makes a profile update.
    public init(
        name: String,
        status: String,
        avatarHash: String? = nil,
        version: Int64 = 0,
        openToChat: Bool = false,
        loraNode: Int64? = nil,
        loraKey: String? = nil,
        contactRequest: Bool = false
    ) {
        self.name = name
        self.status = status
        self.avatarHash = avatarHash
        self.version = version
        self.openToChat = openToChat
        self.loraNode = loraNode
        self.loraKey = loraKey
        self.contactRequest = contactRequest
    }

    /// Reads a profile update from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "ProfilePayload")
        name = try fields.required("name", .text)
        status = try fields.required("status", .text)
        avatarHash = try fields.nullable("avatarHash", .text)
        version = try fields.optional("version", .int64) ?? 0
        openToChat = try fields.optional("openToChat", .bool) ?? false
        loraNode = try fields.nullable("loraNode", .int64)
        loraKey = try fields.nullable("loraKey", .text)
        // The supporter badges (`Wire.kt:822-830`), which this build neither shows nor sends, checked and dropped.
        _ = try fields.nullable("badges", .checked(asListOf: MessageContent.BadgeEntry.self))
        // A `Boolean?` to kotlinx, so a value of another type fails the content, as Android's decode does; `false` and
        // `null` read as absent (ADR 2026-11.a25p).
        contactRequest = try fields.nullable("contactRequest", .bool) ?? false
    }

    /// The update as an item, defaults omitted.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.text("name", name)
        writer.text("status", status)
        writer.text("avatarHash", optional: avatarHash)
        writer.long("version", version, default: 0)
        writer.bool("openToChat", openToChat, default: false)
        writer.long("loraNode", optional: loraNode)
        writer.text("loraKey", optional: loraKey)
        // Last, where kotlinx writes it: `badges`, `meshcoreKey` and `meshcoreSig` come between, and this build writes none
        // of them. Only `true` is ever written (ADR 2026-11.a25p).
        writer.bool("contactRequest", contactRequest, default: false)
        return writer.cbor
    }
}
