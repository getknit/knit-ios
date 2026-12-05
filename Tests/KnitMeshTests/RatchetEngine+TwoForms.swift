import KnitCrypto
import KnitWire

// The two forms before post-quantum, for the tests written against them: a plaintext offered in one layout, compact when
// `v3`, and an open that reads v3 from a missing nonce. The engine and the facade pick the scheme from the session row
// (the `pqxdh` contract, §6), so a session whose post-quantum init is pending still seals v4 through these.

extension RatchetEngine {
    /// ``seal(_:plaintext:aad:peerPrekey:now:forceNewEpoch:resetFlag:)`` with `plaintext` offered compact when `v3`.
    func seal(
        _ state: SessionState,
        plaintext: [UInt8],
        aad: [UInt8],
        peerPrekey: PeerPrekey?,
        now: Int64,
        forceNewEpoch: Bool = false,
        v3: Bool = false
    ) throws(RatchetCryptoError) -> SealResult? {
        try seal(
            state,
            plaintext: SealPlaintext(named: plaintext, compact: v3 ? plaintext : nil),
            aad: aad,
            peerPrekey: peerPrekey,
            now: now,
            forceNewEpoch: forceNewEpoch
        )
    }

    /// ``open(_:header:scheme:nonce:ct:aad:now:)`` reading v2 from a carried nonce and v3 from none.
    func open( // swiftlint:disable:this function_parameter_count - the engine's own open, its scheme read off the nonce
        _ context: OpenContext, header: RatchetHeader, nonce: [UInt8]?, ct: [UInt8], aad: [UInt8], now: Int64
    ) throws(RatchetCryptoError) -> OpenOutcome {
        try open(context, header: header, scheme: nonce == nil ? .compact : .named, nonce: nonce, ct: ct, aad: aad, now: now)
    }
}
