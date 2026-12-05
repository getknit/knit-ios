extension RatchetVectors {
    /// The actor's ratchet state for one peer after a step: secrets as SHA-256 hex, root tags as 16 hex digits, skipped
    /// keys as contiguous index runs.
    public struct TranscriptState: Decodable, Sendable {
        /// Whose state, by party name.
        public let of: String
        /// For which peer, by party name.
        public let peer: String
        /// The session, or `nil` for none.
        public let session: TranscriptSession?
        /// The receive chains, by epoch then root tag.
        public let recvEpochs: [TranscriptRecvEpoch]
        /// How many skipped keys are stored.
        public let skippedKeyCount: Int
        /// The skipped keys, as runs per epoch and root tag.
        public let skippedKeys: [TranscriptSkippedRun]
        /// Our own epochs, the most recently minted first.
        public let localEpochs: [TranscriptLocalEpoch]
    }

    /// A session as a state lists it. Its `sendEpochExportSha256` is not read: the spool's epoch export is not in this
    /// port (ADR 2026-10.5sk9), and the engine keeps no export half.
    public struct TranscriptSession: Decodable, Sendable {
        /// SHA-256 of the root.
        public let rootSha256: String
        /// Whether the session is confirmed.
        public let confirmed: Bool
        /// Whether we initiated it.
        public let weAreInitiator: Bool
        /// When it was established.
        public let establishedAt: Int64
        /// Our pending init's ephemeral.
        public let initEphPub: String?
        /// The peer prekey our init names.
        public let initPkid: Int
        /// The peer init we last resolved.
        public let peerInitEphPub: String?
        /// The peer epoch we DH against.
        public let peerBasePub: String?
        /// Its number.
        public let peerBaseEpoch: Int
        /// Our send epoch.
        public let sendEpoch: Int
        /// Its key.
        public let sendEpochPub: String?
        /// SHA-256 of the next chain key.
        public let sendChainKeySha256: String?
        /// Frames sealed in it.
        public let sendCount: Int
        /// When it started.
        public let sendEpochStartedAt: Int64
        /// The peer epoch it is based on.
        public let sendEpochBaseEpoch: Int
        /// The highest of our epochs the peer sealed against.
        public let highestPeAcked: Int
        /// SHA-256 of the root being drained.
        public let prevRootSha256: String?
        /// Our role under it.
        public let prevRootWeAreInitiator: Bool
        /// When it stops draining.
        public let prevRootExpiresAt: Int64
        /// When we last sealed a reset.
        public let lastResetSentAt: Int64
        /// The post-quantum half, only once a v4 root or init touched the session.
        public let pq: TranscriptPq?
    }

    /// One receive chain as a state lists it.
    public struct TranscriptRecvEpoch: Decodable, Sendable {
        /// The peer's epoch.
        public let epoch: Int
        /// The tag of the root that derived it, as 16 hex digits.
        public let rootTag: String
        /// Its next index.
        public let next: Int
        /// SHA-256 of its chain key.
        public let chainKeySha256: String
        /// When it last opened a frame.
        public let lastUsedAt: Int64
    }

    /// A run of skipped keys: one epoch, one root, contiguous indices.
    public struct TranscriptSkippedRun: Decodable, Sendable {
        /// The peer's epoch.
        public let epoch: Int
        /// The tag of the root that derived them.
        public let rootTag: String
        /// The first index.
        public let fromIdx: Int
        /// The last index.
        public let toIdx: Int
    }

    /// One of our epochs as a state lists it.
    public struct TranscriptLocalEpoch: Decodable, Sendable {
        /// Its number.
        public let epoch: Int
        /// When it was minted.
        public let createdAt: Int64
        /// Its public key.
        public let pub: String
    }
}
