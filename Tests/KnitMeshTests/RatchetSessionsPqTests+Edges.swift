import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// The post-quantum rules' pure edges (the `pqxdh` contract, §7 to §9): what the routing gate calls the DM form, the
/// target an unreadable lock makes, the re-root's own declines, a downgrade's evidence before the pin and over a store
/// that cannot be read, a v4 init opened with no KEM prekey offered, and a pacer reservation given back twice.
extension RatchetSessionsPqTests {
    // MARK: The routing gate

    @Test func onlyV3AndAReadV4AreTheDMFormByRule() {
        let v2 = EncEnvelope(version: EncEnvelope.Version.ratchet, nonce: [], ct: [], keys: [])
        let v3 = EncEnvelope(version: EncEnvelope.Version.compactRatchet, nonce: [], ct: [], keys: [])
        let v4 = EncEnvelope(version: EncEnvelope.Version.pqInit, nonce: [], ct: [], keys: [])
        #expect(RatchetInbound.isDmOnly(v3, postQuantum: .off))
        #expect(!RatchetInbound.isDmOnly(v2, postQuantum: .on), "v2 is the group form too")
        #expect(RatchetInbound.isDmOnly(v4, postQuantum: .on))
        #expect(!RatchetInbound.isDmOnly(v4, postQuantum: .off), "a build that does not read v4 calls it nothing")
    }

    // MARK: Readiness

    /// A lock that could not be read never reads as classical, whatever the row holds.
    @Test func anUnreadableLockMakesTheTargetWaiting() throws {
        let side = try Side()
        let kem = PeerKemPrekey(id: side.kem.id, pub: side.kem.publicKey)
        let row = PeerPostQuantum(capable: true, pqv: 0, identityKey: [1], pinnedAt: Self.now, kem: kem, version: Self.now)
        #expect(PostQuantumReadiness.target(.row(row), lock: nil, mode: .on, now: Self.now) == .waiting)
        #expect(PostQuantumReadiness.target(.absent, lock: nil, mode: .on, now: Self.now) == .waiting)
        #expect(PostQuantumReadiness.target(.row(row), lock: .locked, mode: .on, now: Self.now).kem != nil, "the control")
    }

    // MARK: The re-root's own declines

    /// Inside the minute over our own reset still unanswered, the re-root waits for it, whatever plan qerd made.
    @Test func aReRootInsideTheMinuteOverOurOwnResetIsDeclined() throws {
        let (alice, bob) = (try Side(), try Side())
        #expect(try bob.open(try alice.seal("hello", to: bob), from: alice) != nil)
        #expect(try alice.open(try bob.seal("ok", to: alice), from: bob) != nil)
        _ = try sealedReset(try alice.reset(to: bob, now: Self.now))
        let held = try #require(alice.session(with: bob))
        #expect(RatchetSessions.pendingResetInit(held) != nil, "our reset, unanswered")
        let ready = PostQuantumTarget.ready(RatchetEngine.PeerKemKey(id: bob.kem.id, publicKey: bob.kem.publicKey))
        let plan = RatchetResetPolicy.Plan(action: .reRoot, decidedBy: .noPendingInit)
        let inside = RatchetSessions.resetPlan(plan, cause: .pqRoot, target: ready, held: held, now: Self.now + 1000)
        #expect(inside.action == .decline("our reset is still on its way"))
        let past = Self.now + RatchetResetPolicy.resetReplacementMilliseconds
        #expect(RatchetSessions.resetPlan(plan, cause: .pqRoot, target: ready, held: held, now: past) == plan, "past the minute it goes")
    }

    /// A marker under the session held is never a re-root: the re-root needs a fresh post-quantum init.
    @Test func aMarkerIsNeverAReRoot() throws {
        let (alice, bob) = (try Side(), try Side())
        _ = try alice.seal("hello", to: bob)
        let held = try #require(alice.session(with: bob))
        let ready = PostQuantumTarget.ready(RatchetEngine.PeerKemKey(id: bob.kem.id, publicKey: bob.kem.publicKey))
        let mark = RatchetResetPolicy.Plan(action: .mark, decidedBy: .plainInit)
        let planned = RatchetSessions.resetPlan(mark, cause: .pqRoot, target: ready, held: held, now: Self.now + 1000)
        #expect(planned.action == .decline("a marker is not a re-root"))
        #expect(RatchetSessions.resetPlan(mark, cause: .unreadable, target: ready, held: held, now: Self.now + 1000) == mark)
    }

    // MARK: A downgrade's evidence

    /// Our own classical init pending, a refusal sealed inside its era resets whenever the pin came: the pin-time rule is a
    /// v1 DM's alone (the `pqxdh` contract, §8, revision 37), and `isLiveEvidence` already settles a frame from before the era.
    @Test func aRefusalInsideTheEraOverOurPendingClassicalInitResetsWhateverThePin() throws {
        let (alice, bob) = (try Side(), try Side())
        _ = try alice.seal("hello", to: bob)
        let peer = bob.identity.nodeId
        let later = Self.now + WireProtocol.maxFutureSkewMilliseconds + 1
        #expect(alice.sessions.downgradeEvidence(from: peer, sentAt: Self.now, now: later) == .resets)
        #expect(
            alice.sessions.downgradeEvidence(from: peer, sentAt: Self.now - WireProtocol.maxFutureSkewMilliseconds - 1, now: later)
                == .preEra)
    }

    @Test func aDowngradesEvidenceOverAStoreThatCannotBeReadMovesNothing() {
        let store = RefusingRatchetStore()
        let sessions = RatchetSessions(identity: IdentityKeys.generate(), store: store, transactor: store.transactor)
        let peer = IdentityKeys.generate().nodeId
        store.refuse(.reads)
        #expect(sessions.downgradeEvidence(from: peer, sentAt: Self.now, now: Self.now) == .unreadable)
        store.refuse([])
        #expect(sessions.downgradeEvidence(from: peer, sentAt: Self.now, now: Self.now) == .resets)
    }

    // MARK: Opening

    /// A caller that offers no KEM prekey cannot open a v4 init: nothing establishes.
    @Test func aV4InitOpenedWithNoKemPrekeyOfferedEstablishesNothing() throws {
        let (alice, bob) = (try Side(), try Side())
        alice.ready(toward: bob)
        let first = try alice.seal("hello", to: bob)
        #expect(first.version == EncEnvelope.Version.pqInit)
        let frame = try #require(RatchetSessions.Frame(envelope: first, aad: Self.aad))
        let answer = bob.sessions.open(
            frame,
            from: alice.identity.bundle,
            now: Self.now,
            sentAt: Self.now,
            prekeys: { [prekey = bob.prekey] in $0 == prekey.id ? prekey : nil },
            alongside: { _ in () }
        )
        guard case .settled(.refused) = answer else {
            Issue.record("a v4 init with no KEM prekey fails, got \(answer)")
            return
        }
        #expect(bob.session(with: alice) == nil)
        #expect(try bob.open(first, from: alice) == Array("hello".utf8), "and opens once the prekey is offered")
    }
}

extension PqRootPacerTests {
    /// Giving back a reservation twice, or one never made, changes nothing.
    @Test func aCancelWithNoReservationChangesNothing() {
        var pacer = PqRootPacer()
        let peer = IdentityKeys.generate().nodeId
        pacer.cancel(peer)
        let started = pacer.tryStart(peer, now: 0)
        #expect(started && pacer.inFlightCount == 1)
        pacer.cancel(peer)
        pacer.cancel(peer)
        #expect(pacer.inFlightCount == 0)
    }
}
