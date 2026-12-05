extension RatchetEngine {
    /// What a session's row holds of its post-quantum root (the `pqxdh` contract, §6; schema `v33-post-quantum`): whether
    /// ``SessionState/root`` and ``SessionState/prevRoot`` came from a v4 init, and, while our own v4 init is unconfirmed,
    /// the KEM prekey it names and its ciphertext, from which every seal rebuilds the init. Never the shared secret. Phase 2
    /// carries it as stored, so a write never resets it; phase 3 seals and opens with it. Not in the ratchet vectors' state
    /// digest.
    public struct PqSession: Sendable, Equatable {
        /// Whether the session's root came from a post-quantum init.
        public var postQuantum: Bool
        /// Whether the kept previous root did.
        public var previousPostQuantum: Bool
        /// The KEM prekey id, `kpkid`, our own unconfirmed post-quantum init names.
        public var kpkid: Int?
        /// That init's KEM ciphertext, 1,568 bytes.
        public var kct: [UInt8]?

        /// A classical session's: nothing post-quantum.
        public init(postQuantum: Bool = false, previousPostQuantum: Bool = false, kpkid: Int? = nil, kct: [UInt8]? = nil) {
            self.postQuantum = postQuantum
            self.previousPostQuantum = previousPostQuantum
            self.kpkid = kpkid
            self.kct = kct
        }
    }
}
