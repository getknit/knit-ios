public import KnitWire

/// Which form of the ratchet a sealed DM toward a peer takes, decided in one place (`CryptoScheme` in knit-next's
/// `mesh/crypto/CryptoScheme.kt:7-21`, knit-next ADR 059). Both bits ride the signed profile beside the prekey, so a peer
/// never claims v3 without the means to open it, and a peer whose pinned profile predates the bit keeps receiving v2.
/// Read the pinned profile's capabilities (`PeerRecord.capabilities`), never a link's copy.
///
/// It chooses between v2 and v3 only. Whether a DM takes the ratchet at all is for `MeshConfiguration.ratchet`, the
/// peer's `CAP_RATCHET` and its prekey, which a later phase wires (ADR 2026-10.5sk9).
public enum CryptoScheme {
    /// ``EncEnvelope/Version/compactRatchet`` when `capabilities` carries both ``Capabilities/ratchet`` and
    /// ``Capabilities/cryptoV3``, else ``EncEnvelope/Version/ratchet`` (`forCapabilities`, `:15-20`). A peer with no
    /// pinned profile, `nil`, gets v2.
    public static func forCapabilities(_ capabilities: Int64?) -> Int {
        let bits = Capabilities(rawValue: capabilities ?? 0)
        return bits.isSuperset(of: [.ratchet, .cryptoV3]) ? EncEnvelope.Version.compactRatchet : EncEnvelope.Version.ratchet
    }

    /// Whether a peer with these pinned capabilities opens v3 (`readsCryptoV3`, `:23-24`): `false` for an unpinned peer.
    public static func readsCryptoV3(_ capabilities: Int64?) -> Bool {
        forCapabilities(capabilities) == EncEnvelope.Version.compactRatchet
    }
}

/// Which layout one sealed DM frame takes, the envelope version with it (the `pqxdh` contract, §6, revision 1): decided by
/// ``RatchetEngine/seal(_:plaintext:aad:peerPrekey:now:forceNewEpoch:resetFlag:)`` from the session row inside its unit,
/// never by a caller, so no caller can seal the compact layout for a row whose init needs v4. On the receive side it is
/// read off the envelope's version, and the engine checks the header against it before any key work.
public enum DmScheme: Sendable, Hashable {
    /// v2: the named `MessageContent`, a carried 12-byte IV, the header outside the AAD.
    case named
    /// v3 (knit-next ADR 059): the compact `MessageContentV2`, the header bound into the AAD and the nonce derived.
    case compact
    /// v4: a frame that carries a post-quantum init (contract §6), the named layout under the 140-byte v4 binding and the
    /// v4 nonce label. Every frame of an initiator's unconfirmed v4 session, and of no other.
    case pqInit

    /// The scheme an envelope of `version` is, or `nil` for a version that is no DM ratchet form.
    public init?(envelopeVersion version: Int) {
        switch version {
        case EncEnvelope.Version.ratchet:
            self = .named
        case EncEnvelope.Version.compactRatchet:
            self = .compact
        case EncEnvelope.Version.pqInit:
            self = .pqInit
        default:
            return nil
        }
    }

    /// The envelope version this scheme goes out as.
    public var envelopeVersion: Int {
        switch self {
        case .named:
            EncEnvelope.Version.ratchet
        case .compact:
            EncEnvelope.Version.compactRatchet
        case .pqInit:
            EncEnvelope.Version.pqInit
        }
    }

    /// Whether the plaintext is the compact `MessageContentV2` layout: v3 alone, since v4 carries the named one.
    public var compactLayout: Bool { self == .compact }
}

/// What a DM seal is handed: the plaintext in the named layout, which every scheme can carry, and in the compact layout when
/// the peer reads v3 and the content has a canonical compact form. The seal picks one by the scheme the row decides
/// (``DmScheme``), so a v4 frame never carries the compact layout, while a session past its init seals v3 byte for byte as
/// it did before post-quantum (contract §6).
public struct SealPlaintext: Sendable, Equatable {
    /// The named `MessageContent` bytes.
    public let named: [UInt8]
    /// The compact `MessageContentV2` bytes, or `nil` when v3 is not offered.
    public let compact: [UInt8]?

    /// A plaintext in the named layout, and in the compact one when `compact` is given.
    public init(named: [UInt8], compact: [UInt8]? = nil) {
        self.named = named
        self.compact = compact
    }

    /// `content` laid out for a peer that reads v3 when `readsCryptoV3`: the compact form whenever the content has a canonical
    /// one (`MessageContent.sealBytes(v3:)`, `MessageContentV2.kt:265-274`), and the named form always.
    public init(_ content: MessageContent, readsCryptoV3: Bool) {
        let bytes = content.sealBytes(v3: readsCryptoV3)
        named = content.encoded
        compact = bytes.scheme == EncEnvelope.Version.compactRatchet ? bytes.plaintext : nil
    }

    /// The bytes `scheme` seals.
    public func bytes(for scheme: DmScheme) -> [UInt8] {
        scheme == .compact ? compact ?? named : named
    }
}
