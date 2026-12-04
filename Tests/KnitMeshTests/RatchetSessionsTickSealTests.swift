import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// `RatchetSessions.sealTick`, the seal of our own unprompted ctls (the `quiet-ticks` contract §1; knit-ios #66, knit-next
/// #377): under a quiet responder session, one the peer's init began and we have never sealed on, toward a peer the caller's
/// acceptance read refuses, it answers ``RatchetSessions/Sealing/quiet`` with nothing written. Every other session seals as
/// `sealDm` does, and the acceptance read is asked of a quiet session alone. Two real facades, one per side.
@Suite struct RatchetSessionsTickSealTests {
    static let start: Int64 = 100_000_000

    /// `side`'s tick to its peer, recording whether `accepts` was asked and answering `accepted`.
    private func tick(
        _ side: RatchetSessionSide, prekey: PeerPrekey? = nil, accepted: Bool, asked: inout Bool, now: Int64 = start + 10
    ) -> RatchetSessions.Answer<RatchetSessions.Sealing> {
        var wasAsked = false
        let answer = side.sessions.sealTick(
            to: side.peer.identity.bundle, prekey: prekey, plaintext: Array("tick".utf8), aad: RatchetSessionSide.aad, now: now
        ) {
            wasAsked = true
            return accepted
        }
        asked = wasAsked
        return answer
    }

    private func isSealed(_ answer: RatchetSessions.Answer<RatchetSessions.Sealing>) -> Bool {
        guard case .settled(.sealed) = answer else {
            return false
        }
        return true
    }

    /// Alice's first DM opened at Bob: Bob holds her session as its responder and has sealed nothing on it.
    private func quietBob() throws -> (RatchetSessionSide, RatchetSessionSide) {
        let (alice, bob) = try RatchetSessionSide.pair()
        #expect(plaintext(try bob.open(try alice.seal("hello", now: Self.start), now: Self.start + 1)) == Array("hello".utf8))
        let held = try #require(bob.session)
        #expect(!held.weAreInitiator && held.sendEpoch == 0)
        return (alice, bob)
    }

    @Test func aQuietResponderTowardAPeerNotAcceptedRefusesAndWritesNothing() throws {
        let (alice, bob) = try quietBob()
        let before = bob.store.records(of: alice.nodeId)
        var asked = false
        let answer = tick(bob, accepted: false, asked: &asked)
        guard case .settled(.quiet) = answer else {
            Issue.record("expected the quiet refusal, got \(answer)")
            return
        }
        #expect(asked, "the acceptance read decided it")
        #expect(bob.store.records(of: alice.nodeId) == before, "the row's bytes are unchanged")
        // With a prekey to hand, still no seal: the session held decides, never the prekey.
        #expect(tick(bob, prekey: try bob.prekey(), accepted: false, asked: &asked) == .settled(.quiet))
        #expect(bob.store.records(of: alice.nodeId) == before)
    }

    @Test func aQuietResponderTowardAnAcceptedPeerSealsAndEndsItsQuiet() throws {
        let (alice, bob) = try quietBob()
        var asked = false
        let answer = tick(bob, accepted: true, asked: &asked)
        guard case .settled(.sealed(let envelope, rootTag: _)) = answer else {
            Issue.record("expected a seal, got \(answer)")
            return
        }
        #expect(asked)
        #expect(plaintext(try alice.open(envelope, now: Self.start + 11)) == Array("tick".utf8), "Alice opens it")
        #expect(bob.session?.sendEpoch == 1, "the quiet ended")
        // No longer quiet: the next tick seals whatever acceptance says, and acceptance is not even read.
        #expect(isSealed(tick(bob, accepted: false, asked: &asked)) && !asked)
    }

    @Test func ourOwnInitiatedSessionSealsWithoutAskingAcceptance() throws {
        let (alice, _) = try quietBob()
        var asked = false
        #expect(isSealed(tick(alice, accepted: false, asked: &asked)), "the initiator's session is never quiet")
        #expect(!asked)
    }

    @Test func noSessionStartsOneAsInitiatorAsBefore() throws {
        let (alice, _) = try RatchetSessionSide.pair()
        var asked = false
        let answer = tick(alice, prekey: try alice.prekey(), accepted: false, asked: &asked)
        guard case .settled(.sealed(let envelope, rootTag: _)) = answer else {
            Issue.record("expected a seal that starts a session, got \(answer)")
            return
        }
        #expect(!asked, "no session is not quiet")
        #expect(envelope.ratchet?.initial != nil && alice.session?.weAreInitiator == true)
    }
}
