import KnitWire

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

extension RatchetEngine {
    /// A peer's ML-KEM-1024 prekey as a v4 init encapsulates to it (the `pqxdh` contract, §6 and §7): its id `kpkid`, a space
    /// of its own, and the encapsulation key from the peer's verified `pqkeys` frame. The session layer hands one to
    /// ``RatchetEngine/initiate(peerId:identity:peerIdentity:peerPrekey:peerKem:now:)`` only while this phone is ready toward
    /// the peer. Its description names the id alone.
    public struct PeerKemKey: Sendable, Equatable, CustomStringConvertible {
        /// The prekey's id, `kpkid`.
        public let id: Int
        /// The encapsulation key, 1,568 bytes.
        public let publicKey: [UInt8]

        /// A peer's KEM prekey.
        public init(id: Int, publicKey: [UInt8]) {
            self.id = id
            self.publicKey = publicKey
        }

        /// The id alone.
        public var description: String { "PeerKemKey(\(id))" }
    }

    /// What answers an init as its responder: our X25519 prekey its `pkid` names and, for a v4 init, our KEM prekey its
    /// `kpkid` names. Built only when every half the init needs is held (``OpenContext/responderKeys(for:)``), so an unknown
    /// `kpkid` takes the missing-prekey path, as an unknown `pkid` does (contract §6).
    struct ResponderKeys {
        let prekey: SignedPrekey
        let kem: KemPrekey?
    }
}

extension RatchetEngine.OpenContext {
    /// What answers `initial` as its responder, or `nil` when a half it needs is not held: our X25519 prekey its `pkid`
    /// names, and for a v4 init our KEM prekey its `kpkid` names, the one they name and no other. Every derivation of an
    /// init's root reads its keys here, so an unknown or rotated-out `kpkid` takes the missing-prekey path, `EPOCH_GONE`,
    /// as an unknown `pkid` does (the `pqxdh` contract, §6; `RatchetEngine.kt:672-676`).
    func responderKeys(for initial: RatchetInit) -> RatchetEngine.ResponderKeys? {
        guard let prekey = prekeyForInit else {
            return nil
        }
        guard let pq = initial.pq else {
            return RatchetEngine.ResponderKeys(prekey: prekey, kem: nil)
        }
        guard let kem = kemPrekeyForInit, kem.id == pq.kpkid else {
            return nil
        }
        return RatchetEngine.ResponderKeys(prekey: prekey, kem: kem)
    }
}
