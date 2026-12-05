extension KeyedVectors {
    /// `keyed-v1.json`'s post-quantum entries (the `pqxdh` contract, "Vectors", revisions 8 and 20), read as a view of their
    /// own over the same file: Alice's `pqkeys` frame and her profile with `CAP_PQ`, and the `pqkeys` frames of hers a
    /// receiver that holds her pinned and in its keep set refuses, and those it pins.
    public struct PostQuantum: Decodable, Sendable {
        /// The two frames.
        public let frames: Frames
        /// What the receiver refuses, by name, each with its drop.
        public let pqkeysRejects: [String: PqKeysCase]
        /// What the receiver pins, by name.
        public let pqkeysAccepts: [String: PqKeysCase]
    }

    /// Alice's post-quantum frames.
    public struct Frames: Decodable, Sendable {
        /// Her `pqkeys` frame.
        public let alicePqKeys: PqKeysFrame
        /// Her profile with `CAP_PQ` and `pqv`.
        public let aliceProfilePq: PqProfileFrame
    }

    /// Alice's `pqkeys` frame: version, KEM prekey 1 from its fixed seed, and her ML-DSA-87 key.
    public struct PqKeysFrame: Decodable, Sendable {
        /// Who signed it, by name.
        public let sender: String
        /// Its version, the frame's `sentAt` too.
        public let version: Int64
        /// The KEM prekey, by name.
        public let kemPrekey: String
        /// Its id.
        public let kemId: Int
        /// Its 64-byte seed.
        public let kemSeed: String
        /// The ML-DSA-87 public key, 2,592 bytes.
        public let idkPub: String
        /// The length of `signed`.
        public let signedBytes: Int
        /// `MAX_PQKEYS_SIGNED_BYTES`.
        public let maxSignedBytes: Int
        /// The signed `WireEnvelope`, as hex.
        public let wire: String
    }

    /// Alice's profile naming her `pqkeys` version beside `CAP_PQ`.
    public struct PqProfileFrame: Decodable, Sendable {
        /// Who signed it, by name.
        public let sender: String
        /// The capabilities it claims.
        public let capabilities: Int64
        /// The `pqkeys` version it names.
        public let pqv: Int64
        /// The signed `WireEnvelope`, as hex.
        public let wire: String
    }

    /// One `pqkeys` frame of Alice's delivered to a receiver at a fixed clock, after `after` pinned when it names a frame.
    public struct PqKeysCase: Decodable, Sendable {
        /// What it shows.
        public let note: String
        /// Who signed it, by name.
        public let sender: String
        /// The frame pinned first, by name in `frames`, or `nil`.
        public let after: String?
        /// Whether the pinned frame and its KEM prekey were evicted since, the pin and its version staying.
        public let prekeyEvicted: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means false
        /// The receiver's clock as the frame arrives.
        public let now: Int64
        /// A reject's drop.
        public let drop: String?
        /// An accept's outcome, `PINNED`.
        public let expect: String?
        /// Whether `InboundPipelineTest` replays it: `true` for every one.
        public let pipelineReplay: Bool
        /// The length of its `signed`.
        public let signedBytes: Int
        /// The signed `WireEnvelope`, as hex.
        public let wire: String
    }

    /// The post-quantum view, read once.
    public static let postQuantum = VectorFile.read("keyed-v1.json", as: PostQuantum.self)
}
