import KnitCrypto
import KnitMesh

// The two forms before post-quantum, for the tests written against them: a plaintext offered in one layout, compact when
// `v3`, and an open that reads v3 from a missing nonce. The engine and the facade pick the scheme from the session row
// (the `pqxdh` contract, §6), so a session whose post-quantum init is pending still seals v4 through these.

extension RatchetSessions {
    /// ``sealDm(to:prekey:plaintext:aad:now:confirmedOnly:)`` with `plaintext` offered compact when `v3`.
    func sealDm(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        v3: Bool = false,
        confirmedOnly: Bool = false
    ) -> Answer<Sealing> {
        sealDm(to: peer, prekey: prekey, plaintext: offered(plaintext, v3: v3), aad: aad, now: now, confirmedOnly: confirmedOnly)
    }

    /// ``sealAnswer(to:prekey:plaintext:aad:now:ridesOwnFirstContact:)`` with `plaintext` offered compact when `v3`.
    func sealAnswer(
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        v3: Bool = false,
        ridesOwnFirstContact: Bool = false
    ) -> Answer<Sealing> {
        sealAnswer(
            to: peer,
            prekey: prekey,
            plaintext: offered(plaintext, v3: v3),
            aad: aad,
            now: now,
            ridesOwnFirstContact: ridesOwnFirstContact
        )
    }

    /// ``sealTick(to:prekey:plaintext:aad:now:accepts:)`` with `plaintext` offered compact when `v3`.
    func sealTick( // swiftlint:disable:this function_parameter_count - the facade's own seal, with `v3` for its plaintext
        to peer: PublicKeyBundle,
        prekey: PeerPrekey?,
        plaintext: [UInt8],
        aad: [UInt8],
        now: Int64,
        v3: Bool = false,
        accepts: () -> Bool
    ) -> Answer<Sealing> {
        sealTick(to: peer, prekey: prekey, plaintext: offered(plaintext, v3: v3), aad: aad, now: now, accepts: accepts)
    }

    private func offered(_ plaintext: [UInt8], v3: Bool) -> SealPlaintext {
        SealPlaintext(named: plaintext, compact: v3 ? plaintext : nil)
    }
}
