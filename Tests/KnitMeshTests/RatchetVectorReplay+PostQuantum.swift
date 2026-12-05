import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// What the post-quantum transcripts (`transcriptFormat.pq`, the `pqxdh` contract, "Vectors") add to a replay's engine: the
/// KEM prekey a party holds, minted at start from its fixed seed, and the peer it is ready toward, its `pqkeys` pinned.
extension RatchetVectorReplay {
    /// The fixed seed `d‖z` of the KEM prekey `name` (`transcriptFormat.pq`): `bobKem1`'s in `kats.mlkem1024`, `aliceKem1`'s in
    /// `kats.pqxdh.pqkeysSigningBytes`.
    static func kemSeed(_ name: String) throws -> [UInt8] {
        let kats = file.kats
        let seeds = [
            kats.mlkem1024.prekey: kats.mlkem1024.seed, kats.pqxdh.pqkeysSigningBytes.kemPrekey: kats.pqxdh.pqkeysSigningBytes.kemSeed,
        ]
        return try bytes(try #require(seeds[name], "a KEM prekey the file seeds: \(name)"))
    }

    /// The ring a party's engine starts from: its X25519 prekey from `prekey`, and with `kemSeed` its KEM prekey `kpkid` 1
    /// from that seed, which the start's rotation mints beside the X25519 one with post-quantum on. Only that one: any KEM
    /// prekey the engine mints after it is the system's, so no other `kpkid` holds the same key.
    static func ring(for keys: IdentityKeys, prekey: RatchetCrypto.KeyPair, kemSeed: [UInt8]?) throws -> PrekeyRing {
        let seeds = Lock(kemSeed.map { [$0] } ?? [])
        return try PrekeyRing.load(
            for: keys,
            from: KeptSecretStore(keys.storedForm),
            keyPair: { prekey },
            kemSeed: { seeds.withLock { $0.popLast() } ?? PostQuantumCrypto.newKemSeed() }
        )
    }

    /// Makes `fixture` ready toward `peer`: its ML-DSA key and the KEM prekey `kemPrekey` names pinned at `now`, as its
    /// verified `pqkeys` frame leaves them, a version no older than now.
    static func makeReady(_ fixture: EngineFixture, toward peer: IdentityKeys, kemPrekey: String, at now: Int64) throws {
        let kem = try PostQuantumCrypto.kemPublicKey(seed: try kemSeed(kemPrekey))
        let outcome = fixture.stores.peers.pinPostQuantum(
            peer.nodeId,
            identityKey: try PostQuantumIdentity(of: peer).publicKey,
            kem: PeerKemPrekey(id: 1, pub: kem),
            version: now,
            at: now
        )
        #expect(outcome == .firstPin, "ready toward \(peer.nodeId)")
    }
}

extension StoredStateDigest {
    /// A row's post-quantum half as the file lists it, once a v4 root or init touched the session (`transcriptFormat.pq`),
    /// and nothing before.
    static func pq(_ held: RatchetSessionRecord) -> [String] {
        let touched = held.postQuantum || held.previousPostQuantum || held.kpkid != nil || held.kct != nil
        return touched
            ? pq(
                RatchetVectors.TranscriptPq(
                    rootIsPq: held.postQuantum,
                    prevRootIsPq: held.previousPostQuantum,
                    initKpkid: held.kpkid,
                    initKctSha256: held.kct.map { BlobHash(of: $0).string },
                    lastUnreadableResetAt: held.lastUnreadableResetAt
                )
            ) : []
    }

    static func pq(_ stated: RatchetVectors.TranscriptPq?) -> [String] {
        stated.map { pq in
            [
                "pq", "\(pq.rootIsPq)", "\(pq.prevRootIsPq)", pq.initKpkid.map { "\($0)" } ?? "-", pq.initKctSha256 ?? "-",
                "\(pq.lastUnreadableResetAt)",
            ]
        } ?? []
    }
}
