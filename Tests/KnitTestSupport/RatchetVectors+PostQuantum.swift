extension RatchetVectors {
    /// `kats.mlkem1024`: Bob's KEM prekey 1 from its seed `d‖z`, and a ciphertext Android encapsulated to it with the
    /// recorded `m`. A port that cannot seed an encapsulation derives the key and decapsulates (the `pqxdh` contract,
    /// "Vectors").
    public struct MLKEM1024: Decodable, Sendable {
        /// The prekey's name, as a party's `holdsKemPrekeys` and `kemPins` name it.
        public let prekey: String
        /// The fixture seed of `seed`.
        public let seedSeed: Int
        /// The 64-byte seed `d‖z`.
        public let seed: String
        /// The encapsulation key it derives, 1,568 bytes.
        public let ek: String
        /// SHA-256 of `ek`.
        public let ekSha256: String
        /// The fixture seed of `m`.
        public let mSeed: Int
        /// The encapsulation's randomness, for a port that can seed it.
        public let m: String // swiftlint:disable:this identifier_name - FIPS 203's name, which the file keys it by
        /// The ciphertext, 1,568 bytes.
        public let kct: String
        /// The shared secret it carries.
        public let sharedSecret: String
    }

    /// `kats.mldsa87`: an identity's ML-DSA-87 key from its Ed25519 seed (contract §3), and a deterministic signature,
    /// verified, never compared.
    public struct MLDSA87: Decodable, Sendable {
        /// Whose, by name in `identities`.
        public let identity: String
        /// The RFC 8032 secret key.
        public let ed25519Seed: String
        /// The HKDF info, `"knit/pq/v1/mldsa87"`.
        public let info: String
        /// ξ, the ML-DSA-87 seed.
        public let xi: String
        /// The public key ξ makes, 2,592 bytes.
        public let publicKey: String
        /// SHA-256 of the public key.
        public let publicKeySha256: String
        /// The message, as text.
        public let messageText: String
        /// The same, as bytes.
        public let message: String
        /// The signature: verify it, never compare it.
        public let signature: String
    }

    /// `kats.pqxdh`: the v4 root over `x3dh`'s exchange and Bob's KEM prekey, the v4 header binding and nonce, and the
    /// bytes a KEM prekey's and a `pqkeys` frame's signatures cover.
    public struct PQXDH: Decodable, Sendable {
        /// Who initiated, by name.
        public let initiator: String
        /// Who responded, by name.
        public let responder: String
        /// The initiator's inputs.
        public let initiate: Initiate
        /// The responder's inputs.
        public let respond: Respond
        /// X25519(initiator's identity, responder's prekey).
        public let dh1: String
        /// X25519(initiator's ephemeral, responder's identity).
        public let dh2: String
        /// X25519(initiator's ephemeral, responder's prekey).
        public let dh3: String
        /// `0xFF×32 ‖ DH1 ‖ DH2 ‖ DH3 ‖ ss_kem`.
        public let ikm: String
        /// The HKDF info, `"knit/dm/v4/pqxdh"`.
        public let info: String
        /// The root both derive.
        public let root: String
        /// v4 header bindings, by name: `initFlags0` and `initFlags1`. Their init's `pq` lists `kctSha256`, the digest of
        /// `kats.mlkem1024.kct`.
        public let headerBindingBytesV4: [String: HeaderBinding]
        /// Alice's first v4 frame's nonce.
        public let messageNonceV4: NonceV4
        /// Bob's KEM prekey's signed bytes and Ed25519 signature.
        public let pqspkSigningBytes: KemPrekeyBytes
        /// The bytes Alice's ML-DSA-87 key signs in her `pqkeys` frame.
        public let pqkeysSigningBytes: PqKeysBytes

        /// The initiator's inputs.
        public struct Initiate: Decodable, Sendable {
            /// The initiator's identity X25519 scalar.
            public let ikPriv: String
            /// The ephemeral's private scalar.
            public let ekPriv: String
            /// The responder's identity X25519 key.
            public let peerIkPub: String
            /// The responder's prekey.
            public let peerSpkPub: String
            /// The responder's KEM prekey, by name.
            public let peerKemPrekey: String
            /// Its id.
            public let kpkid: Int
            /// The KEM secret the encapsulation gave.
            public let ssKem: String
        }

        /// The responder's inputs.
        public struct Respond: Decodable, Sendable {
            /// The responder's identity X25519 scalar.
            public let ikPriv: String
            /// The prekey's private scalar.
            public let spkPriv: String
            /// The initiator's identity X25519 key.
            public let peerIkPub: String
            /// The initiator's ephemeral.
            public let peerEkPub: String
            /// The KEM prekey's seed.
            public let kemSeed: String
            /// The ciphertext it decapsulates.
            public let kct: String
        }
    }

    /// A v4 frame's derived nonce.
    public struct NonceV4: Decodable, Sendable {
        /// The epoch's exchange.
        public let dhShared: String
        /// The epoch's first chain key.
        public let chainKey: String
        /// Its message key 0.
        public let mk: String
        /// The v1 header, as text.
        public let aadText: String
        /// The same header's bytes.
        public let aad: String
        /// The name of the binding it carries, in `headerBindingBytesV4`.
        public let headerBinding: String
        /// The header followed by that binding.
        public let boundAad: String
        /// The nonce.
        public let nonce: String
    }

    /// A KEM prekey's signed bytes and its owner's Ed25519 signature.
    public struct KemPrekeyBytes: Decodable, Sendable {
        /// Whose, by name.
        public let owner: String
        /// The prekey, by name.
        public let prekey: String
        /// Its id.
        public let id: Int
        /// The signed bytes.
        public let bytes: String
        /// The signature: verify it, never compare it.
        public let sig: String
    }

    /// The bytes a `pqkeys` frame's ML-DSA-87 signature covers.
    public struct PqKeysBytes: Decodable, Sendable {
        /// The sender's node id.
        public let nodeId: String
        /// The sender's Ed25519 key.
        public let sigPub: String
        /// The sender's X25519 key.
        public let hpkePub: String
        /// The frame's version.
        public let version: Int64
        /// The KEM prekey, by name.
        public let kemPrekey: String
        /// The fixture seed of its seed.
        public let kemSeedSeed: Int
        /// Its 64-byte seed.
        public let kemSeed: String
        /// Its id.
        public let kemId: Int
        /// The length of `bytes`.
        public let length: Int
        /// The signed bytes.
        public let bytes: String
    }

    /// `negative`'s one case that is no frame of the ratchet (`kind: "encapsulationKey"`, revision 20): an encapsulation
    /// key the modulus check refuses, Bob's fully signed `pqkeys` frame carrying it, and a seal toward it.
    public struct EncapsulationKeyCase: Decodable, Sendable {
        /// The prekey it was made from, by name.
        public let prekey: String
        /// What was changed in it.
        public let mutation: String
        /// The key.
        public let ek: String
        /// What FIPS 203 §7.2's modulus check answers: `false`.
        public let modulusCheck: Bool
        /// `REFUSED`.
        public let expect: String
        /// Bob's `pqkeys` frame carrying it.
        public let pqkeys: PqKeysDelivery
        /// A seal toward it.
        public let seal: EncapsulationKeySeal
    }

    /// A `pqkeys` frame delivered to a receiver that holds its sender pinned and in its keep set.
    public struct PqKeysDelivery: Decodable, Sendable {
        /// Who signed it, by name.
        public let sender: String
        /// Its version.
        public let version: Int64?
        /// The receiver's clock.
        public let now: Int64
        /// The drop it takes.
        public let drop: String
        /// The length of its `signed`.
        public let signedBytes: Int
        /// The signed `WireEnvelope`, as hex.
        public let wire: String
    }

    /// A seal toward a refused encapsulation key.
    public struct EncapsulationKeySeal: Decodable, Sendable {
        /// Who seals, by name.
        public let actor: String
        /// To whom, by name.
        public let peer: String
        /// `NO_SEAL`.
        public let expect: String
    }

    /// A session's post-quantum half as a state lists it, present only once a v4 root or init touched the session.
    public struct TranscriptPq: Decodable, Sendable, Equatable {
        /// Whether the root came from a v4 init.
        public let rootIsPq: Bool
        /// Whether the drained previous root did.
        public let prevRootIsPq: Bool
        /// Our own unconfirmed v4 init's KEM prekey id.
        public let initKpkid: Int?
        /// SHA-256 of that init's ciphertext.
        public let initKctSha256: String?
        /// When we last sealed a reset that starts our own undecryptable floor.
        public let lastUnreadableResetAt: Int64

        /// A state's post-quantum half, as a replay holds it.
        public init(rootIsPq: Bool, prevRootIsPq: Bool, initKpkid: Int?, initKctSha256: String?, lastUnreadableResetAt: Int64) {
            self.rootIsPq = rootIsPq
            self.prevRootIsPq = prevRootIsPq
            self.initKpkid = initKpkid
            self.initKctSha256 = initKctSha256
            self.lastUnreadableResetAt = lastUnreadableResetAt
        }
    }
}

extension RatchetVectors.Transcript {
    /// A field of the file's transcript object, by its name there.
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(_ name: String) {
            stringValue = name
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    /// Reads a transcript, or a `negative` case of another `kind`, whose parties, draws and steps are then empty.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        name = try container.decode(String.self, forKey: Key("name"))
        note = try container.decode(String.self, forKey: Key("note"))
        kind = try container.decodeIfPresent(String.self, forKey: Key("kind"))
        let transcript = kind == nil
        parties = transcript ? try container.decode([String: RatchetVectors.TranscriptParty].self, forKey: Key("parties")) : [:]
        draws = transcript ? try container.decode([String: [RatchetVectors.TranscriptDraw]].self, forKey: Key("draws")) : [:]
        steps = transcript ? try container.decode([RatchetVectors.TranscriptStep].self, forKey: Key("steps")) : []
        pipelineReplay = try container.decodeIfPresent(Bool.self, forKey: Key("pipelineReplay"))
        fixtures = try container.decodeIfPresent(RatchetVectors.TranscriptFixtures.self, forKey: Key("fixtures"))
        groupMembers = try container.decodeIfPresent([String].self, forKey: Key("groupMembers"))
        encapsulationKey = kind == "encapsulationKey" ? try RatchetVectors.EncapsulationKeyCase(from: decoder) : nil
    }
}
