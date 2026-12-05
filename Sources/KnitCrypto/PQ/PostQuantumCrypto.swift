import Crypto

/// The post-quantum primitives a DM session's v4 root and a `pqkeys` frame need (the `pqxdh` contract, §1, §3 and §4;
/// ADR 2026-12.w2fp): ML-KEM-1024 (FIPS 203) for the KEM prekey, and ML-DSA-87 (FIPS 204) for the identity key, both from
/// swift-crypto's `Crypto`, which is CryptoKit on Apple platforms and BoringSSL on Linux.
///
/// Keys are kept as seeds and built inside each call, under `#available(iOS 26, macOS 26, *)`: a key type stored in a
/// type every OS has would compile on Linux and fail only on the Mac. Below that OS every call throws
/// ``PostQuantumError/unavailable``; a caller asks its ``PostQuantumGate`` first, which a test can shut on Linux too.
///
/// Neither backend can seed an encapsulation or an ML-DSA signature, so the two acts a vector must replay come through
/// seams: ``Encapsulate``, which ``encapsulate(to:)`` is the real one of, and ``PostQuantumIdentity``'s signer.
public enum PostQuantumCrypto {
    /// An ML-KEM-1024 private key's seed, `d‖z`, the form it is stored in.
    public static let kemSeedByteCount = 64
    /// An ML-KEM-1024 encapsulation key's length.
    public static let kemPublicKeyByteCount = 1568
    /// An ML-KEM-1024 ciphertext's length, a `PqInit.kct`'s.
    public static let kemCiphertextByteCount = 1568
    /// An ML-KEM-1024 shared secret's length.
    public static let kemSecretByteCount = 32
    /// An ML-DSA-87 seed's length, FIPS 204's ξ.
    public static let identitySeedByteCount = 32
    /// An ML-DSA-87 public key's length.
    public static let identityPublicKeyByteCount = 2592
    /// An ML-DSA-87 signature's length.
    public static let identitySignatureByteCount = 4627

    /// The identity seed's label (contract §1, 18 bytes).
    private static let labelIdentitySeed = Array("knit/pq/v1/mldsa87".utf8)

    /// What an encapsulation answers: the ciphertext a `PqInit` carries and the secret the root takes.
    public typealias Encapsulation = (kct: [UInt8], secret: [UInt8])

    /// An encapsulation to a peer's KEM prekey: ``encapsulate(to:)`` in every build, a recorded one in a vector's replay
    /// (contract, "Vectors"). It never takes a seed: neither backend can.
    public typealias Encapsulate = @Sendable ([UInt8]) throws(PostQuantumError) -> Encapsulation

    /// A decapsulation of a `kct` under a stored seed: ``decapsulate(_:seed:)`` in every build, a counting one in a test that
    /// proves a frame was refused before any key work.
    public typealias Decapsulate = @Sendable (_ kct: [UInt8], _ seed: [UInt8]) throws(PostQuantumError) -> [UInt8]

    // MARK: The identity key

    /// The ML-DSA-87 seed ξ an identity derives from its Ed25519 seed (contract §3): `HKDF-SHA256(ikm = signingSeed,
    /// salt = 0*32, info = "knit/pq/v1/mldsa87", L = 32)`, the input key material first as every ratchet HKDF here takes
    /// it (``RatchetCrypto``). The seed is RFC 8032's secret key, ``IdentityKeys/signingSeed``, never the clamped scalar.
    /// Derived, never stored, so every copy of the identity has the same post-quantum key. A secret: never log it.
    public static func identitySeed(signingSeed: [UInt8]) -> [UInt8] {
        RatchetCrypto.hkdf(signingSeed, salt: RatchetCrypto.zeroSalt, info: labelIdentitySeed, count: identitySeedByteCount)
    }

    /// The ML-DSA-87 public key for seed ξ, 2,592 bytes.
    public static func identityPublicKey(seed: [UInt8]) throws(PostQuantumError) -> [UInt8] {
        guard #available(iOS 26, macOS 26, *) else {
            throw .unavailable
        }
        return Array(try identityKey(seed: seed).publicKey.rawRepresentation)
    }

    /// Pure ML-DSA-87 over `message` with an empty context, under seed ξ (contract §1). Randomized on both backends, so a
    /// signature is verified, never compared.
    public static func identitySignature(for message: [UInt8], seed: [UInt8]) throws(PostQuantumError) -> [UInt8] {
        guard #available(iOS 26, macOS 26, *) else {
            throw .unavailable
        }
        let key = try identityKey(seed: seed)
        do {
            return Array(try key.signature(for: message))
        } catch {
            throw .signing
        }
    }

    /// Whether `signature` is pure ML-DSA-87 over `message`, with an empty context, under `publicKey`. `false` for a key
    /// the library refuses, and below iOS 26, where nothing can be checked.
    public static func isValidIdentitySignature(_ signature: [UInt8], for message: [UInt8], publicKey: [UInt8]) -> Bool {
        guard #available(iOS 26, macOS 26, *) else {
            return false
        }
        guard let key = try? MLDSA87.PublicKey(rawRepresentation: publicKey) else {
            return false
        }
        return key.isValidSignature(signature, for: message)
    }

    @available(iOS 26, macOS 26, *)
    private static func identityKey(seed: [UInt8]) throws(PostQuantumError) -> MLDSA87.PrivateKey {
        guard seed.count == identitySeedByteCount, let key = try? MLDSA87.PrivateKey(seedRepresentation: seed, publicKey: nil) else {
            throw .invalidKey
        }
        return key
    }

    // MARK: The KEM prekey

    /// A fresh ML-KEM-1024 seed `d‖z`, 64 bytes from the system's secure source, never an injected generator (`crypto.md`).
    public static func newKemSeed() -> [UInt8] {
        secureRandomBytes(kemSeedByteCount)
    }

    /// The encapsulation key for a stored seed `d‖z`, 1,568 bytes. A seed that is not 64 bytes is refused.
    public static func kemPublicKey(seed: [UInt8]) throws(PostQuantumError) -> [UInt8] {
        guard #available(iOS 26, macOS 26, *) else {
            throw .unavailable
        }
        return Array(try kemKey(seed: seed).publicKey.rawRepresentation)
    }

    /// The modulus ML-KEM's coefficients are reduced by, `q`.
    private static let kemModulus: UInt16 = 3329
    /// The encoded `t̂` ahead of the encapsulation key's 32-byte `ρ`: 1,024 coefficients of 12 bits.
    private static let kemEncodedVectorByteCount = 1536
    /// Two 12-bit coefficients fill three bytes.
    private static let coefficientPairByteCount = 3
    private static let nibbleBits = 4
    private static let lowNibble: UInt8 = 0x0F

    /// Whether `encapsulationKey` is one ML-KEM-1024 takes (contract §4, step 5, revision 2): exactly 1,568 bytes whose
    /// 1,024 coefficients, ByteDecode₁₂ of the first 1,536 bytes, are each below 3,329, which is FIPS 203 §7.2's modulus
    /// check, `ek == ByteEncode₁₂(ByteDecode₁₂(ek))`. Plain byte arithmetic, the same on every platform and below the gate:
    /// CryptoKit's import does not run the check (found on macOS 27.2.1), so nothing here trusts a library's import for it.
    public static func acceptsEncapsulationKey(_ encapsulationKey: [UInt8]) -> Bool {
        guard encapsulationKey.count == kemPublicKeyByteCount else {
            return false
        }
        // Each 3 bytes carry two coefficients: b0 | (b1 & 0x0F) << 8, and b1 >> 4 | b2 << 4.
        for start in stride(from: 0, to: kemEncodedVectorByteCount, by: coefficientPairByteCount) {
            let triple = encapsulationKey[start..<start + coefficientPairByteCount]
            let (first, middle, last) = (triple[start], triple[start + 1], triple[triple.endIndex - 1])
            let low = UInt16(first) | UInt16(middle & lowNibble) << UInt8.bitWidth
            let high = UInt16(middle >> nibbleBits) | UInt16(last) << nibbleBits
            guard low < kemModulus, high < kemModulus else {
                return false
            }
        }
        return true
    }

    /// An encapsulation to `encapsulationKey` from the system's generator: the real ``Encapsulate``. A key that fails
    /// ``acceptsEncapsulationKey(_:)``, or that the library refuses, throws ``PostQuantumError/invalidKey``, before any
    /// library call.
    public static func encapsulate(to encapsulationKey: [UInt8]) throws(PostQuantumError) -> Encapsulation {
        guard acceptsEncapsulationKey(encapsulationKey) else {
            throw .invalidKey
        }
        guard #available(iOS 26, macOS 26, *) else {
            throw .unavailable
        }
        guard let key = try? MLKEM1024.PublicKey(rawRepresentation: encapsulationKey) else {
            throw .invalidKey
        }
        guard let result = try? key.encapsulate() else {
            throw .encapsulation
        }
        return (kct: Array(result.encapsulated), secret: copiedBytes(result.sharedSecret))
    }

    /// The shared secret `kct` carries to the key seeded `seed`, 32 bytes. A ciphertext that is not 1,568 bytes is refused
    /// before any key is built. A corrupt one of the right length gives a wrong secret, not an error (ML-KEM's implicit
    /// rejection), which then fails the frame's AEAD (contract §6).
    public static func decapsulate(_ kct: [UInt8], seed: [UInt8]) throws(PostQuantumError) -> [UInt8] {
        guard #available(iOS 26, macOS 26, *) else {
            throw .unavailable
        }
        guard kct.count == kemCiphertextByteCount else {
            throw .invalidLength
        }
        let key = try kemKey(seed: seed)
        guard let secret = try? key.decapsulate(kct) else {
            throw .decapsulation
        }
        return copiedBytes(secret)
    }

    @available(iOS 26, macOS 26, *)
    private static func kemKey(seed: [UInt8]) throws(PostQuantumError) -> MLKEM1024.PrivateKey {
        guard seed.count == kemSeedByteCount, let key = try? MLKEM1024.PrivateKey(seedRepresentation: seed, publicKey: nil) else {
            throw .invalidKey
        }
        return key
    }
}

/// Why a post-quantum primitive gave nothing. Each names no key, seed or secret, so a log line may carry it.
public enum PostQuantumError: Error, Sendable, Equatable {
    /// The platform has no ML-KEM or ML-DSA: an iPhone below iOS 26, or a gate a test shut.
    case unavailable
    /// A seed or public key of the wrong length, or one the library refuses.
    case invalidKey
    /// A ciphertext of the wrong length.
    case invalidLength
    /// The library would not sign.
    case signing
    /// The library would not encapsulate.
    case encapsulation
    /// The library would not decapsulate.
    case decapsulation
}

/// This identity's ML-DSA-87 key, bound to the identity (contract §3): its public half, which a `pqkeys` frame carries
/// and peers pin once, and a signer over it. The signer is the seam a vector replays a recorded signature through, since
/// neither backend signs deterministically; every build signs with ``PostQuantumCrypto/identitySignature(for:seed:)``
/// under the derived seed. It keeps the seed's bytes, never a CryptoKit key, and has no description that shows them.
public struct PostQuantumIdentity: Sendable, CustomStringConvertible, CustomReflectable {
    /// The ML-DSA-87 public key, 2,592 bytes.
    public let publicKey: [UInt8]
    private let signer: @Sendable ([UInt8]) throws(PostQuantumError) -> [UInt8]

    /// An identity key that signs through `sign`: a vector's recorded signature, or a test's.
    @preconcurrency
    public init(publicKey: [UInt8], sign: @escaping @Sendable ([UInt8]) throws(PostQuantumError) -> [UInt8]) {
        self.publicKey = publicKey
        signer = sign
    }

    /// The identity key derived from `identity`'s Ed25519 seed, or ``PostQuantumError/unavailable`` while `gate` is shut.
    public init(of identity: IdentityKeys, gate: PostQuantumGate = .system) throws(PostQuantumError) {
        guard gate.isAvailable() else {
            throw .unavailable
        }
        let seed = PostQuantumCrypto.identitySeed(signingSeed: identity.signingSeed)
        self.init(publicKey: try PostQuantumCrypto.identityPublicKey(seed: seed)) { message throws(PostQuantumError) in
            try PostQuantumCrypto.identitySignature(for: message, seed: seed)
        }
    }

    /// The identity's ML-DSA-87 signature over `message`, 4,627 bytes.
    public func signature(for message: [UInt8]) throws(PostQuantumError) -> [UInt8] {
        try signer(message)
    }

    /// The key's length alone.
    public var description: String { "PostQuantumIdentity(\(publicKey.count) B)" }

    /// No children, so no dump shows the signer's seed.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
