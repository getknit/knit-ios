import KnitCrypto
import KnitStore
import KnitSync
import KnitWire
import Testing

@testable import KnitMesh

/// The session layer on post-quantum (the `pqxdh` contract, §6, §7 and §10; phase 3a): a seal picks v4 from the row whatever
/// layout is offered, resets and marks go v4 toward a ready peer, the re-root's drained slot keeps its kind, and `pqRoots`
/// counts our mint and the peer's adoption once each.
@Suite struct RatchetSessionsPqTests {
    static let now: Int64 = 1_700_000_000_000
    static let aad = Array("aad".utf8)

    /// One side of a facade pair that keeps a KEM prekey, and is ready toward its peer while ``ready`` holds the peer's.
    final class Side {
        let identity = IdentityKeys.generate()
        let prekey: SignedPrekey
        let kem: KemPrekey
        let store = MemoryRatchetStore()
        let sessions: RatchetSessions
        private let readiness = Readiness()

        final class Readiness {
            var key: RatchetEngine.PeerKemKey?
            /// Whether the peer is locked while not ready: a seal then waits.
            var locked = false
        }

        /// How many decapsulations this side's engine ran.
        let decapsulations = Lock(0)

        init() throws {
            prekey = try SignedPrekey.mint(id: 1, signedBy: identity, createdAt: 0)
            var ring = try PrekeyRing.load(for: identity, from: KeptSecretStore(identity.storedForm))
            kem = try #require(try ring.mintKemPrekeyIfNone(now: 0))
            let box = readiness
            let read: (NodeId, Int64) -> PostQuantumTarget = { _, _ in
                box.key.map { .ready($0) } ?? (box.locked ? .waiting : .classical)
            }
            let counter = decapsulations
            let counting: PostQuantumCrypto.Decapsulate = { kct, seed throws(PostQuantumError) in
                counter.withLock { $0 += 1 }
                return try PostQuantumCrypto.decapsulate(kct, seed: seed)
            }
            let engine = RatchetEngine(decapsulate: counting)
            sessions = RatchetSessions(
                identity: identity, store: store, transactor: MemoryTransactor(stores: [store]), engine: engine, pqTarget: read)
        }

        /// Locked toward the peer, so a seal with no ready key waits; and the facade's lock read for its opens.
        func lock(_ locked: Bool) {
            readiness.locked = locked
            sessions.pqLocked = { _ in locked }
        }

        /// Ready toward `peer`: its KEM prekey as an init encapsulates to it, or not ready with `nil`.
        func ready(toward peer: Side?) {
            readiness.key = peer.map { RatchetEngine.PeerKemKey(id: $0.kem.id, publicKey: $0.kem.publicKey) }
        }

        func peerPrekey(of peer: Side) throws -> PeerPrekey {
            try #require(PeerPrekey(verifying: peer.prekey.info, signedBy: peer.identity.bundle))
        }

        func seal(_ text: String, to peer: Side, now: Int64 = RatchetSessionsPqTests.now, compact: Bool = true) throws -> EncEnvelope {
            let bytes = Array(text.utf8)
            let plaintext = SealPlaintext(named: bytes, compact: compact ? bytes : nil)
            let answer = sessions.sealDm(
                to: peer.identity.bundle, prekey: try peerPrekey(of: peer), plaintext: plaintext, aad: aad, now: now)
            guard case .settled(.sealed(let envelope, rootTag: _)) = answer else {
                Issue.record("expected a sealed DM, got \(answer)")
                throw RatchetSessionSide.Unexpected()
            }
            return envelope
        }

        func reRoot(to peer: Side, now: Int64) throws -> RatchetSessions.ResetSealing {
            let answer = sessions.sealResetDm(
                to: peer.identity.bundle,
                prekey: try peerPrekey(of: peer),
                plaintext: RatchetSessions.pqRootPlaintext,
                aad: aad,
                now: now,
                cause: .pqRoot
            )
            guard case .settled(let sealing) = answer else {
                Issue.record("expected a settled re-root, got \(answer)")
                throw RatchetSessionSide.Unexpected()
            }
            return sealing
        }

        func reset(to peer: Side, now: Int64, cause: RatchetResetPolicy.Cause = .onDemand) throws -> RatchetSessions.ResetSealing {
            let answer = sessions.sealResetDm(
                to: peer.identity.bundle,
                prekey: try peerPrekey(of: peer),
                plaintext: RatchetSessions.resetPlaintext,
                aad: aad,
                now: now,
                cause: cause
            )
            guard case .settled(let sealing) = answer else {
                Issue.record("expected a settled reset, got \(answer)")
                throw RatchetSessionSide.Unexpected()
            }
            return sealing
        }

        func open(_ envelope: EncEnvelope, from peer: Side, now: Int64 = RatchetSessionsPqTests.now) throws -> [UInt8]? {
            plaintext(try answer(envelope, from: peer, now: now))
        }

        /// The facade's answer to `envelope` from `peer`, its init read as answered before when `answeredBefore`.
        func answer(
            _ envelope: EncEnvelope, from peer: Side, now: Int64 = RatchetSessionsPqTests.now, answeredBefore: Bool = false
        ) throws -> RatchetSessions.Answer<RatchetSessions.Opening<Void>> {
            let frame = try #require(RatchetSessions.Frame(envelope: envelope, aad: aad))
            return sessions.open(
                frame,
                from: peer.identity.bundle,
                now: now,
                sentAt: now,
                answeredBefore: { _ in answeredBefore },
                prekeys: { [prekey] in $0 == prekey.id ? prekey : nil },
                kemPrekeys: { [kem] in $0 == kem.id ? kem : nil },
                alongside: { _ in () }
            )
        }

        func session(with peer: Side) -> RatchetEngine.SessionState? {
            sessions.session(of: peer.identity.nodeId)
        }
    }

    @Test func theSealPicksV4WhateverLayoutIsOfferedAndCountsOurMint() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.ready(toward: bob)
        let first = try alice.seal("hello", to: bob)
        #expect(first.version == EncEnvelope.Version.pqInit && first.nonce.isEmpty && first.keys.isEmpty)
        #expect(first.ratchet?.initial?.pq?.kpkid == bob.kem.id)
        #expect(alice.sessions.pqRoots == 1, "our mint counts once its unit commits")
        #expect(try bob.open(first, from: alice) == Array("hello".utf8), "the named layout, not the compact one offered")
        #expect(bob.sessions.pqRoots == 1)
        // A second seal before the answer still rides the init, still v4, and counts nothing more.
        #expect(try alice.seal("again", to: bob).version == EncEnvelope.Version.pqInit)
        #expect(alice.sessions.pqRoots == 1)
        // Bob's answer confirms: v3 from then on, the init's KEM half gone from the row.
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) == Array("ok".utf8))
        #expect(alice.session(with: bob)?.pq == RatchetEngine.PqSession(postQuantum: true))
        #expect(try alice.seal("after", to: bob).version == EncEnvelope.Version.compactRatchet)
        #expect(try alice.seal("named", to: bob, compact: false).version == EncEnvelope.Version.ratchet)
        #expect(alice.sessions.pqRoots == 1 && bob.sessions.pqRoots == 1)
    }

    @Test func notReadyStartsAClassicalSessionAsBefore() throws {
        let (alice, bob) = (try Side(), try Side())
        let first = try alice.seal("hello", to: bob)
        #expect(first.version == EncEnvelope.Version.compactRatchet && first.ratchet?.initial?.pq == nil)
        #expect(try bob.open(first, from: alice) == Array("hello".utf8))
        #expect(alice.sessions.pqRoots == 0 && bob.sessions.pqRoots == 0)
        // Ready later, a session already held is sealed on as it is: its re-root is phase 3b's.
        alice.ready(toward: bob)
        #expect(try alice.seal("still", to: bob).ratchet?.initial?.pq == nil)
    }

    @Test func aResetTowardAReadyPeerIsV4AndFlagged() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.ready(toward: bob)
        let reset = try sealedReset(try alice.reset(to: bob, now: Self.now))
        #expect(reset.reRooted && reset.envelope.version == EncEnvelope.Version.pqInit)
        #expect(reset.envelope.ratchet?.flags == RatchetHeader.resetFlag && reset.envelope.ratchet?.initial?.pq != nil)
        #expect(alice.sessions.pqRoots == 1)
        #expect(try bob.open(reset.envelope, from: alice) == RatchetSessions.resetPlaintext)
    }

    @Test func aMarkUnderOurOwnPendingV4InitIsV4() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.ready(toward: bob)
        _ = try alice.seal("hello", to: bob)
        guard case .sealed(let mark, let plan) = try alice.reset(to: bob, now: Self.now + 1) else {
            Issue.record("the mark goes")
            return
        }
        #expect(plan.action == .mark && plan.decidedBy == .plainInit)
        #expect(mark.version == EncEnvelope.Version.pqInit && mark.ratchet?.flags == RatchetHeader.resetFlag)
        #expect(alice.sessions.pqRoots == 1, "a mark mints nothing")
        #expect(try bob.open(mark, from: alice) == RatchetSessions.resetPlaintext)
    }

    @Test func ourPendingClassicalInitTowardAReadyPeerIsReRootedNeverMarked() throws {
        let (alice, bob) = (try Side(), try Side())
        _ = try alice.seal("hello", to: bob)
        alice.ready(toward: bob)
        guard case .sealed(let reset, let plan) = try alice.reset(to: bob, now: Self.now + 1) else {
            Issue.record("the reset goes")
            return
        }
        #expect(plan == RatchetResetPolicy.Plan(action: .reRoot, decidedBy: .classicalInitTowardReady))
        #expect(reset.version == EncEnvelope.Version.pqInit && reset.ratchet?.flags == RatchetHeader.resetFlag)
        #expect(try bob.open(reset, from: alice) == RatchetSessions.resetPlaintext)
    }

    /// After a restore too (§7, revision 1): the after-wipe reset over our plain classical init toward a ready peer re-roots
    /// with a v4 init, never the marker under that init, which the peer's lock refuses; Android checks it first
    /// (`initLeft`, `RatchetSessions.kt:1315`).
    @Test func anAfterWipeResetOverOurClassicalInitTowardAReadyPeerIsReRootedNeverMarked() throws {
        let (alice, bob) = (try Side(), try Side())
        _ = try alice.seal("hello", to: bob)
        alice.ready(toward: bob)
        guard case .sealed(let reset, let plan) = try alice.reset(to: bob, now: Self.now + 1, cause: .afterWipe) else {
            Issue.record("the reset goes")
            return
        }
        #expect(plan == RatchetResetPolicy.Plan(action: .reRoot, decidedBy: .classicalInitTowardReady))
        #expect(reset.version == EncEnvelope.Version.pqInit && reset.ratchet?.flags == RatchetHeader.resetFlag)
        #expect(try bob.open(reset, from: alice) == RatchetSessions.resetPlaintext)
    }

    /// Not ready toward the peer, the after-wipe reset over the same init is still its marker.
    @Test func anAfterWipeResetOverOurClassicalInitTowardAClassicalPeerMarks() throws {
        let (alice, bob) = (try Side(), try Side())
        _ = try alice.seal("hello", to: bob)
        guard case .sealed(let mark, let plan) = try alice.reset(to: bob, now: Self.now + 1, cause: .afterWipe) else {
            Issue.record("the mark goes")
            return
        }
        #expect(plan == RatchetResetPolicy.Plan(action: .mark, decidedBy: .afterWipe))
        #expect(mark.version == EncEnvelope.Version.ratchet && mark.ratchet?.flags == RatchetHeader.resetFlag)
    }

    /// A re-root over a restore's after-wipe mark on a pending first contact carries `CTL_SESSION_RESET` (§9, revision 37):
    /// the mark is a pending classical reset with no previous root, and the locked peer must re-seal its window since the
    /// backup. Inside the mark's minute the re-root waits (§7, revision 37).
    @Test func aReRootOverAnAfterWipeMarkOnAFirstContactAsksTheReset() throws {
        let (alice, bob) = (try Side(), try Side())
        _ = try alice.seal("hello", to: bob)
        guard case .sealed(_, let marked) = try alice.reset(to: bob, now: Self.now + 1, cause: .afterWipe) else {
            Issue.record("the mark goes")
            return
        }
        #expect(marked.action == .mark && alice.session(with: bob)?.prevRoot == nil)
        alice.ready(toward: bob)
        guard case .declined = try alice.reRoot(to: bob, now: Self.now + 2) else {
            Issue.record("inside the mark's minute the re-root waits")
            return
        }
        let reRoot = try sealedReset(try alice.reRoot(to: bob, now: Self.now + 1 + RatchetResetPolicy.resetReplacementMilliseconds))
        #expect(reRoot.reRooted && reRoot.envelope.version == EncEnvelope.Version.pqInit)
        #expect(try bob.open(reRoot.envelope, from: alice) == RatchetSessions.resetPlaintext, "CTL_SESSION_RESET, not CTL_PQ_ROOT")
    }

    @Test func aReRootKeepsTheDrainedRootsKind() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.ready(toward: bob)
        #expect(try bob.open(try alice.seal("hello", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        // Over a confirmed post-quantum root, a classical re-root (alice no longer ready) drains it: the slot is post-quantum.
        alice.ready(toward: nil)
        let classical = try sealedReset(try alice.reset(to: bob, now: Self.now + 120_000))
        #expect(classical.reRooted && classical.envelope.version == EncEnvelope.Version.ratchet)
        #expect(alice.session(with: bob)?.pq == RatchetEngine.PqSession(postQuantum: false, previousPostQuantum: true))
        // A second re-root over that pending reset keeps the drained slot, and with it the slot's kind.
        alice.ready(toward: bob)
        let again = try sealedReset(try alice.reset(to: bob, now: Self.now + 240_000))
        #expect(again.reRooted && again.envelope.version == EncEnvelope.Version.pqInit)
        let held = try #require(alice.session(with: bob))
        #expect(held.pq.postQuantum && held.pq.previousPostQuantum && held.pq.kct != nil)
    }

    /// A header that does not fit its scheme is refused before any key work, the stale-init check's included (the `pqxdh`
    /// contract, §6): a v3 whose init carries `pq`, against a session draining a live previous root, its `eph` one the
    /// identity's item keeps, is `BAD_HEADER` with no decapsulation. The same init in a v4 envelope does reach the KEM.
    @Test func aBadHeaderIsRefusedBeforeTheStaleInitCheckDecapsulates() throws {
        let (alice, bob) = (try Side(), try Side())
        #expect(try bob.open(try alice.seal("hello", to: bob), from: alice) != nil)
        _ = try sealedReset(try bob.reset(to: alice, now: Self.now + 120_000))
        let held = try #require(bob.session(with: alice))
        #expect(held.prevRoot != nil && held.prevRootExpiresAt > Self.now + 120_001, "a live previous root")
        let pq = PqInit(kpkid: bob.kem.id, kct: [UInt8](repeating: 3, count: PostQuantumCrypto.kemCiphertextByteCount))
        let initial = RatchetInit(eph: RatchetCrypto.generateKeyPair().publicKey, pkid: bob.prekey.id, at: Self.now + 1, pq: pq)
        let header = RatchetHeader(se: 1, ek: RatchetCrypto.generateKeyPair().publicKey, pe: 0, n: 0, initial: initial)
        let v3 = EncEnvelope(
            version: EncEnvelope.Version.compactRatchet, nonce: [], ct: [UInt8](repeating: 1, count: 40), keys: [], ratchet: header)
        let refused = try bob.answer(v3, from: alice, now: Self.now + 120_001, answeredBefore: true)
        guard case .settled(.refused(.badHeader)) = refused else {
            Issue.record("expected BAD_HEADER, got \(refused)")
            return
        }
        #expect(bob.decapsulations.withLock { $0 } == 0, "no key work")
        // The control: as v4, the same init reaches the stale-init check's derivation, which decapsulates.
        var v4 = v3
        v4.version = EncEnvelope.Version.pqInit
        _ = try bob.answer(v4, from: alice, now: Self.now + 120_001, answeredBefore: true)
        #expect(bob.decapsulations.withLock { $0 } > 0)
        #expect(bob.session(with: alice) == held, "nothing moved")
    }
}
