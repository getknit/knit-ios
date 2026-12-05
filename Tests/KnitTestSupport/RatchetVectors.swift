/// knit-next's ratchet known answers, `vectors/ratchet-v1.json` (companion change A9): the ratchet's primitives walked
/// through Alice's first exchange with Bob, and one group epoch of Alice's, which `RatchetVectorTests` checks; signed
/// ratchet profiles with the prekey pins Android's own pipeline made of them, which `RatchetProfileVectorTests` checks;
/// and scripted DM transcripts with each party's state after every step, which `RatchetTranscriptTests` replays at the
/// engine. Every byte string is lowercase hex, and every bundle padded standard base64.
public enum RatchetVectors {
    /// The file's shape. Of its `export` answers, which the file marks non-normative, only the root's is modelled
    /// (ADR 2026-11.adrq): the epoch's export is not in this port (ADR 2026-10.5sk9).
    public struct File: Decodable, Sendable {
        /// Alice, Bob and Carol, from fixed keys.
        public let identities: [String: VectorIdentity]
        /// The known answers.
        public let kats: Kats
        /// The signed ratchet profiles, and the pins they leave.
        public let profiles: Profiles
        /// DM transcripts between Alice and Bob: stage 3a's engine-layer ones, then stage 3b's session and pipeline ones.
        public let dm: [Transcript]
        /// Refusals, each a transcript whose last open is refused, at the engine or above it.
        public let negative: [Transcript]
        /// Carol, the iPhone, in races and first contacts with Alice and with Bob.
        public let carol: [Transcript]
        /// The group form's transcripts, over one group of Alice, Bob and Carol.
        public let group: [GroupTranscript]
        /// The post-quantum DM transcripts (the `pqxdh` contract, "Vectors"): a v4 opening, a re-root, and a re-root over
        /// the initiator's own pending reset, in `dm`'s layout with `transcriptFormat.pq`'s additions.
        public let dmV4: [Transcript]
    }

    /// Ratchet profiles delivered in `sequence` to one fresh receiver, and the pin it holds for the sender after each
    /// (`InboundPipelineTest.theRatchetVectorProfilesPinAsTheFileSays` in knit-next).
    public struct Profiles: Decodable, Sendable {
        /// The capabilities every profile here claims: `0x159`.
        public let capabilities: Int64
        /// The prekeys the profiles carry, from fixed keys.
        public let prekeys: [VectorPrekey]
        /// The signed profiles, by name.
        public let frames: [String: ProfileFrame]
        /// What to deliver, in order, and what the receiver pins after each.
        public let sequence: [ProfileStep]
    }

    /// A prekey from a fixed key: `priv` is `bytes(32, seed)`, and `sig` is its owner's.
    public struct VectorPrekey: Decodable, Sendable {
        /// Its name, as a frame names it.
        public let name: String
        /// Whose prekey, by name in `identities`.
        public let owner: String
        /// Its id.
        public let id: Int
        /// The fixture seed of `priv`.
        public let seed: Int
        /// The private scalar.
        public let priv: String
        /// The public value it derives.
        public let pub: String
        /// The owner's signature over the prekey's signed bytes: verify it, never compare it.
        public let sig: String
        /// When it was minted, in epoch milliseconds.
        public let createdAt: Int64
    }

    /// One signed profile.
    public struct ProfileFrame: Decodable, Sendable {
        /// Who signed it, by name in `identities`.
        public let sender: String
        /// The profile's version.
        public let version: Int64
        /// Its publish stamp, the frame's `sentAt`.
        public let publishedAt: Int64
        /// The prekey it carries, by name in `prekeys`, or `nil` for none.
        public let prekey: String?
        /// Whether that prekey's signature, as the profile carries it, verifies.
        public let prekeySigValid: Bool
        /// The encoded `WireEnvelope`, as hex.
        public let wire: String
    }

    /// One delivery, and the pin it leaves.
    public struct ProfileStep: Decodable, Sendable {
        /// The frame delivered, by name in `frames`.
        public let deliver: String
        /// The sender's pin afterwards.
        public let expect: PinnedPrekey
    }

    /// A sender's prekey pin, as the receiver holds it.
    public struct PinnedPrekey: Decodable, Sendable {
        /// The pinned prekey's id, or `nil` for no pin.
        public let prekeyId: Int?
        /// Its public value, or `nil` for no pin.
        public let prekeyPub: String?
        /// The prekey's watermark: the version of the profile that last set or cleared it.
        public let prekeyProfileAt: Int64
    }

    /// The known answers, one per primitive.
    public struct Kats: Decodable, Sendable {
        /// The fixed X25519 pairs, by name: `bobSpk`, `aliceSpk`, `aliceEph`, `aliceEpoch1` and `bobEpoch1`.
        public let draws: [String: Draw]
        /// Alice's init to Bob, from both sides.
        public let x3dh: X3DH
        /// Alice's first epoch on Bob's prekey, then Bob's on Alice's first epoch.
        public let deriveEpoch: [Epoch]
        /// Four steps of each of those epochs' chains.
        public let chain: [Chain]
        /// The nonce of Alice's first v3 frame.
        public let messageNonce: Nonce
        /// Header bindings, by name: `initFlags0`, `initFlags1`, `noInitFlags0` and `noInitFlags1`.
        public let headerBindingBytes: [String: HeaderBinding]
        /// Alice's and Bob's prekeys' signed bytes and signatures.
        public let spkSigningBytes: [SignedPrekeyBytes]
        /// The tag of the X3DH root.
        public let rootTag: RootTag
        /// One group epoch of Alice's, and its chain.
        public let group: Group
        /// One AES-GCM seal.
        public let aesGcm: AESGCM
        /// The spool's exports, of which this port checks the root's alone (ADR 2026-11.adrq).
        public let export: Export
        /// One ML-KEM-1024 prekey from its seed, and a ciphertext to it (the `pqxdh` contract, "Vectors").
        public let mlkem1024: MLKEM1024
        /// Alice's ML-DSA-87 identity key from her Ed25519 seed, and a signature under it.
        public let mldsa87: MLDSA87
        /// The v4 root over `x3dh`'s exchange and Bob's KEM prekey, the v4 header binding and nonce, and the two signed
        /// byte strings a `pqkeys` frame carries.
        public let pqxdh: PQXDH
    }

    /// The spool's exports, marked non-normative in the file: the root's, which DM scopes derive from, and the epoch's,
    /// reserved for a seal version 2 and left out of this port.
    public struct Export: Decodable, Sendable {
        /// `RatchetCrypto.exportRoot` of the X3DH root.
        public let exportRoot: String
    }

    /// A fixed X25519 pair: `priv` is `bytes(32, seed)`.
    public struct Draw: Decodable, Sendable {
        /// The fixture seed.
        public let seed: Int
        /// The private scalar.
        public let priv: String
        /// The public value it derives.
        public let pub: String
    }

    /// One X3DH bootstrap, from the initiator's side and the responder's.
    public struct X3DH: Decodable, Sendable {
        /// Who initiated, by name.
        public let initiator: String
        /// Who responded, by name.
        public let responder: String
        /// The initiator's inputs.
        public let initiate: Initiate
        /// The responder's inputs.
        public let respond: Respond
        /// The root both derive.
        public let root: String
    }

    /// `x3dhInitiate`'s inputs.
    public struct Initiate: Decodable, Sendable {
        /// The initiator's identity X25519 scalar.
        public let ikPriv: String
        /// The ephemeral's private scalar.
        public let ekPriv: String
        /// The responder's identity X25519 key.
        public let peerIkPub: String
        /// The responder's prekey.
        public let peerSpkPub: String
    }

    /// `x3dhRespond`'s inputs.
    public struct Respond: Decodable, Sendable {
        /// The responder's identity X25519 scalar.
        public let ikPriv: String
        /// The prekey's private scalar.
        public let spkPriv: String
        /// The initiator's identity X25519 key.
        public let peerIkPub: String
        /// The initiator's ephemeral.
        public let peerEkPub: String
    }

    /// One epoch derivation: its exchange, its HKDF info and its output.
    public struct Epoch: Decodable, Sendable {
        /// What the epoch is.
        public let note: String
        /// The session root, HKDF's salt.
        public let sessionRoot: String
        /// The epoch's private scalar.
        public let senderEpochPriv: String
        /// The epoch's public value, the header's `ek`.
        public let senderEpochPub: String
        /// The receiver's key the epoch is based on.
        public let basePub: String
        /// The exchange, HKDF's input key material.
        public let dhShared: String
        /// `i` or `r`.
        public let dir: String
        /// Whether the epoch's sender initiated the session.
        public let senderIsInitiator: Bool
        /// The epoch's number.
        public let se: Int
        /// The base's number.
        public let pe: Int
        /// The whole HKDF info.
        public let info: String
        /// HKDF's 64 bytes.
        public let okm: String
        /// The first half.
        public let chainKey: String
        /// The second half.
        public let export: String
    }

    /// The first steps of one epoch's chain.
    public struct Chain: Decodable, Sendable {
        /// Whose chain, by name.
        public let sender: String
        /// The epoch's number.
        public let epoch: Int
        /// Chain key 0.
        public let ck0: String
        /// Steps 0 to 3.
        public let steps: [Step]
    }

    /// One step of a chain.
    public struct Step: Decodable, Sendable {
        /// The index.
        public let n: Int
        /// Chain key n.
        public let ck: String
        /// Message key n.
        public let mk: String
        /// Chain key n + 1.
        public let nextCk: String
    }

    /// A v3 frame's derived nonce.
    public struct Nonce: Decodable, Sendable {
        /// What the frame is.
        public let note: String
        /// Its message key.
        public let mk: String
        /// Its v1 header, as text.
        public let aadText: String
        /// The same header's bytes.
        public let aad: String
        /// The name of the header binding it carries, in `headerBindingBytes`.
        public let headerBinding: String
        /// The header followed by that binding.
        public let boundAad: String
        /// The nonce.
        public let nonce: String
    }

    /// One header and the bytes that bind it.
    public struct HeaderBinding: Decodable, Sendable {
        /// The epoch's number.
        public let se: Int
        /// The epoch's public value.
        public let ek: String
        /// The base's number.
        public let pe: Int
        /// The chain index.
        public let n: Int
        /// The header's flags.
        public let flags: Int
        /// The init, when one rides.
        public let initial: Init?
        /// The binding.
        public let bytes: String

        private enum CodingKeys: String, CodingKey {
            case se = "se"
            case ek = "ek"
            case pe = "pe"
            case n = "n"
            case flags = "flags"
            case initial = "init"
            case bytes = "bytes"
        }
    }

    /// An init's fields.
    public struct Init: Decodable, Sendable {
        /// The initiator's ephemeral.
        public let eph: String
        /// The prekey's id.
        public let pkid: Int
        /// When the session started, in epoch milliseconds.
        public let at: Int64
        /// A v4 init's post-quantum half, absent on a classical one.
        public let pq: PqInit?
    }

    /// A v4 init's post-quantum half: the KEM prekey's id and its ciphertext, or in `kats.pqxdh` the ciphertext's digest.
    public struct PqInit: Decodable, Sendable {
        /// The KEM prekey id.
        public let kpkid: Int
        /// The ciphertext, where a step lists it.
        public let kct: String?
        /// SHA-256 of the ciphertext, where a known answer lists it in place of the ciphertext.
        public let kctSha256: String?
    }

    /// One prekey's signed bytes, and its owner's signature over them.
    public struct SignedPrekeyBytes: Decodable, Sendable {
        /// Whose prekey, by name.
        public let owner: String
        /// Its id.
        public let id: Int
        /// Its public value.
        public let pub: String
        /// The signed bytes.
        public let bytes: String
        /// Tink's signature: verify it, never compare it.
        public let sig: String
    }

    /// A root's tag.
    public struct RootTag: Decodable, Sendable {
        /// The root.
        public let root: String
        /// The tag's eight bytes.
        public let bytes: String
        /// The same, read as a big-endian signed integer.
        public let int64: Int64
    }

    /// One group epoch of one sender's.
    public struct Group: Decodable, Sendable {
        /// The group's id.
        public let groupId: String
        /// Its founding members, by name.
        public let groupMembers: [String]
        /// The sender's node id.
        public let senderId: String
        /// The sender, by name.
        public let sender: String
        /// The epoch's number.
        public let epoch: Int
        /// The fixture seed of `seed`.
        public let seedSeed: Int
        /// The epoch's seed.
        public let seed: String
        /// The whole HKDF info.
        public let info: String
        /// The first half of the output.
        public let chainKey: String
        /// The second half.
        public let export: String
        /// The first steps of the epoch's chain.
        public let chain: Chain
    }

    /// One AES-GCM seal.
    public struct AESGCM: Decodable, Sendable {
        /// The key.
        public let key: String
        /// The nonce.
        public let iv: String
        /// The associated data.
        public let aad: String
        /// The plaintext.
        public let plaintext: String
        /// The ciphertext followed by its tag.
        public let sealed: String
    }

    /// The file, read once.
    public static let file = VectorFile.read("ratchet-v1.json", as: File.self)
}
