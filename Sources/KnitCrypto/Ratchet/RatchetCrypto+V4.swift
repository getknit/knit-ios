import Crypto
public import KnitWire

/// The v4 envelope's derivations and the bytes a `pqkeys` frame signs (the `pqxdh` contract, §1, §4 and §6; ADR
/// 2026-12.w2fp), beside v3's, which they leave byte for byte as they are. Phase 1 of the paired change adds them, with
/// tests of their layouts; nothing seals, opens or signs with them yet, and the vectors that pin their values come with
/// Android's first handoff (`ratchet-v1.json`'s `kats.pqxdh`).
///
/// Each takes its integers through ``u32be(_:)`` and ``u64be(_:)``, which truncate and never trap, so a peer's number
/// outside a field's range is never a crash here. Refusing a `kpkid` below 1 is the open path's (contract §4, step 3).
extension RatchetCrypto {
    private static let labelPqxdh = Array("knit/dm/v4/pqxdh".utf8)
    private static let labelHeaderV4 = Array("knit/dm/v4/hdr".utf8)
    private static let labelNonceV4 = Array("knit/dm/v4/nonce".utf8)
    private static let labelKemPrekey = Array("knit/dm/v4/pqspk".utf8)
    private static let labelPqKeys = Array("knit/pq/v1/pqkeys".utf8)
    /// The v4 binding's init marker: a v4 header always carries its init.
    private static let initMarkerV4: UInt8 = 1

    /// The initiator's post-quantum session root (contract §6): X3DH's three exchanges, computed as
    /// ``x3dhInitiate(ikPriv:ekPriv:peerIkPub:peerSpkPub:)`` computes them, then the KEM secret, under
    /// `"knit/dm/v4/pqxdh"`. `kemSecret` is the encapsulation's 32-byte secret; another length is refused.
    public static func pqxdhInitiate(
        ikPriv: [UInt8],
        ekPriv: [UInt8],
        peerIkPub: [UInt8],
        peerSpkPub: [UInt8],
        kemSecret: [UInt8]
    ) throws(RatchetCryptoError) -> [UInt8] {
        try pqxdhRoot(try dh(ikPriv, peerSpkPub), try dh(ekPriv, peerIkPub), try dh(ekPriv, peerSpkPub), kemSecret)
    }

    /// The responder's mirror of ``pqxdhInitiate(ikPriv:ekPriv:peerIkPub:peerSpkPub:kemSecret:)``, from the prekey the
    /// init's `pkid` names, the init's ephemeral, and the secret its `kct` decapsulates to under the KEM prekey `kpkid`
    /// names. Both sides derive the same root.
    public static func pqxdhRespond(
        ikPriv: [UInt8],
        spkPriv: [UInt8],
        peerIkPub: [UInt8],
        peerEkPub: [UInt8],
        kemSecret: [UInt8]
    ) throws(RatchetCryptoError) -> [UInt8] {
        try pqxdhRoot(try dh(spkPriv, peerIkPub), try dh(ikPriv, peerEkPub), try dh(spkPriv, peerEkPub), kemSecret)
    }

    /// `HKDF(0xFF×32 ‖ DH1 ‖ DH2 ‖ DH3 ‖ ss_kem, zero salt, "knit/dm/v4/pqxdh", 32)`, 160 bytes of input key material.
    static func pqxdhRoot(_ dh1: [UInt8], _ dh2: [UInt8], _ dh3: [UInt8], _ kemSecret: [UInt8]) throws(RatchetCryptoError) -> [UInt8] {
        guard kemSecret.count == PostQuantumCrypto.kemSecretByteCount else {
            throw .invalidKey
        }
        return hkdf(x3dhPad + dh1 + dh2 + dh3 + kemSecret, salt: zeroSalt, info: labelPqxdh, count: keyByteCount)
    }

    /// What a v4 frame appends to its AAD to bind its header (contract §6), in place of v3's
    /// ``headerBindingBytes(_:)``: `"knit/dm/v4/hdr" ‖ u32be(se) ‖ ek ‖ u32be(pe) ‖ u32be(n) ‖ u8(flags) ‖ 01 ‖ eph ‖
    /// u32be(pkid) ‖ u64be(at) ‖ u32be(kpkid) ‖ SHA-256(kct)`, 140 bytes for a 32-byte `ek` and `eph`. `se`, `ek`, `pe`, `n`
    /// and `flags` are `header`'s; the init and its post-quantum half are passed as values, never optionals, so no v4
    /// binding is ever made for a header without them: the caller unwraps the ones `header` carries, and a v4 header that
    /// lacks either is refused before any key work (contract §6, "Bad headers"). `header`'s own `init` is not read here.
    public static func headerBindingBytesV4(_ header: RatchetHeader, initial: RatchetInit, pq: PqInit) -> [UInt8] {
        var bytes = labelHeaderV4 + u32be(header.se) + header.ek + u32be(header.pe) + u32be(header.n)
        bytes.append(UInt8(truncatingIfNeeded: header.flags))
        bytes.append(initMarkerV4)
        return bytes + initial.eph + u32be(initial.pkid) + u64be(initial.at) + u32be(pq.kpkid) + Array(SHA256.hash(data: pq.kct))
    }

    /// A v4 frame's AES-GCM nonce (contract §6): `HKDF(msgKey, zero salt, "knit/dm/v4/nonce" ‖ boundAad, 12)`, where
    /// `boundAad` is the frame's AAD with ``headerBindingBytesV4(_:initial:pq:)`` appended, built as v3
    /// builds its own (``messageNonce(messageKey:aad:)``).
    public static func messageNonceV4(messageKey: [UInt8], aad: [UInt8]) -> [UInt8] {
        hkdf(messageKey, salt: zeroSalt, info: labelNonceV4 + aad, count: nonceByteCount)
    }

    /// The bytes a KEM prekey's Ed25519 signature covers (contract §4): `"knit/dm/v4/pqspk" ‖ u32be(id) ‖ pub`, 1,588 bytes
    /// for a 1,568-byte key, as ``spkSigningBytes(id:pub:)`` is the X25519 prekey's.
    public static func kemPrekeySigningBytes(id: Int, pub: [UInt8]) -> [UInt8] {
        labelKemPrekey + u32be(id) + pub
    }

    /// The bytes a `pqkeys` frame's ML-DSA-87 signature covers (contract §4): `"knit/pq/v1/pqkeys" ‖ nodeId ‖ sigPub ‖
    /// hpkePub ‖ u64be(version) ‖ u32be(kemId) ‖ kemPub`, 1,687 bytes for a 1,568-byte key. `nodeId` is the sender's
    /// 26-character id as ASCII, and the two keys are `bundle`'s raw ones: a receiver rebuilds them from the bundle it
    /// pinned and the frame's sender, never from the frame.
    public static func pqKeysSigningBytes(nodeId: NodeId, bundle: PublicKeyBundle, version: Int64, kemId: Int, kemPub: [UInt8]) -> [UInt8] {
        labelPqKeys + Array(nodeId.string.utf8) + bundle.signingKey + bundle.agreementKey + u64be(version) + u32be(kemId) + kemPub
    }
}
