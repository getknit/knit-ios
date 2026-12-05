import Crypto
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto

/// The `pqxdh` contract's primitives (§1, §3, §4 and §6): the derived ML-DSA-87 identity, ML-KEM-1024 from a stored seed,
/// and the v4 layouts beside v3's. The layouts' expected values were computed apart from this code, in Python from the
/// contract's text (HMAC-SHA256 HKDF, ikm first); knit-next's `ratchet-v1.json` pins them across the pair once Android's
/// first handoff lands. The primitives' tests run wherever the OS has them: on Linux, and on macOS 26 or later.
@Suite struct PostQuantumCryptoTests {
    private static let available = PostQuantumGate.system.isAvailable()

    private func keys(_ seed: Int) throws -> IdentityKeys {
        try #require(IdentityKeys(signingSeed: fixtureBytes(32, seed: seed), agreementScalar: fixtureBytes(32, seed: seed + 1)))
    }

    // MARK: Layouts

    @Test func theIdentitySeedIsHkdfOfTheEd25519SeedUnderItsLabel() {
        #expect(
            Hex.encode(PostQuantumCrypto.identitySeed(signingSeed: fixtureBytes(32, seed: 1)))
                == "aad73d7112b676058409403912aba2b7c3cb890045bf38aa42cbd635a500b5b2")
    }

    @Test func theV4RootTakesTheKemSecretAfterTheThreeExchanges() throws {
        let root = try RatchetCrypto.pqxdhRoot(
            fixtureBytes(32, seed: 1), fixtureBytes(32, seed: 2), fixtureBytes(32, seed: 3), fixtureBytes(32, seed: 4))
        #expect(Hex.encode(root) == "5d700b40436d3a808b8909346f0e055ab88da4569bcd03d3ece23db5fc3b0711")
        #expect(throws: RatchetCryptoError.invalidKey, "a secret that is not 32 bytes") {
            try RatchetCrypto.pqxdhRoot(fixtureBytes(32, seed: 1), fixtureBytes(32, seed: 2), fixtureBytes(32, seed: 3), [1])
        }
    }

    @Test func bothSidesDeriveOneV4RootAndItIsNotTheClassicalOne() throws {
        let alice = try keys(10)
        let bob = try keys(20)
        let ephemeral = try RatchetCrypto.KeyPair(privateKey: fixtureBytes(32, seed: 30))
        let prekey = try RatchetCrypto.KeyPair(privateKey: fixtureBytes(32, seed: 40))
        let secret = fixtureBytes(32, seed: 50)
        let initiated = try RatchetCrypto.pqxdhInitiate(
            ikPriv: alice.agreementScalar,
            ekPriv: ephemeral.privateKey,
            peerIkPub: bob.bundle.agreementKey,
            peerSpkPub: prekey.publicKey,
            kemSecret: secret
        )
        let responded = try RatchetCrypto.pqxdhRespond(
            ikPriv: bob.agreementScalar,
            spkPriv: prekey.privateKey,
            peerIkPub: alice.bundle.agreementKey,
            peerEkPub: ephemeral.publicKey,
            kemSecret: secret
        )
        #expect(initiated == responded)
        let classical = try RatchetCrypto.x3dhInitiate(
            ikPriv: alice.agreementScalar,
            ekPriv: ephemeral.privateKey,
            peerIkPub: bob.bundle.agreementKey,
            peerSpkPub: prekey.publicKey
        )
        #expect(initiated != classical)
    }

    @Test func theV4BindingIs140BytesInTheContractsOrder() {
        let initial = RatchetInit(eph: fixtureBytes(32, seed: 7), pkid: 4, at: 1234)
        let pq = PqInit(kpkid: 5, kct: fixtureBytes(1568, seed: 9))
        let header = RatchetHeader(se: 1, ek: fixtureBytes(32, seed: 5), pe: 2, n: 3, initial: nil, flags: 1)
        let binding = RatchetCrypto.headerBindingBytesV4(header, initial: initial, pq: pq)
        #expect(binding.count == 140)
        #expect(
            Hex.encode(binding)
                == "6b6e69742f646d2f76342f68647200000001050c131a21282f363d444b525960676e757c838a91989fa6adb4bbc2c9d0d7de0000000200"
                + "0000030101070e151c232a31383f464d545b626970777e858c939aa1a8afb6bdc4cbd2d9e00000000400000000000004d200000005529c"
                + "3f9c7d947aa409582001e46abedbe6e3d59c35fde5426f5e4371207d071f")
        let nonce = RatchetCrypto.messageNonceV4(messageKey: fixtureBytes(32, seed: 1), aad: Array("aad".utf8) + binding)
        #expect(Hex.encode(nonce) == "ac63d8bf3aa0416247be21fc")
    }

    @Test func theSignedBytesAreTheContractsLayouts() throws {
        let pqspk = RatchetCrypto.kemPrekeySigningBytes(id: 7, pub: fixtureBytes(1568, seed: 3))
        #expect(pqspk.count == 1588)
        #expect(sha256Hex(pqspk) == "97e437fb7d72ae50a7084c2065ab9fc7e72753708dd320714ae613f7b2365318")
        let node = try #require(NodeId(String(repeating: "a", count: NodeId.length)))
        let bundle = try #require(PublicKeyBundle(signingKey: fixtureBytes(32, seed: 1), agreementKey: fixtureBytes(32, seed: 2)))
        let kemPub = fixtureBytes(1568, seed: 3)
        let pqkeys = RatchetCrypto.pqKeysSigningBytes(nodeId: node, bundle: bundle, version: 1_700_000_000_000, kemId: 7, kemPub: kemPub)
        #expect(pqkeys.count == 1687)
        #expect(sha256Hex(pqkeys) == "b8153a41add60ec32c7c74fdef3c4019d801b2d73dee125b94a1dac2ce6ec84a")
        #expect(
            Hex.encode(RatchetCrypto.kemPrekeySigningBytes(id: -1, pub: [])) == "6b6e69742f646d2f76342f707173706bffffffff",
            "a peer's number is truncated, never a trap")
    }

    @Test func v3sLayoutsDoNotMove() {
        let initial = RatchetInit(eph: fixtureBytes(32, seed: 7), pkid: 4, at: 1234, pq: PqInit(kpkid: 5, kct: [1]))
        let header = RatchetHeader(se: 1, ek: fixtureBytes(32, seed: 5), pe: 2, n: 3, initial: initial, flags: 1)
        var classical = header
        classical.initial?.pq = nil
        #expect(RatchetCrypto.headerBindingBytes(header) == RatchetCrypto.headerBindingBytes(classical), "v3 never reads pq")
        #expect(RatchetCrypto.headerBindingBytes(header).count == 104)
    }

    // MARK: Primitives

    @Test(.enabled(if: available)) func aKemSeedRoundTripsThroughEncapsulation() throws {
        let seed = fixtureBytes(64, seed: 3)
        let publicKey = try PostQuantumCrypto.kemPublicKey(seed: seed)
        #expect(publicKey.count == PostQuantumCrypto.kemPublicKeyByteCount)
        #expect(try PostQuantumCrypto.kemPublicKey(seed: seed) == publicKey, "a seed is the key")
        #expect(PostQuantumCrypto.acceptsEncapsulationKey(publicKey))
        let sent = try PostQuantumCrypto.encapsulate(to: publicKey)
        #expect(sent.kct.count == PostQuantumCrypto.kemCiphertextByteCount && sent.secret.count == PostQuantumCrypto.kemSecretByteCount)
        #expect(try PostQuantumCrypto.decapsulate(sent.kct, seed: seed) == sent.secret)
        var corrupt = sent.kct
        corrupt[0] ^= 1
        #expect(try PostQuantumCrypto.decapsulate(corrupt, seed: seed) != sent.secret, "implicit rejection: a wrong secret, no error")
    }

    @Test(.enabled(if: available)) func malformedKemInputsAreRefusedWithoutATrap() throws {
        #expect(throws: PostQuantumError.invalidKey) { try PostQuantumCrypto.kemPublicKey(seed: fixtureBytes(63, seed: 1)) }
        #expect(throws: PostQuantumError.invalidLength) {
            try PostQuantumCrypto.decapsulate(fixtureBytes(1567, seed: 1), seed: fixtureBytes(64, seed: 3))
        }
        // Every coefficient 0xFFF, past the modulus: our own check refuses it before the library, whose import on
        // CryptoKit takes it (macOS 27.2.1).
        let outOfRange = [UInt8](repeating: 0xFF, count: 1536) + fixtureBytes(32, seed: 1)
        #expect(throws: PostQuantumError.invalidKey) { try PostQuantumCrypto.encapsulate(to: outOfRange) }
        let real = try PostQuantumCrypto.kemPublicKey(seed: fixtureBytes(64, seed: 3))
        #expect(PostQuantumCrypto.acceptsEncapsulationKey(real), "a real key passes")
    }

    /// FIPS 203 §7.2's modulus check, our own byte arithmetic on every platform and below the gate (contract §4, step 5,
    /// revision 2): each of the 1,024 12-bit coefficients in the first 1,536 bytes must be below 3,329, and the key must be
    /// exactly 1,568 bytes.
    @Test func theModulusCheckIsOurOwn() {
        let zero = [UInt8](repeating: 0, count: PostQuantumCrypto.kemPublicKeyByteCount)
        #expect(PostQuantumCrypto.acceptsEncapsulationKey(zero))
        // `zero` with the coefficient at `index` set to `value`.
        func with(_ value: UInt16, at index: Int) -> [UInt8] {
            var key = zero
            let start = index / 2 * 3
            if index.isMultiple(of: 2) {
                key[start] = UInt8(truncatingIfNeeded: value)
                key[start + 1] = key[start + 1] & 0xF0 | UInt8(truncatingIfNeeded: value >> 8)
            } else {
                key[start + 1] = key[start + 1] & 0x0F | UInt8(truncatingIfNeeded: value << 4)
                key[start + 2] = UInt8(truncatingIfNeeded: value >> 4)
            }
            return key
        }
        for index in [0, 1, 1022, 1023] {
            #expect(PostQuantumCrypto.acceptsEncapsulationKey(with(3328, at: index)), "3328 at \(index) is in range")
            #expect(!PostQuantumCrypto.acceptsEncapsulationKey(with(3329, at: index)), "3329 at \(index) is q")
            #expect(!PostQuantumCrypto.acceptsEncapsulationKey(with(4095, at: index)), "4095 at \(index)")
        }
        #expect(with(3329, at: 0)[0...1] == [0x01, 0x0D])
        #expect(with(3329, at: 1)[1...2] == [0x10, 0xD0])
        #expect(PostQuantumCrypto.acceptsEncapsulationKey(zero.prefix(1536) + [UInt8](repeating: 0xFF, count: 32)), "ρ is free")
        #expect(!PostQuantumCrypto.acceptsEncapsulationKey(Array(zero.dropLast())))
        #expect(!PostQuantumCrypto.acceptsEncapsulationKey(zero + [0]))
        #expect(!PostQuantumCrypto.acceptsEncapsulationKey([UInt8](repeating: 0xFF, count: 1536) + fixtureBytes(32, seed: 1)))
        #expect(throws: PostQuantumError.invalidKey) { try PostQuantumCrypto.encapsulate(to: with(3329, at: 7)) }
    }

    @Test(.enabled(if: available)) func theIdentityKeyIsDerivedSignsAndVerifies() throws {
        let identity = try keys(1)
        let derived = try PostQuantumIdentity(of: identity)
        #expect(derived.publicKey.count == PostQuantumCrypto.identityPublicKeyByteCount)
        #expect(try PostQuantumIdentity(of: identity).publicKey == derived.publicKey, "every copy of the identity has the same key")
        #expect(try PostQuantumIdentity(of: keys(5)).publicKey != derived.publicKey)
        let message = Array("knit".utf8)
        let signature = try derived.signature(for: message)
        #expect(signature.count == PostQuantumCrypto.identitySignatureByteCount)
        // Verified, never compared: the signature is randomized.
        #expect(PostQuantumCrypto.isValidIdentitySignature(signature, for: message, publicKey: derived.publicKey))
        #expect(!PostQuantumCrypto.isValidIdentitySignature(signature, for: Array("knot".utf8), publicKey: derived.publicKey))
        #expect(!PostQuantumCrypto.isValidIdentitySignature(signature, for: message, publicKey: [1, 2, 3]))
        #expect("\(derived)" == "PostQuantumIdentity(2592 B)")
    }

    @Test func aShutGateGivesNoIdentityKey() throws {
        #expect(throws: PostQuantumError.unavailable) { try PostQuantumIdentity(of: keys(1), gate: .unavailable) }
        #expect(!PostQuantumGate.unavailable.isAvailable())
    }

    @Test func theSigningSeamReplaysARecordedSignature() throws {
        let recorded = fixtureBytes(PostQuantumCrypto.identitySignatureByteCount, seed: 4)
        let replay = PostQuantumIdentity(publicKey: [1]) { _ in recorded }
        #expect(try replay.signature(for: [9]) == recorded)
    }
}
