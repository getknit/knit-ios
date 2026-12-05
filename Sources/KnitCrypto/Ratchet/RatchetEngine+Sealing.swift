public import KnitWire

extension RatchetEngine {
    /// A sealed frame (`SealResult`, `:120-126`): its header, its carried nonce (`nil` for v3 and v4, whose nonce
    /// derives), its ciphertext and tag, the advanced session, the epoch pair it minted, if any, and the scheme the session
    /// row decided (``DmScheme``). Persist the session and the pair before the frame leaves.
    public struct SealResult: Sendable {
        /// The ratchet header, its `flags` set before the AEAD, which v3 and v4 bind: `FLAG_RESET` while an init rides on a
        /// reset's seal, else 0.
        public let header: RatchetHeader
        /// The layout and envelope version the seal took.
        public let scheme: DmScheme
        /// The 12-byte IV a v2 frame carries, or `nil` for v3 and v4, whose envelope carries an empty one.
        public let nonce: [UInt8]?
        /// The ciphertext followed by its tag.
        public let ct: [UInt8]
        /// The session with its chain advanced.
        public let session: SessionState
        /// The send epoch this seal started, if it started one.
        public let newLocalEpoch: LocalEpoch?
    }

    /// A session just initiated and its first send epoch (`Initiation`, `:206-209`).
    public struct Initiation: Sendable {
        /// The unconfirmed session.
        public let session: SessionState
        /// Its first send epoch, based on the peer's prekey.
        public let epoch: LocalEpoch
    }

    /// One frame's AEAD under `chainKey`'s message key, in `scheme`'s form: v2 under a drawn IV, which it answers; v3 and v4
    /// under the header bound into the AAD and a nonce derived from the key and that AAD, v4's under its own labels with the
    /// init's KEM half bound (the `pqxdh` contract, §6). `nil` for a v4 header without its init's KEM half, unreachable from
    /// ``seal(_:plaintext:aad:peerPrekey:now:forceNewEpoch:resetFlag:)``, which picks v4 only from a row that has one.
    func aead(
        _ body: [UInt8], scheme: DmScheme, header: RatchetHeader, chainKey: [UInt8], aad: [UInt8]
    ) throws(RatchetCryptoError) -> (nonce: [UInt8]?, ct: [UInt8])? {
        let messageKey = RatchetCrypto.messageKey(chainKey)
        switch scheme {
        case .pqInit:
            guard let initial = header.initial, let pq = initial.pq else {
                return nil
            }
            let boundAad = aad + RatchetCrypto.headerBindingBytesV4(header, initial: initial, pq: pq)
            let nonce = RatchetCrypto.messageNonceV4(messageKey: messageKey, aad: boundAad)
            return (nil, try RatchetCrypto.seal(body, key: messageKey, nonce: nonce, aad: boundAad))
        case .compact:
            let boundAad = aad + RatchetCrypto.headerBindingBytes(header)
            let nonce = RatchetCrypto.messageNonce(messageKey: messageKey, aad: boundAad)
            return (nil, try RatchetCrypto.seal(body, key: messageKey, nonce: nonce, aad: boundAad))
        case .named:
            let drawn = iv()
            return (drawn, try RatchetCrypto.seal(body, key: messageKey, nonce: drawn, aad: aad))
        }
    }

    /// The scheme a seal under `session` takes (the `pqxdh` contract, §6, revision 1; `sealsV4`, knit-next `RatchetEngine.kt`):
    /// ``DmScheme/pqInit`` while our own post-quantum init is unconfirmed, whatever the caller offers, since a v4 init is
    /// never sealed any other way; else ``DmScheme/compact`` when the compact layout is offered; else ``DmScheme/named``.
    /// Once confirmed, the session's frames are v2 and v3 exactly as before post-quantum.
    public static func sealScheme(_ session: SessionState, compactOffered: Bool) -> DmScheme {
        if !session.confirmed, pendingPqInit(session) != nil {
            return .pqInit
        }
        return compactOffered ? .compact : .named
    }

    /// The KEM half of our own unconfirmed post-quantum init, rebuilt from the row (`kpkid` and `kct`), or `nil` for a
    /// classical init or none.
    static func pendingPqInit(_ session: SessionState) -> PqInit? {
        guard !session.confirmed, let kpkid = session.pq.kpkid, let kct = session.pq.kct else {
            return nil
        }
        return PqInit(kpkid: kpkid, kct: kct)
    }
}
