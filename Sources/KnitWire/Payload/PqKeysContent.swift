/// A `pqkeys` frame's payload (`PqKeysContent`, the `pqxdh` contract, §4): a node's ML-KEM-1024 prekey and its ML-DSA-87
/// identity key, under a wall-clock version. Every field is required, written in the contract's order.
///
/// Read leniently: lengths are not checked here, and ids are read as kotlinx reads a Kotlin `Int`, so anything that
/// decodes today still relays. A receiver whose post-quantum is on checks the lengths (1,568, 64, 2,592 and 4,627 bytes)
/// and that `kem.id` is 1 or more before any signature (contract §4).
public struct PqKeysContent: CBORRepresentable, Equatable {
    /// The most `signed` bytes a `pqkeys` frame may carry (`MAX_PQKEYS_SIGNED_BYTES`): the inbound handler drops a larger
    /// one at the door before decode, as an oversized profile is, from phase 2; nothing enforces it yet.
    public static let maxSignedBytes = 10_240

    /// The publish's wall clock, ms: `max(now, last published + 1)`.
    public var version: Int64
    /// The KEM prekey.
    public var kem: PqPrekey
    /// The identity key and its signature.
    public var idk: PqIdentity

    /// Makes a payload.
    public init(version: Int64, kem: PqPrekey, idk: PqIdentity) {
        self.version = version
        self.kem = kem
        self.idk = idk
    }

    /// Reads a payload from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "PqKeysContent")
        version = try fields.required("version", .int64)
        kem = try fields.required("kem", .object(PqPrekey.self))
        idk = try fields.required("idk", .object(PqIdentity.self))
    }

    /// The payload as an item.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.long("version", version)
        writer.object("kem", kem)
        writer.object("idk", idk)
        return writer.cbor
    }
}

/// A published ML-KEM-1024 prekey (`PqPrekey`, contract §4).
public struct PqPrekey: CBORRepresentable, Equatable {
    /// The prekey's id, `kpkid`, 1 or more.
    public var id: Int
    /// The encapsulation key, 1,568 bytes.
    public var pub: [UInt8]
    /// Ed25519 over `"knit/dm/v4/pqspk" ‖ u32be(id) ‖ pub`, 64 bytes.
    public var sig: [UInt8]

    /// Makes a prekey record.
    public init(id: Int, pub: [UInt8], sig: [UInt8]) {
        self.id = id
        self.pub = pub
        self.sig = sig
    }

    /// Reads a prekey record from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "PqPrekey")
        id = try fields.required("id", .int32)
        pub = try fields.required("pub", .bytes)
        sig = try fields.required("sig", .bytes)
    }

    /// The record as an item.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.int("id", id)
        writer.bytes("pub", pub)
        writer.bytes("sig", sig)
        return writer.cbor
    }
}

/// A published ML-DSA-87 identity key and its signature over the frame's signed bytes (`PqIdentity`, contract §4).
public struct PqIdentity: CBORRepresentable, Equatable {
    /// The public key, 2,592 bytes.
    public var pub: [UInt8]
    /// The ML-DSA-87 signature, 4,627 bytes.
    public var sig: [UInt8]

    /// Makes an identity record.
    public init(pub: [UInt8], sig: [UInt8]) {
        self.pub = pub
        self.sig = sig
    }

    /// Reads an identity record from a decoded item.
    public init(cbor: CBOR) throws(WireDecodingError) {
        let fields = try CBORFields(cbor, type: "PqIdentity")
        pub = try fields.required("pub", .bytes)
        sig = try fields.required("sig", .bytes)
    }

    /// The record as an item.
    public var cbor: CBOR {
        var writer = CBORFieldWriter()
        writer.bytes("pub", pub)
        writer.bytes("sig", sig)
        return writer.cbor
    }
}
