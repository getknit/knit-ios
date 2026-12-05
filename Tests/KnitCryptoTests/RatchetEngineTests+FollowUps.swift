import KnitWire
import Testing

@testable import KnitCrypto

/// A locked peer's unflagged classical follow-up, read read-only at each of the three refusal sites (the `pqxdh` contract,
/// §8, revisions 22, 25 and 26, F4): the race branch, the replacement, stale or not, and the start replay. It never moves
/// the session, its re-serve reads `DUPLICATE`, the flagged opener is still refused, and the race remnant stays its own,
/// ungated rule.
extension RatchetEngineTests {
    /// Bob holds a confirmed post-quantum session alice started, as its responder: anchored on her init, so no race remnant
    /// rule reaches what follows, only the follow-up read.
    private func confirmedPq() throws -> (RatchetSide, RatchetSide) {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        #expect(try text(bob.open(alice.seal("pq", now: Self.now), now: Self.now)) == "pq")
        #expect(bob.session?.confirmed == true && bob.session?.pq.postQuantum == true && bob.session?.weAreInitiator == false)
        return (alice, bob)
    }

    @Test func aLockedPeersNewerClassicalFollowUpIsReadReadOnlyAtTheReplacement() throws {
        let (alice, bob) = try confirmedPq()
        bob.peerLocked = true
        let held = try #require(bob.session)
        alice.wipe()
        try alice.initiate(now: Self.now + 600_000)
        let followUp = try alice.seal("follow-up", now: Self.now + 600_000)
        let opened = try #require(try bob.open(followUp, now: Self.now + 600_000).opened)
        #expect(opened.plaintext == Array("follow-up".utf8) && opened.delta.readClassicalRemnant)
        #expect(bob.session == held, "never adopted, anchored or confirmed")
        #expect(try bob.open(followUp, now: Self.now + 600_001).failure == .duplicate, "a re-serve is benign")
    }

    /// Older than the session held, it is read as well: the read sits before the staleness check.
    @Test func aStaleClassicalFollowUpIsReadToo() throws {
        let (alice, bob) = try confirmedPq()
        bob.peerLocked = true
        let held = try #require(bob.session)
        alice.wipe()
        try alice.initiate(now: Self.now - 600_000)
        let opened = try #require(try bob.open(alice.seal("stale", now: Self.now - 600_000), now: Self.now + 10).opened)
        #expect(opened.delta.readClassicalRemnant && bob.session == held)
    }

    @Test func aFollowUpAtTheStartReplayIsReadReadOnly() throws {
        let (alice, bob) = try confirmedPq()
        bob.peerLocked = true
        let held = try #require(bob.session)
        alice.wipe()
        try alice.initiate(now: Self.now + 600_000)
        let replayed = try bob.open(alice.seal("replayed", now: Self.now + 600_000), now: Self.now + 600_000, allowEraChange: false)
        #expect(try text(replayed) == "replayed")
        #expect(bob.session == held)
    }

    /// The flagged opener is adopted or refused, never read: it stays `DOWNGRADE_REFUSED`.
    @Test func theFlaggedOpenerIsStillRefused() throws {
        let (alice, bob) = try confirmedPq()
        bob.peerLocked = true
        let reset = try alice.reset(now: Self.now + 600_000)
        #expect(try bob.open(reset, now: Self.now + 600_000, resetRequested: true).failure == .downgradeRefused)
    }

    /// An unlocked peer's classical init gets no such read: the kind rule refuses it, as before.
    @Test func anUnlockedPeersClassicalInitGetsNoFollowUpRead() throws {
        let (alice, bob) = try confirmedPq()
        alice.wipe()
        try alice.initiate(now: Self.now + 600_000)
        let outcome = try bob.open(alice.seal("unlocked", now: Self.now + 600_000), now: Self.now + 600_000)
        #expect(outcome.opened == nil, "refused, as DUPLICATE or DOWNGRADE_REFUSED")
    }

    /// The race remnant is its own rule, gated on no lock (revision 13, restated by revision 26): an unlocked peer's late
    /// classical opener, after our post-quantum init won by kind and its answers confirmed us, still opens read-only.
    @Test func anUnlockedPeersLateClassicalOpenerAfterOurPqInitWonByKindOpensReadOnly() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        let opener = try alice.seal("late opener", now: Self.now)
        try bob.initiate(now: Self.now, pq: true)
        #expect(try text(alice.open(bob.seal("pq", now: Self.now), now: Self.now)) == "pq", "alice adopts bob's init by kind")
        #expect(try text(bob.open(alice.seal("answer", now: Self.now + 1), now: Self.now + 1)) == "answer")
        let held = try #require(bob.session)
        #expect(held.confirmed && held.weAreInitiator && held.peerInitEphPub == nil && !bob.peerLocked)
        let opened = try #require(try bob.open(opener, now: Self.now + 2).opened)
        // Read as a classical remnant, which the caller's lock gate keeps from owing a reset to an unlocked peer.
        #expect(opened.plaintext == Array("late opener".utf8) && opened.delta.readClassicalRemnant)
        #expect(bob.session == held)
    }
}
