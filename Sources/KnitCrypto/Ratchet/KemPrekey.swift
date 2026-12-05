public import KnitWire

/// One of this device's ML-KEM-1024 prekeys (the `pqxdh` contract, §3): the seed `d‖z` it is stored as, the encapsulation
/// key the seed derives, its id `kpkid` (a space of its own, from 1), the identity's Ed25519 signature over
/// ``RatchetCrypto/kemPrekeySigningBytes(id:pub:)``, and when it was minted. A `pqkeys` frame publishes ``info``.
///
/// The signature is made once, at the mint, and kept, as ``SignedPrekey``'s is: CryptoKit randomizes Ed25519, and a
/// `pqkeys` frame's ML-DSA signature covers the key it publishes. It keeps the seed's bytes, never a CryptoKit key, so it
/// exists on every OS, and its description and mirror show no seed.
public struct KemPrekey: Sendable, CustomStringConvertible, CustomReflectable {
    /// The prekey's id, `kpkid`.
    public let id: Int
    /// The private key's seed `d‖z`, 64 bytes, for the key store. Never log or send it.
    public let seed: [UInt8]
    /// The encapsulation key, 1,568 bytes.
    public let publicKey: [UInt8]
    /// The identity's Ed25519 signature over ``RatchetCrypto/kemPrekeySigningBytes(id:pub:)``, 64 bytes.
    public let signature: [UInt8]
    /// When it was minted, in epoch milliseconds.
    public let createdAt: Int64

    init(id: Int, seed: [UInt8], publicKey: [UInt8], signature: [UInt8], createdAt: Int64) {
        self.id = id
        self.seed = seed
        self.publicKey = publicKey
        self.signature = signature
        self.createdAt = createdAt
    }

    /// A new prekey from `seed`, signed once by `identity`. Throws ``PrekeyRing/Failure/postQuantum(_:)`` for a seed the
    /// library refuses or an OS without ML-KEM, and ``PrekeyRing/Failure/signing`` when the identity will not sign.
    static func mint(id: Int, seed: [UInt8], signedBy identity: IdentityKeys, createdAt: Int64) throws(PrekeyRing.Failure) -> Self {
        let encapsulationKey: [UInt8]
        do {
            encapsulationKey = try PostQuantumCrypto.kemPublicKey(seed: seed)
        } catch {
            throw .postQuantum(error)
        }
        let signed: [UInt8]
        do {
            signed = try identity.signature(for: RatchetCrypto.kemPrekeySigningBytes(id: id, pub: encapsulationKey))
        } catch {
            throw .signing
        }
        return Self(id: id, seed: seed, publicKey: encapsulationKey, signature: signed, createdAt: createdAt)
    }

    /// The record a `pqkeys` frame publishes as its `kem`.
    public var info: PqPrekey {
        PqPrekey(id: id, pub: publicKey, sig: signature)
    }

    /// The id alone.
    public var description: String { "KemPrekey(\(id))" }

    /// No children, so no dump shows the seed.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
