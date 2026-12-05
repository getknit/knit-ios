import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto

/// knit-next's post-quantum known answers (`ratchet-v1.json`'s `kats.mlkem1024`, `kats.mldsa87` and `kats.pqxdh`, the
/// `pqxdh` contract, "Vectors"), each rebuilt with this port's primitives, and `negative.malformedEncapsulationKey`, the
/// one case of that list that is no frame. Neither backend can seed an encapsulation or an ML-DSA signature, so a key is
/// derived from its seed and a recorded ciphertext decapsulated, and a signature is verified, never compared.
@Suite(.enabled(if: PostQuantumGate.system.isAvailable(), "ML-KEM and ML-DSA need iOS 26 or macOS 26"))
struct PostQuantumVectorTests {
    private let file = RatchetVectors.file
    private var kats: RatchetVectors.Kats { file.kats }

    private func identity(_ name: String) throws -> IdentityKeys {
        let entry = try #require(file.identities[name])
        return try #require(IdentityKeys(signingSeed: hexBytes(entry.signingSeed), agreementScalar: hexBytes(entry.agreementScalar)))
    }

    // MARK: ML-KEM-1024

    /// Bob's KEM prekey 1: the seed is `fixtureBytes(64, 53)`, the key it derives is the file's, and the recorded `kct`
    /// decapsulates to the recorded secret.
    @Test func theKemPrekeyDerivesItsKeyAndDecapsulatesTheRecordedCiphertext() throws {
        let kem = kats.mlkem1024
        let seed = hexBytes(kem.seed)
        #expect(seed == fixtureBytes(PostQuantumCrypto.kemSeedByteCount, seed: kem.seedSeed))
        #expect(hexBytes(kem.m) == fixtureBytes(32, seed: kem.mSeed))
        let encapsulationKey = try PostQuantumCrypto.kemPublicKey(seed: seed)
        #expect(hexString(encapsulationKey) == kem.ek)
        #expect(sha256Hex(encapsulationKey) == kem.ekSha256)
        #expect(PostQuantumCrypto.acceptsEncapsulationKey(encapsulationKey))
        let kct = hexBytes(kem.kct)
        #expect(kct.count == PostQuantumCrypto.kemCiphertextByteCount)
        #expect(hexString(try PostQuantumCrypto.decapsulate(kct, seed: seed)) == kem.sharedSecret)
    }

    // MARK: ML-DSA-87

    /// Alice's ML-DSA-87 key: ξ from her Ed25519 seed under the contract's label, the key from ξ, and Android's signature
    /// over the message verifies under it.
    @Test func theIdentityKeyDerivesFromTheEd25519SeedAndVerifiesTheSignature() throws {
        let dsa = kats.mldsa87
        let alice = try identity(dsa.identity)
        #expect(hexBytes(dsa.ed25519Seed) == alice.signingSeed, "the RFC 8032 secret key, never the clamped scalar")
        #expect(hexBytes(dsa.info) == Array("knit/pq/v1/mldsa87".utf8))
        let xi = PostQuantumCrypto.identitySeed(signingSeed: alice.signingSeed)
        #expect(hexString(xi) == dsa.xi)
        let publicKey = try PostQuantumCrypto.identityPublicKey(seed: xi)
        #expect(hexString(publicKey) == dsa.publicKey)
        #expect(sha256Hex(publicKey) == dsa.publicKeySha256)
        #expect(try PostQuantumIdentity(of: alice).publicKey == publicKey)
        let message = hexBytes(dsa.message)
        #expect(message == Array(dsa.messageText.utf8))
        let signature = hexBytes(dsa.signature)
        #expect(signature.count == PostQuantumCrypto.identitySignatureByteCount)
        #expect(PostQuantumCrypto.isValidIdentitySignature(signature, for: message, publicKey: publicKey))
        var tampered = signature
        tampered[0] ^= 1
        #expect(!PostQuantumCrypto.isValidIdentitySignature(tampered, for: message, publicKey: publicKey))
        #expect(!PostQuantumCrypto.isValidIdentitySignature(signature, for: message + [0], publicKey: publicKey))
    }

    // MARK: PQXDH

    /// The v4 root from both sides: X3DH's three exchanges, then the KEM secret, the initiator's from `kats.mlkem1024`'s
    /// recorded encapsulation and the responder's from decapsulating its `kct`.
    @Test func bothSidesOfPQXDHReachTheRoot() throws {
        let pq = kats.pqxdh
        let alice = try identity(pq.initiator)
        let bob = try identity(pq.responder)
        #expect(hexBytes(pq.initiate.ikPriv) == alice.agreementScalar && hexBytes(pq.initiate.peerIkPub) == bob.bundle.agreementKey)
        #expect(hexBytes(pq.respond.ikPriv) == bob.agreementScalar && hexBytes(pq.respond.peerIkPub) == alice.bundle.agreementKey)
        #expect(pq.initiate.ekPriv == kats.x3dh.initiate.ekPriv && pq.initiate.peerSpkPub == kats.x3dh.initiate.peerSpkPub)
        #expect(pq.respond.spkPriv == kats.x3dh.respond.spkPriv && pq.respond.peerEkPub == kats.x3dh.respond.peerEkPub)
        #expect(pq.initiate.peerKemPrekey == kats.mlkem1024.prekey && pq.initiate.kpkid == 1)
        #expect(pq.initiate.ssKem == kats.mlkem1024.sharedSecret)
        #expect(pq.respond.kemSeed == kats.mlkem1024.seed && pq.respond.kct == kats.mlkem1024.kct)
        #expect(hexBytes(pq.info) == Array("knit/dm/v4/pqxdh".utf8))

        let dh1 = try RatchetCrypto.dh(hexBytes(pq.initiate.ikPriv), hexBytes(pq.initiate.peerSpkPub))
        let dh2 = try RatchetCrypto.dh(hexBytes(pq.initiate.ekPriv), hexBytes(pq.initiate.peerIkPub))
        let dh3 = try RatchetCrypto.dh(hexBytes(pq.initiate.ekPriv), hexBytes(pq.initiate.peerSpkPub))
        #expect(hexString(dh1) == pq.dh1 && hexString(dh2) == pq.dh2 && hexString(dh3) == pq.dh3)
        #expect(hexBytes(pq.ikm) == [UInt8](repeating: 0xFF, count: 32) + dh1 + dh2 + dh3 + hexBytes(pq.initiate.ssKem))

        let initiated = try RatchetCrypto.pqxdhInitiate(
            ikPriv: hexBytes(pq.initiate.ikPriv),
            ekPriv: hexBytes(pq.initiate.ekPriv),
            peerIkPub: hexBytes(pq.initiate.peerIkPub),
            peerSpkPub: hexBytes(pq.initiate.peerSpkPub),
            kemSecret: hexBytes(pq.initiate.ssKem)
        )
        let secret = try PostQuantumCrypto.decapsulate(hexBytes(pq.respond.kct), seed: hexBytes(pq.respond.kemSeed))
        let responded = try RatchetCrypto.pqxdhRespond(
            ikPriv: hexBytes(pq.respond.ikPriv),
            spkPriv: hexBytes(pq.respond.spkPriv),
            peerIkPub: hexBytes(pq.respond.peerIkPub),
            peerEkPub: hexBytes(pq.respond.peerEkPub),
            kemSecret: secret
        )
        #expect(hexString(initiated) == pq.root)
        #expect(hexString(responded) == pq.root)
        #expect(pq.root != kats.x3dh.root, "the KEM secret moves the root")
    }

    /// Both v4 header bindings, the 140 bytes v4 appends to its AAD, from the listed header and `kats.mlkem1024`'s `kct`.
    @Test(arguments: ["initFlags0", "initFlags1"])
    func theV4HeaderBindingIsKnitNexts(name: String) throws {
        let binding = try #require(kats.pqxdh.headerBindingBytesV4[name])
        let initial = try #require(binding.initial)
        let pq = try #require(initial.pq)
        let kct = hexBytes(kats.mlkem1024.kct)
        #expect(sha256Hex(kct) == pq.kctSha256)
        let header = RatchetHeader(
            se: binding.se, ek: hexBytes(binding.ek), pe: binding.pe, n: binding.n, initial: nil, flags: binding.flags)
        let bytes = RatchetCrypto.headerBindingBytesV4(
            header,
            initial: RatchetInit(eph: hexBytes(initial.eph), pkid: initial.pkid, at: initial.at),
            pq: PqInit(kpkid: pq.kpkid, kct: kct)
        )
        #expect(hexString(bytes) == binding.bytes)
        #expect(bytes.count == 140)
    }

    /// Alice's first v4 frame's nonce: her epoch 1 under the v4 root, its message key 0, and the v4 label over the AAD
    /// with `initFlags0`'s binding appended.
    @Test func theV4NonceIsKnitNexts() throws {
        let nonce = kats.pqxdh.messageNonceV4
        let epoch = try #require(kats.draws["aliceEpoch1"])
        let binding = try #require(kats.pqxdh.headerBindingBytesV4[nonce.headerBinding])
        #expect(binding.ek == epoch.pub && binding.se == 1 && binding.pe == 0 && binding.n == 0)
        let dhShared = try RatchetCrypto.dh(hexBytes(epoch.priv), hexBytes(kats.pqxdh.initiate.peerSpkPub))
        #expect(hexString(dhShared) == nonce.dhShared)
        let keys = RatchetCrypto.deriveEpoch(
            sessionRoot: hexBytes(kats.pqxdh.root), dhShared: dhShared, senderIsInitiator: true, senderEpoch: 1, baseEpoch: 0)
        #expect(hexString(keys.chainKey) == nonce.chainKey)
        let messageKey = RatchetCrypto.messageKey(keys.chainKey)
        #expect(hexString(messageKey) == nonce.mk)
        #expect(hexBytes(nonce.aad) == Array(nonce.aadText.utf8))
        let bound = hexBytes(nonce.aad) + hexBytes(binding.bytes)
        #expect(hexString(bound) == nonce.boundAad)
        #expect(hexString(RatchetCrypto.messageNonceV4(messageKey: messageKey, aad: bound)) == nonce.nonce)
        #expect(
            RatchetCrypto.messageNonceV4(messageKey: messageKey, aad: bound)
                != RatchetCrypto.messageNonce(messageKey: messageKey, aad: bound))
    }

    /// Bob's KEM prekey's signed bytes, and his Ed25519 signature over them, which verifies.
    @Test func theKemPrekeysSignedBytesAreKnitNextsAndItsSignatureVerifies() throws {
        let signed = kats.pqxdh.pqspkSigningBytes
        #expect(signed.prekey == kats.mlkem1024.prekey)
        let bytes = RatchetCrypto.kemPrekeySigningBytes(id: signed.id, pub: hexBytes(kats.mlkem1024.ek))
        #expect(hexString(bytes) == signed.bytes)
        #expect(bytes.count == 1588)
        #expect(try identity(signed.owner).bundle.isValidSignature(hexBytes(signed.sig), for: bytes))
    }

    /// The bytes Alice's ML-DSA-87 key signs in her `pqkeys` frame, rebuilt from her node id, her bundle and her KEM prekey 1
    /// from its seed.
    @Test func thePqKeysSignedBytesAreKnitNexts() throws {
        let signed = kats.pqxdh.pqkeysSigningBytes
        let alice = try identity("alice")
        #expect(signed.nodeId == alice.nodeId.string)
        #expect(hexBytes(signed.sigPub) == alice.bundle.signingKey && hexBytes(signed.hpkePub) == alice.bundle.agreementKey)
        #expect(hexBytes(signed.kemSeed) == fixtureBytes(PostQuantumCrypto.kemSeedByteCount, seed: signed.kemSeedSeed))
        let kemPub = try PostQuantumCrypto.kemPublicKey(seed: hexBytes(signed.kemSeed))
        let bytes = RatchetCrypto.pqKeysSigningBytes(
            nodeId: alice.nodeId, bundle: alice.bundle, version: signed.version, kemId: signed.kemId, kemPub: kemPub)
        #expect(hexString(bytes) == signed.bytes)
        #expect(bytes.count == signed.length && signed.length == 1687)
    }

    // MARK: negative.malformedEncapsulationKey

    private func malformed() throws -> RatchetVectors.EncapsulationKeyCase {
        let entry = try #require(file.negative.first { $0.name == "malformedEncapsulationKey" })
        #expect(entry.kind == "encapsulationKey" && entry.steps.isEmpty && entry.parties.isEmpty)
        return try #require(entry.encapsulationKey)
    }

    /// Coefficient 0 set to q: our own modulus check refuses the key, which differs from Bob's KEM prekey in that
    /// coefficient alone, and which CryptoKit's import would take (contract §4, step 6, revision 2).
    @Test func theModulusCheckRefusesTheMalformedKey() throws {
        let entry = try malformed()
        #expect(entry.prekey == kats.mlkem1024.prekey && !entry.modulusCheck && entry.expect == "REFUSED")
        let malformed = hexBytes(entry.ek)
        var honest = hexBytes(kats.mlkem1024.ek)
        #expect(PostQuantumCrypto.acceptsEncapsulationKey(honest))
        #expect(!PostQuantumCrypto.acceptsEncapsulationKey(malformed))
        #expect(malformed[0] == 0x01 && malformed[1] & 0x0F == 0x0D && malformed[1] >> 4 == honest[1] >> 4)
        honest[0] = malformed[0]
        honest[1] = malformed[1]
        #expect(honest == malformed, "only coefficient 0 moved")
    }

    /// A seal toward the malformed key, Alice ready toward Bob with it: the modulus check runs before the encapsulation seam,
    /// so nothing is encapsulated and no init or session is made (`seal.expect`, `NO_SEAL`).
    @Test func aSealTowardTheMalformedKeyEncapsulatesNothing() throws {
        let entry = try malformed()
        #expect(entry.seal.actor == "alice" && entry.seal.peer == "bob" && entry.seal.expect == "NO_SEAL")
        let alice = try identity(entry.seal.actor)
        let bob = try identity(entry.seal.peer)
        let prekey = try #require(file.profiles.prekeys.first { $0.name == "bobSpk1" })
        let pin = try #require(
            PeerPrekey(verifying: PrekeyInfo(id: prekey.id, pub: hexBytes(prekey.pub), sig: hexBytes(prekey.sig)), signedBy: bob.bundle))
        let calls = Lock(0)
        // swiftlint:disable:next trailing_closure - a trailing closure would bind to `keyPair`, the first closure parameter
        let engine = RatchetEngine(encapsulate: { key throws(PostQuantumError) in
            calls.withLock { $0 += 1 }
            return try PostQuantumCrypto.encapsulate(to: key)
        })
        #expect(throws: RatchetCryptoError.postQuantum(.invalidKey)) {
            try engine.initiate(
                peerId: bob.nodeId,
                identity: alice,
                peerIdentity: bob.bundle,
                peerPrekey: pin,
                peerKem: RatchetEngine.PeerKemKey(id: 1, publicKey: hexBytes(entry.ek)),
                now: entry.pqkeys.now
            )
        }
        #expect(calls.withLock { $0 } == 0, "the seam is never handed a key the modulus check refuses")
        #expect(throws: PostQuantumError.invalidKey) { try PostQuantumCrypto.encapsulate(to: hexBytes(entry.ek)) }
    }

    /// Bob's `pqkeys` frame carrying the malformed key is fully signed: its KEM prekey's Ed25519 signature and its ML-DSA
    /// signature both verify, so only the modulus check refuses it (`PQKEYS_KEM_INVALID`, which `PqKeysVectorTests` delivers
    /// to an engine).
    @Test func theMalformedKeysPqKeysFrameIsSignedThroughout() throws {
        let entry = try malformed()
        let bob = try identity(entry.pqkeys.sender)
        let wire = try WireEnvelope(decoding: hexBytes(entry.pqkeys.wire))
        #expect(wire.signed.count == entry.pqkeys.signedBytes)
        #expect(bob.bundle.isValidSignature(wire.sig, for: wire.signed))
        let relay = try RelayEnvelope(decoding: wire.signed)
        #expect(relay.type == .pqkeys && relay.senderId == bob.nodeId.string)
        let content = try PqKeysContent(decoding: relay.payload)
        #expect(content.encoded == relay.payload)
        #expect(content.kem.pub == hexBytes(entry.ek) && content.version == entry.pqkeys.version)
        #expect(
            bob.bundle.isValidSignature(content.kem.sig, for: RatchetCrypto.kemPrekeySigningBytes(id: content.kem.id, pub: content.kem.pub))
        )
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: bob.nodeId, bundle: bob.bundle, version: content.version, kemId: content.kem.id, kemPub: content.kem.pub)
        #expect(content.idk.pub == (try PostQuantumIdentity(of: bob)).publicKey)
        #expect(PostQuantumCrypto.isValidIdentitySignature(content.idk.sig, for: signed, publicKey: content.idk.pub))
        #expect(!PostQuantumCrypto.acceptsEncapsulationKey(content.kem.pub))
    }
}
