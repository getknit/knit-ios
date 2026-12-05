/// `ios-emitted-v1.json`'s post-quantum section (the `pqxdh` contract, "Vectors", revision 21): what a reader needs to check
/// Carol's `pqkeys` frame and her profile with `CAP_PQ`, to open the v4 init she seals to Alice, and to re-seal the v4 init
/// this port's stand-in for Alice sealed to Carol, then open Carol's answer to it. Her frames are in
/// ``EmittedVectors/frames`` beside her others, with no `sealed` block, so no reader of the ratchet section counts them.
///
/// Neither ML-KEM's encapsulation nor ML-DSA's signing can be seeded on iOS. So each v4 init lists its encapsulation as a
/// `kem` draw, the ciphertext and the secret recorded when the file was written, which a reader hands back from its own
/// encapsulation seam; and every signature is verified, never compared. Every private key here is a test key.
public struct EmittedPostQuantum: Codable, Sendable, Equatable {
    /// One ML-KEM-1024 prekey from a fixed seed, its private seed included.
    public struct KemPrekey: Codable, Sendable, Equatable {
        /// Whose it is, by name.
        public let owner: String
        /// Its id, `kpkid`.
        public let id: Int
        /// The fixture seed of `seed`: `fixtureBytes(64, seedSeed)`.
        public let seedSeed: Int
        /// The 64-byte seed `d‖z`, as hex.
        public let seed: String
        /// The encapsulation key it derives, as hex.
        public let ek: String

        /// Makes a KEM prekey entry.
        public init(owner: String, id: Int, seedSeed: Int, seed: String, ek: String) {
            self.owner = owner
            self.id = id
            self.seedSeed = seedSeed
            self.seed = seed
            self.ek = ek
        }
    }

    /// Carol's ML-DSA-87 key, derived from her Ed25519 seed (contract §3).
    public struct IdentityKey: Codable, Sendable, Equatable {
        /// Whose it is, by name.
        public let owner: String
        /// ξ, as hex.
        public let xi: String
        /// The public key, as hex.
        public let publicKey: String

        /// Makes an identity key entry.
        public init(owner: String, xi: String, publicKey: String) {
            self.owner = owner
            self.xi = xi
            self.publicKey = publicKey
        }
    }

    /// One injected value, in the order an engine takes it: `keyPair`, an X25519 private key `fixtureBytes(32, seed)`; or
    /// `kem`, one encapsulation to the key `ekSha256` names, its ciphertext and secret recorded.
    public struct Draw: Codable, Sendable, Equatable {
        /// `keyPair` or `kem`.
        public let kind: String
        /// A key pair's fixture seed.
        public let seed: Int?
        /// SHA-256 of the encapsulation key a `kem` draw encapsulated to.
        public let ekSha256: String?
        /// A `kem` draw's ciphertext, as hex.
        public let kct: String?
        /// A `kem` draw's shared secret, as hex.
        public let secret: String?

        /// A key pair's draw.
        public static func keyPair(_ seed: Int) -> Self {
            Self(kind: "keyPair", seed: seed, ekSha256: nil, kct: nil, secret: nil)
        }

        /// An encapsulation's draw.
        public static func kem(ekSha256: String, kct: String, secret: String) -> Self {
            Self(kind: "kem", seed: nil, ekSha256: ekSha256, kct: kct, secret: secret)
        }

        private init(kind: String, seed: Int?, ekSha256: String?, kct: String?, secret: String?) {
            self.kind = kind
            self.seed = seed
            self.ekSha256 = ekSha256
            self.kct = kct
            self.secret = secret
        }
    }

    /// One DM seal: who sealed what to whom, against which prekeys, from which draws.
    public struct Seal: Codable, Sendable, Equatable {
        /// Who seals it, by name.
        public let sender: String
        /// To whom, by name.
        public let recipient: String
        /// Its frame id.
        public let id: String
        /// Its `sentAt`, and the clock it is sealed at.
        public let sentAt: Int64
        /// What it says.
        public let body: String
        /// The `EncEnvelope`'s `v`: 4 for an init, 3 for an answer.
        public let version: Int
        /// `MessageContent` for v4, `MessageContentV2` for v3.
        public let plaintextSchema: String
        /// Its plaintext, as hex.
        public let plaintext: String
        /// The recipient's signed prekey sealed against, by name in `ratchet.prekeys`.
        public let peerPrekey: String
        /// The recipient's KEM prekey an init encapsulates to, by name in ``kemPrekeys``; `nil` for an answer.
        public let peerKemPrekey: String?
        /// The draws the seal takes, in order: the ephemeral, the encapsulation and the epoch for an init.
        public let draws: [Draw]
        /// The signed frame as hex, for a seal no entry of `frames` carries: the stand-in for Alice's.
        public let wire: String?

        private enum CodingKeys: String, CodingKey {
            case version = "v"
            case sender = "sender"
            case recipient = "recipient"
            case id = "id"
            case sentAt = "sentAt"
            case body = "body"
            case plaintextSchema = "plaintextSchema"
            case plaintext = "plaintext"
            case peerPrekey = "peerPrekey"
            case peerKemPrekey = "peerKemPrekey"
            case draws = "draws"
            case wire = "wire"
        }

        /// Makes a seal entry.
        public init(
            sender: String,
            recipient: String,
            id: String,
            sentAt: Int64,
            body: String,
            version: Int,
            plaintextSchema: String,
            plaintext: String,
            peerPrekey: String,
            peerKemPrekey: String?,
            draws: [Draw],
            wire: String?
        ) {
            self.sender = sender
            self.recipient = recipient
            self.id = id
            self.sentAt = sentAt
            self.body = body
            self.version = version
            self.plaintextSchema = plaintextSchema
            self.plaintext = plaintext
            self.peerPrekey = peerPrekey
            self.peerKemPrekey = peerKemPrekey
            self.draws = draws
            self.wire = wire
        }
    }

    /// One reader's step: `seal` a seal of ``seals`` (and check its signed bytes), or `open` one, its plaintext the seal's.
    public struct Step: Codable, Sendable, Equatable {
        /// What the reader does.
        public let op: String
        /// Who does it, by name.
        public let actor: String
        /// The seal, by name in ``seals``, which is also its frame's name.
        public let frame: String

        /// Makes a step.
        public init(op: String, actor: String, frame: String) {
            self.op = op
            self.actor = actor
            self.frame = frame
        }
    }

    /// How to read this section, for a reader who opens it cold.
    public let about: String
    /// The KEM prekeys by name: Carol's, which her `pqkeys` frame publishes, and Alice's from `ratchet-v1.json`.
    public let kemPrekeys: [String: KemPrekey]
    /// Carol's ML-DSA-87 key.
    public let identityKey: IdentityKey
    /// The `pqkeys` frame's name in `frames`, and its version.
    public let pqKeysFrame: String
    /// The `pqkeys` frame's version, which the profile names as `pqv`.
    public let pqKeysVersion: Int64
    /// The profile's name in `frames`.
    public let profileFrame: String
    /// Every DM seal, by name.
    public let seals: [String: Seal]
    /// Each scenario's steps, in order, each from fresh state.
    public let replay: [String: [Step]]

    /// Makes the section.
    public init(
        about: String,
        kemPrekeys: [String: KemPrekey],
        identityKey: IdentityKey,
        pqKeysFrame: String,
        pqKeysVersion: Int64,
        profileFrame: String,
        seals: [String: Seal],
        replay: [String: [Step]]
    ) {
        self.about = about
        self.kemPrekeys = kemPrekeys
        self.identityKey = identityKey
        self.pqKeysFrame = pqKeysFrame
        self.pqKeysVersion = pqKeysVersion
        self.profileFrame = profileFrame
        self.seals = seals
        self.replay = replay
    }
}
