/// A v2, v3 or v4 DM ratchet header (`RatchetHeader` in knit-next's `Wire.kt`). A v4 header's init carries ``PqInit``.
///
/// This build decodes it so ratchet frames round-trip and can be carried; the ratchet itself is the milestone
/// after the MVP (`.agents/context/crypto.md`).
public struct RatchetHeader: CBORRepresentable, Equatable {
    /// The reset flag: a fresh X3DH init that replaces the session.
    public static let resetFlag = 0x1

    /// The sender's epoch number.
    public var se: Int
    /// The sender's epoch X25519 public key, 32 bytes.
    public var ek: [UInt8]
    /// Which of the receiver's epochs is the DH base; 0 means its signed prekey.
    public var pe: Int
    /// The message index within the sender's epoch chain.
    public var n: Int
    /// The session bootstrap, sent until the session is confirmed.
    public var initial: RatchetInit?
    /// Header flags, ``resetFlag`` included.
    public var flags: Int

    /// Makes a header.
    public init(se: Int, ek: [UInt8], pe: Int, n: Int, initial: RatchetInit? = nil, flags: Int = 0) {
        self.se = se
        self.ek = ek
        self.pe = pe
        self.n = n
        self.initial = initial
        self.flags = flags
    }

    /// Reads a header from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "RatchetHeader")
        se = try fields.required("se", .int32)
        ek = try fields.required("ek", .bytes)
        pe = try fields.required("pe", .int32)
        n = try fields.required("n", .int32)
        initial = try fields.nullable("init", .object(RatchetInit.self))
        flags = try fields.optional("flags", .int32) ?? 0
    }

    /// The header as an item, defaults omitted.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.int("se", se)
        writer.bytes("ek", ek)
        writer.int("pe", pe)
        writer.int("n", n)
        writer.object("init", optional: initial)
        writer.int("flags", flags, default: 0)
        return writer.cbor
    }
}

/// A ratchet session bootstrap (`RatchetInit` in knit-next's `Wire.kt`).
public struct RatchetInit: CBORRepresentable, Equatable {
    /// The initiator's ephemeral X25519 public key, 32 bytes.
    public var eph: [UInt8]
    /// The id of the responder's signed prekey it used.
    public var pkid: Int
    /// When the initiator minted it, in epoch milliseconds.
    public var at: Int64
    /// The post-quantum half of a v4 init (the `pqxdh` contract, §6): declared last, written only when present, and absent
    /// on every v2 and v3 frame, so a shipped build reads the init as it always has. Read whatever the envelope's version:
    /// a v4 init without it, or a v2 or v3 init with it, still decodes, and the engine refuses it as a bad header.
    public var pq: PqInit?

    /// Makes a bootstrap record.
    public init(eph: [UInt8], pkid: Int, at: Int64, pq: PqInit? = nil) {
        self.eph = eph
        self.pkid = pkid
        self.at = at
        self.pq = pq
    }

    /// Reads a bootstrap record from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "RatchetInit")
        eph = try fields.required("eph", .bytes)
        pkid = try fields.required("pkid", .int32)
        at = try fields.required("at", .int64)
        pq = try fields.nullable("pq", .object(PqInit.self))
    }

    /// The record as an item.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.bytes("eph", eph)
        writer.int("pkid", pkid)
        writer.long("at", at)
        writer.object("pq", optional: pq)
        return writer.cbor
    }
}

/// A v4 init's post-quantum half (`PqInit`, the `pqxdh` contract, §6): which of the responder's KEM prekeys the initiator
/// encapsulated to, and the ciphertext. Both fields are required.
///
/// Read leniently: a `kct` of any length decodes, and `kpkid` is read as kotlinx reads a Kotlin `Int`, so a value up to
/// 2³² − 1 wraps into it. The open path refuses a `kct` that is not 1,568 bytes and a `kpkid` below 1 before any key work
/// (contract §4, step 3; §6), so a frame that decodes and relays today still does.
public struct PqInit: CBORRepresentable, Equatable {
    /// The responder's KEM prekey id, 1 or more.
    public var kpkid: Int
    /// The ML-KEM-1024 ciphertext, 1,568 bytes.
    public var kct: [UInt8]

    /// Makes a post-quantum init.
    public init(kpkid: Int, kct: [UInt8]) {
        self.kpkid = kpkid
        self.kct = kct
    }

    /// Reads a post-quantum init from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "PqInit")
        kpkid = try fields.required("kpkid", .int32)
        kct = try fields.required("kct", .bytes)
    }

    /// The post-quantum init as an item.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.int("kpkid", kpkid)
        writer.bytes("kct", kct)
        return writer.cbor
    }
}

/// A v2 group ratchet header (`GroupRatchetHeader` in knit-next's `Wire.kt`).
public struct GroupRatchetHeader: CBORRepresentable, Equatable {
    /// The sender's group epoch.
    public var se: Int
    /// The message index within it.
    public var n: Int

    /// Makes a group header.
    public init(se: Int, n: Int) {
        self.se = se
        self.n = n
    }

    /// Reads a group header from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "GroupRatchetHeader")
        se = try fields.required("se", .int32)
        n = try fields.required("n", .int32)
    }

    /// The header as an item.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.int("se", se)
        writer.int("n", n)
        return writer.cbor
    }
}
