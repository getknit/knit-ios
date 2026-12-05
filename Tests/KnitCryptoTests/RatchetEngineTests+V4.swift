import Foundation
import KnitWire
import Testing

@testable import KnitCrypto

/// Crypto scheme v4 (the `pqxdh` contract, §6 and §8): a post-quantum init on the DM ratchet, its bad headers, the kind
/// rule in a race and a replacement, the v4 loser's remnant, and the row's post-quantum bookkeeping at every era change.
extension RatchetEngineTests {
    /// Two sides that both keep a KEM prekey, `a` sorting first.
    func pqPair() throws -> (RatchetSide, RatchetSide) {
        let (alice, bob) = try RatchetSide.pair()
        try alice.mintKem()
        try bob.mintKem()
        return (alice, bob)
    }

    // MARK: The seal and the open

    @Test func aV4PairConfirmsAndEveryFrameAfterTheConfirmIsV2OrV3() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let pending = try #require(alice.session)
        #expect(pending.pq.postQuantum && pending.pq.kpkid == 1 && pending.pq.kct?.count == PostQuantumCrypto.kemCiphertextByteCount)

        // Offered the compact layout, the seal still picks v4 and the named layout: the row decides, never the caller.
        let first = try alice.seal("pq hello", now: Self.now, v3: true)
        #expect(first.scheme == .pqInit && first.nonce == nil)
        #expect(first.header.initial?.pq == PqInit(kpkid: 1, kct: pending.pq.kct ?? []))
        let opened = try #require(try bob.open(first, now: Self.now).opened)
        #expect(String(bytes: opened.plaintext, encoding: .utf8) == "pq hello")
        #expect(opened.delta.adoptedPqRoot, "the responder counts its pqRoots at the establish")
        #expect(bob.session?.pq == RatchetEngine.PqSession(postQuantum: true))
        #expect(bob.session?.root == alice.session?.root)

        // The responder is confirmed from the start: v3 at once.
        let answer = try bob.seal("answer", now: Self.now, v3: true)
        #expect(answer.scheme == .compact && answer.header.initial == nil)
        #expect(try text(alice.open(answer, now: Self.now)) == "answer")
        let confirmed = try #require(alice.session)
        #expect(confirmed.confirmed && confirmed.initEphPub == nil)
        #expect(confirmed.pq == RatchetEngine.PqSession(postQuantum: true), "the confirm clears kpkid and kct, and keeps the kind")
        #expect(alice.lastDelta?.adoptedPqRoot == false, "the initiator counts at its mint, never at the answer")

        let compact = try alice.seal("after", now: Self.now, v3: true)
        let named = try alice.seal("after, named", now: Self.now)
        #expect(compact.scheme == .compact && named.scheme == .named)
        #expect(try text(bob.open(compact, now: Self.now)) == "after")
        #expect(try text(bob.open(named, now: Self.now)) == "after, named")
    }

    @Test func aV4FrameOpensOnEveryRungAndOutOfOrder() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let first = try alice.seal("one", now: Self.now)
        let skipped = try alice.seal("two", now: Self.now)
        let third = try alice.seal("three", now: Self.now)
        #expect([first, skipped, third].allSatisfy { $0.scheme == .pqInit })
        #expect(try text(bob.open(first, now: Self.now)) == "one")
        #expect(try text(bob.open(third, now: Self.now)) == "three")
        #expect(try text(bob.open(skipped, now: Self.now)) == "two", "a skipped key opens a v4 frame from the key alone")
        #expect(try bob.open(third, now: Self.now).failure == .duplicate)
    }

    @Test func aTamperedKctOrAFlippedResetFlagIsAeadFail() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let frame = try alice.seal("hello", now: Self.now)
        let initial = try #require(frame.header.initial)
        let pq = try #require(initial.pq)

        // ML-KEM's implicit rejection: a corrupt ciphertext of the right length gives a wrong secret, and the AEAD refuses.
        var kct = pq.kct
        kct[7] ^= 0x01
        var tampered = frame
        tampered.header.initial = RatchetInit(eph: initial.eph, pkid: initial.pkid, at: initial.at, pq: PqInit(kpkid: pq.kpkid, kct: kct))
        #expect(try bob.open(tampered, now: Self.now).failure == .aeadFail)

        // `FLAG_RESET` is bound: flipped in flight, the frame fails rather than reaching the session machinery.
        var flagged = frame
        flagged.header.flags = RatchetHeader.resetFlag
        #expect(try bob.open(flagged, now: Self.now).failure == .aeadFail)
        #expect(bob.session == nil, "nothing committed")
        #expect(try text(bob.open(frame, now: Self.now)) == "hello")
    }

    @Test func aResetFlagIsBoundBeforeTheAeadAndRidesOnlyWithAnInit() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let flagged = try alice.seal("reset", now: Self.now, resetFlag: true)
        #expect(flagged.scheme == .pqInit && flagged.header.flags == RatchetHeader.resetFlag)
        var unflagged = flagged
        unflagged.header.flags = 0
        #expect(try bob.open(unflagged, now: Self.now).failure == .aeadFail, "the flag is bound into the v4 AEAD")
        #expect(try text(bob.open(flagged, now: Self.now, resetRequested: true)) == "reset")
        // Confirmed, no init rides, so no flag either.
        _ = try alice.open(bob.seal("ok", now: Self.now), now: Self.now)
        #expect(try alice.seal("mark", now: Self.now, resetFlag: true).header.flags == 0)
    }

    @Test func eachBadHeaderIsRefusedBeforeAnyKeyWork() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let frame = try alice.seal("hello", now: Self.now)
        let initial = try #require(frame.header.initial)
        let pq = try #require(initial.pq)
        func with(_ change: (inout RatchetFrame) -> Void) -> RatchetFrame {
            var copy = frame
            change(&copy)
            return copy
        }
        func pqInit(kpkid: Int = pq.kpkid, kct: [UInt8] = pq.kct) -> RatchetInit {
            RatchetInit(eph: initial.eph, pkid: initial.pkid, at: initial.at, pq: PqInit(kpkid: kpkid, kct: kct))
        }
        let bad: [(String, RatchetFrame)] = [
            (
                "v4 without its init",
                with { frame in
                    frame.header.initial = nil
                    frame.header.pe = 1
                }
            ),
            ("v4 whose init has no pq", with { $0.header.initial = RatchetInit(eph: initial.eph, pkid: initial.pkid, at: initial.at) }),
            ("kct one short", with { $0.header.initial = pqInit(kct: Array(pq.kct.dropLast())) }),
            ("kct one long", with { $0.header.initial = pqInit(kct: pq.kct + [0]) }),
            ("kct empty", with { $0.header.initial = pqInit(kct: []) }),
            ("kpkid 0", with { $0.header.initial = pqInit(kpkid: 0) }),
            ("kpkid -1, 2^32 - 1 as a Kotlin Int reads it", with { $0.header.initial = pqInit(kpkid: -1) }),
            ("v4 carrying a nonce", with { $0.nonce = [UInt8](repeating: 0, count: RatchetCrypto.nonceByteCount) }),
            ("v3 whose init carries pq", with { $0.scheme = .compact }),
            (
                "v2 whose init carries pq",
                with { frame in
                    frame.scheme = .named
                    frame.nonce = [UInt8](repeating: 0, count: RatchetCrypto.nonceByteCount)
                }
            ),
        ]
        bob.kemResolvable = false
        for (name, refused) in bad {
            // With the KEM prekey unresolvable, anything that reached the key work would be `EPOCH_GONE`, not a bad header.
            #expect(try bob.open(refused, now: Self.now).failure == .badHeader, "\(name)")
        }
        #expect(bob.session == nil)
    }

    @Test func anUnknownOrRotatedOutKpkidTakesTheMissingPrekeyPath() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let frame = try alice.seal("hello", now: Self.now)
        let initial = try #require(frame.header.initial)
        let pq = try #require(initial.pq)
        // `negative.unknownKpkid`: the responder's newest + 1, in range and never held.
        var unknown = frame
        unknown.header.initial = RatchetInit(eph: initial.eph, pkid: initial.pkid, at: initial.at, pq: PqInit(kpkid: 2, kct: pq.kct))
        #expect(try bob.open(unknown, now: Self.now).failure == .epochGone)
        bob.kemResolvable = false
        #expect(try bob.open(frame, now: Self.now).failure == .epochGone, "a KEM prekey rotated out is a missing prekey")
        bob.kemResolvable = true
        #expect(try text(bob.open(frame, now: Self.now)) == "hello")
    }

    @Test func aMissedRotationStillOpensUnderTheOlderKpkid() throws {
        let (alice, bob) = try pqPair()
        let stale = try #require(alice.peerKem)
        try bob.mintKem(id: 2)
        #expect(bob.kem(named: 1) != nil, "the ring keeps the last five")
        // Alice missed bob's rotation and initiates on `kpkid` 1.
        let initiation = try alice.engine.initiate(
            peerId: bob.nodeId,
            identity: alice.identity,
            peerIdentity: bob.identity.bundle,
            peerPrekey: alice.peerPrekey,
            peerKem: stale,
            now: Self.now
        )
        alice.rows.commitSend(initiation.session, newLocalEpoch: initiation.epoch)
        let frame = try alice.seal("old key", now: Self.now)
        #expect(frame.header.initial?.pq?.kpkid == 1)
        #expect(try text(bob.open(frame, now: Self.now)) == "old key")
    }

    @Test func aDecapsulationThatGivesNothingIsTheCatchAllNeverAeadFail() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let frame = try alice.seal("hello", now: Self.now)
        let held = try #require(bob.kem)
        // A seed the library refuses: the respond throws, which the session layer refuses with nothing counted.
        let broken = KemPrekey(
            id: held.id, seed: [1, 2, 3], publicKey: held.publicKey, signature: held.signature, createdAt: held.createdAt)
        let header = frame.header
        let context = RatchetEngine.OpenContext(
            selfNodeId: bob.nodeId,
            peerId: alice.nodeId,
            session: nil,
            recvEpochs: [],
            skippedKeys: [],
            ownBasePrivateKey: nil,
            identity: bob.identity,
            peerIdentity: alice.identity.bundle,
            prekeyForInit: bob.prekey,
            kemPrekeyForInit: broken
        )
        #expect(throws: RatchetCryptoError.postQuantum(.invalidKey)) {
            try bob.engine.open(context, header: header, scheme: .pqInit, nonce: nil, ct: frame.ct, aad: RatchetSide.aad, now: Self.now)
        }
    }

    @Test func anAnchoredV4InitOutlivesItsKemPrekey() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        #expect(try text(bob.open(alice.seal("one", now: Self.now), now: Self.now)) == "one")
        bob.kemResolvable = false
        // A new epoch of the still-unconfirmed init, based on the prekey (`pe = 0`): the anchor reads it under the root held,
        // and the fresh derivation needs the X25519 prekey alone.
        let later = try alice.seal("two", now: Self.now + 1, force: true)
        #expect(later.header.pe == 0 && later.header.se == 2 && later.scheme == .pqInit)
        #expect(try text(bob.open(later, now: Self.now + 1)) == "two")
    }
}
