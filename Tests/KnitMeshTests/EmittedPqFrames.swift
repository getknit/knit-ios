import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// Carol's post-quantum frames in `ios-emitted-v1.json` (the `pqxdh` contract, "Vectors", revision 21), for knit-next's
/// `IosEmittedVectorTest`:
/// - `carolPqKeys`, her `pqkeys` frame: KEM prekey 1 from `fixtureBytes(64, 70)`, her ML-DSA-87 key from her Ed25519 seed;
/// - `carolPqProfile`, her profile with `CAP_PQ`, `pqv` naming that frame's version, and carolSpk1;
/// - `carolV4InitToAlice`, a v4 init she seals to Alice's aliceSpk1 and aliceKem1, for Alice to open;
/// - `aliceV4InitToCarol`, a v4 init this port's stand-in for Alice sealed to Carol's carolSpk1 and carolKem1, which Carol
///   opened, and `carolV3AnswerToAlice`, her v3 answer under that post-quantum root, for Alice to open after re-sealing hers.
///
/// Every seal runs through ``RatchetSessions`` on fixed key pairs, and each encapsulation through the seam: recorded from
/// the system's when the file is written, then handed back from the file, so every DM is checked byte for byte here and
/// re-sealed byte for byte there. Signatures, Ed25519's and ML-DSA's alike, are verified, never compared.
enum EmittedPqFrames {
    typealias Section = KnitTestSupport.EmittedPostQuantum

    static let pqKeys = "carolPqKeys"
    static let profile = "carolPqProfile"
    static let carolInit = "carolV4InitToAlice"
    static let aliceInit = "aliceV4InitToCarol"
    static let carolAnswer = "carolV3AnswerToAlice"

    /// The `pqkeys` frame's version and `sentAt`, past every other frame of Carol's.
    static let pqKeysVersion: Int64 = 1_756_200_020_000
    static let profilePublishedAt = pqKeysVersion + 1000
    /// Past `carolRatchetProfile`'s 2.
    static let profileVersion: Int64 = 3
    static let carolInitAt = pqKeysVersion + 2000
    static let aliceInitAt = pqKeysVersion + 3000
    static let carolAnswerAt = pqKeysVersion + 5000
    static let pqKeysId = fixtureFrameId(43)
    static let carolInitId = fixtureFrameId(40)
    static let aliceInitId = fixtureFrameId(41)
    static let carolAnswerId = fixtureFrameId(42)
    static let carolKemSeed = 70
    static let carolInitSeeds = [71, 72]
    static let aliceInitSeeds = [73, 74]
    static let carolAnswerSeed = 75
    /// `carolRatchetProfile`'s bits with `CAP_PQ`.
    static let capabilities = EmittedRatchetFrames.ratchetCapabilities | Capabilities.pq.rawValue
    static let carolInitBody = "Hi Alice, post-quantum from Swift"
    static let aliceInitBody = "Hi Carol, post-quantum"
    static let carolAnswerBody = "Answered under the post-quantum root"

    static let about =
        "Carol's post-quantum frames (the pqxdh contract): carolPqKeys, her pqkeys frame (KEM prekey carolKem1, her "
        + "ML-DSA-87 key from her Ed25519 seed); carolPqProfile, her profile with CAP_PQ and pqv; carolV4InitToAlice, a v4 "
        + "init she seals to aliceSpk1 and aliceKem1 (replay.carolInitiates); and aliceV4InitToCarol, a v4 init knit-ios's "
        + "stand-in for Alice seals to carolSpk1 and carolKem1, which Carol opens and answers with carolV3AnswerToAlice "
        + "(replay.aliceInitiates). Each scenario starts from fresh state. A kem draw is one encapsulation, its kct and "
        + "secret recorded when the file was written: hand them back from the encapsulation seam. Verify every "
        + "signature, never compare one."

    // MARK: Keys

    static func kemSeed(_ name: String) throws -> (seedSeed: Int, seed: [UInt8]) {
        if name == "carolKem1" {
            return (carolKemSeed, fixtureBytes(PostQuantumCrypto.kemSeedByteCount, seed: carolKemSeed))
        }
        let signed = RatchetVectorReplay.file.kats.pqxdh.pqkeysSigningBytes
        #expect(name == signed.kemPrekey)
        return (signed.kemSeedSeed, try RatchetVectorReplay.kemSeed(name))
    }

    static func kemEntry(_ name: String, owner: String) throws -> Section.KemPrekey {
        let (seedSeed, seed) = try kemSeed(name)
        return Section.KemPrekey(
            owner: owner, id: 1, seedSeed: seedSeed, seed: Hex.encode(seed), ek: Hex.encode(try PostQuantumCrypto.kemPublicKey(seed: seed)))
    }

    /// A party's KEM prekey 1, as its ring holds it; its Ed25519 signature is fresh and only the `pqkeys` frame reads it.
    static func kem(_ name: String, of owner: IdentityKeys) throws -> KemPrekey {
        try KemPrekey.mint(id: 1, seed: try kemSeed(name).seed, signedBy: owner, createdAt: 0)
    }

    /// A signed prekey of `ratchet-v1.json`'s, private half included, as its owner's ring holds it.
    static func signedPrekey(_ name: String) throws -> SignedPrekey {
        let held = try RatchetVectorReplay.prekey(name)
        let vector = try #require(RatchetVectorReplay.file.profiles.prekeys.first { $0.name == name })
        return SignedPrekey(
            id: held.info.id,
            privateKey: held.pair.privateKey,
            publicKey: held.pair.publicKey,
            signature: held.info.sig,
            createdAt: vector.createdAt
        )
    }

    // MARK: The frames

    /// Carol's `pqkeys` envelope, its content made by `content`.
    static func pqKeysEnvelope(_ content: PqKeysContent, carol: IdentityKeys) -> RelayEnvelope {
        RelayEnvelope(type: .pqkeys, id: pqKeysId, senderId: carol.nodeId.string, sentAt: pqKeysVersion, payload: content.encoded)
    }

    /// Carol's `pqkeys` content, freshly signed.
    static func pqKeysContent(carol: IdentityKeys) throws -> PqKeysContent {
        let kem = try kem("carolKem1", of: carol)
        let identity = try PostQuantumIdentity(of: carol)
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: carol.nodeId, bundle: carol.bundle, version: pqKeysVersion, kemId: kem.id, kemPub: kem.publicKey)
        return PqKeysContent(
            version: pqKeysVersion, kem: kem.info, idk: PqIdentity(pub: identity.publicKey, sig: try identity.signature(for: signed)))
    }

    /// Whether a committed `pqkeys` frame is still Carol's: both layers re-encode, it is her frame at its version with
    /// KEM prekey 1 from her seed and her derived ML-DSA key, and all three signatures verify.
    static func isCurrentPqKeys(_ hex: String, carol: IdentityKeys) -> Bool {
        guard let bytes = Hex.decode(hex), let wire = try? WireEnvelope(decoding: bytes),
            let relay = try? RelayEnvelope(decoding: wire.signed), let content = try? PqKeysContent(decoding: relay.payload),
            let kem = try? kem("carolKem1", of: carol), let identity = try? PostQuantumIdentity(of: carol)
        else {
            return false
        }
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: carol.nodeId, bundle: carol.bundle, version: content.version, kemId: content.kem.id, kemPub: content.kem.pub)
        return wire.encoded == bytes && relay.encoded == wire.signed && content.encoded == relay.payload
            && relay == pqKeysEnvelope(content, carol: carol) && content.version == pqKeysVersion && content.kem.id == 1
            && content.kem.pub == kem.publicKey && content.idk.pub == identity.publicKey
            && carol.bundle.isValidSignature(wire.sig, for: wire.signed)
            && carol.bundle.isValidSignature(content.kem.sig, for: RatchetCrypto.kemPrekeySigningBytes(id: 1, pub: content.kem.pub))
            && PostQuantumCrypto.isValidIdentitySignature(content.idk.sig, for: signed, publicKey: identity.publicKey)
    }

    /// Carol's profile with `CAP_PQ`, carolSpk1 carrying `prekeySig`.
    static func profileEnvelope(carol: IdentityKeys, prekeySig: [UInt8]) throws -> RelayEnvelope {
        let prekey = try RatchetVectorReplay.prekey("carolSpk1").info
        let content = ProfileContent(
            name: EmittedRatchetFrames.profileName,
            status: EmittedRatchetFrames.profileStatus,
            pubKey: carol.bundle.encoded,
            deviceTag: DeviceTag.derive("vector-device-carol"),
            protoVersion: WireProtocol.version,
            capabilities: capabilities,
            prekey: PrekeyInfo(id: prekey.id, pub: prekey.pub, sig: prekeySig),
            version: profileVersion,
            pqv: pqKeysVersion
        )
        return RelayEnvelope(
            type: .profile,
            id: "profile-\(carol.nodeId)-\(profilePublishedAt)",
            senderId: carol.nodeId.string,
            sentAt: profilePublishedAt,
            payload: content.encoded
        )
    }

    /// Whether a committed profile is still Carol's: it is exactly ``profileEnvelope(carol:prekeySig:)`` for the prekey
    /// signature it carries, which verifies, as the frame's own does.
    static func isCurrentProfile(_ hex: String, carol: IdentityKeys) -> Bool {
        guard let bytes = Hex.decode(hex), let wire = try? WireEnvelope(decoding: bytes),
            let relay = try? RelayEnvelope(decoding: wire.signed), let content = try? ProfileContent(decoding: relay.payload),
            let prekey = content.prekey, let expected = try? profileEnvelope(carol: carol, prekeySig: prekey.sig)
        else {
            return false
        }
        return wire.encoded == bytes && relay == expected && relay.encoded == wire.signed
            && carol.bundle.isValidSignature(wire.sig, for: wire.signed)
            && carol.bundle.isValidSignature(prekey.sig, for: RatchetCrypto.spkSigningBytes(id: prekey.id, pub: prekey.pub))
    }

    // MARK: The section

    /// Carol's post-quantum frames and their section, each frame kept while still current, so a rewrite moves only what
    /// changed.
    static func vectors(
        carol: IdentityKeys, alice: IdentityKeys, committed: EmittedVectors?
    ) throws -> (frames: [String: VectorFrame], section: Section) {
        let frames = committed?.frames ?? [:]
        let pqKeysWire =
            try frames[pqKeys].map(\.wire).flatMap { isCurrentPqKeys($0, carol: carol) ? $0 : nil }
            ?? Hex.encode(signed(pqKeysEnvelope(try pqKeysContent(carol: carol), carol: carol), by: carol).encoded)
        let prekeySig = try carol.signature(
            for: RatchetCrypto.spkSigningBytes(id: 1, pub: try RatchetVectorReplay.prekey("carolSpk1").info.pub))
        let profileWire =
            try frames[profile].map(\.wire).flatMap { isCurrentProfile($0, carol: carol) ? $0 : nil }
            ?? Hex.encode(signed(try profileEnvelope(carol: carol, prekeySig: prekeySig), by: carol).encoded)
        let current = committed?.pq.flatMap { section in try? isCurrent(section, frames: frames, carol: carol, alice: alice) } == true
        let exchanged = try exchanges(carol: carol, alice: alice, committed: current ? committed?.pq : nil)
        func kept(_ name: String) -> String {
            current ? frames[name]?.wire ?? "" : Hex.encode(exchanged.wires[name]?.encoded ?? [])
        }
        let section = Section(
            about: about,
            kemPrekeys: ["carolKem1": try kemEntry("carolKem1", owner: "carol"), "aliceKem1": try kemEntry("aliceKem1", owner: "alice")],
            identityKey: Section.IdentityKey(
                owner: "carol",
                xi: Hex.encode(PostQuantumCrypto.identitySeed(signingSeed: carol.signingSeed)),
                publicKey: Hex.encode(try PostQuantumIdentity(of: carol).publicKey)
            ),
            pqKeysFrame: pqKeys,
            pqKeysVersion: pqKeysVersion,
            profileFrame: profile,
            seals: current ? committed?.pq?.seals ?? exchanged.seals : exchanged.seals,
            replay: [
                "carolInitiates": [Section.Step(op: "open", actor: "alice", frame: carolInit)],
                "aliceInitiates": [
                    Section.Step(op: "seal", actor: "alice", frame: aliceInit),
                    Section.Step(op: "open", actor: "alice", frame: carolAnswer),
                ],
            ]
        )
        return (
            [
                pqKeys: VectorFrame(sender: "carol", version: pqKeysVersion, wire: pqKeysWire),
                profile: VectorFrame(
                    sender: "carol", prekey: "carolSpk1", capabilities: capabilities, version: profileVersion, wire: profileWire),
                carolInit: VectorFrame(sender: "carol", recipient: "alice", body: carolInitBody, wire: kept(carolInit)),
                carolAnswer: VectorFrame(sender: "carol", recipient: "alice", body: carolAnswerBody, wire: kept(carolAnswer)),
            ],
            section
        )
    }

    /// Whether a committed section and its DM frames are what this build makes from the section's own recorded draws:
    /// every DM's signed bytes the same, its signature verifying, and every seal entry the same.
    static func isCurrent(_ section: Section, frames: [String: VectorFrame], carol: IdentityKeys, alice: IdentityKeys) throws -> Bool {
        let remade = try exchanges(carol: carol, alice: alice, committed: section)
        for name in [carolInit, carolAnswer] {
            guard let hex = frames[name]?.wire, let bytes = Hex.decode(hex), let wire = try? WireEnvelope(decoding: bytes),
                wire.encoded == bytes, wire.signed == remade.wires[name]?.signed, carol.bundle.isValidSignature(wire.sig, for: wire.signed)
            else {
                return false
            }
        }
        guard let aliceWire = section.seals[aliceInit]?.wire.flatMap(Hex.decode).flatMap({ try? WireEnvelope(decoding: $0) }),
            alice.bundle.isValidSignature(aliceWire.sig, for: aliceWire.signed)
        else {
            return false
        }
        return remade.seals == section.seals
    }

    private static func signed(_ relay: RelayEnvelope, by keys: IdentityKeys) throws -> WireEnvelope {
        let signed = relay.encoded
        return WireEnvelope(sig: try keys.signature(for: signed), signed: signed)
    }
}
