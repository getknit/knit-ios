import Foundation
import KnitWire
import Testing

@testable import KnitCrypto

/// The downgrade lock in the engine (the `pqxdh` contract, §8, revisions 1, 10, 11 and 13): a locked peer's classical init
/// never establishes, races or replaces a session, past the anchor, the held roots and the staleness check; an init that
/// derives our draining `prevRoot` is exempt; and the race marks what our abandoned init owes our sent DMs.
extension RatchetEngineTests {
    @Test func aLockedPeersClassicalInitEstablishesNothingAndAPostQuantumOneDoes() throws {
        let (alice, bob) = try pqPair()
        bob.peerLocked = true
        try alice.initiate(now: Self.now)
        let classical = try alice.seal("classical", now: Self.now)
        #expect(try bob.open(classical, now: Self.now).failure == .downgradeRefused)
        #expect(bob.session == nil)
        try alice.initiate(now: Self.now + 1, pq: true)
        #expect(try text(bob.open(alice.seal("pq", now: Self.now + 1), now: Self.now + 1)) == "pq")
    }

    @Test func aLockedPeersClassicalInitNeverRacesOurOwn() throws {
        let (alice, bob) = try pqPair()
        try bob.initiate(now: Self.now, pq: true)
        let ours = try #require(bob.session)
        bob.peerLocked = true
        try alice.initiate(now: Self.now)
        // Alice sorts first, and her init is classical: the lock refuses it before any race, and bob's own init stays. Its
        // frame is read read-only, as a refused reset's follow-up is (the `pqxdh` contract, §8, F4), and moves nothing.
        let opened = try #require(try bob.open(alice.seal("classical", now: Self.now), now: Self.now).opened)
        #expect(opened.delta.readClassicalRemnant && opened.plaintext == Array("classical".utf8))
        #expect(bob.session == ours)
    }

    @Test func aLockedPeersNewerClassicalInitNeverReplacesAClassicalSession() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        #expect(try text(bob.open(alice.seal("before the lock", now: Self.now), now: Self.now)) == "before the lock")
        let held = try #require(bob.session)
        bob.peerLocked = true
        // Frames of the classical session already answered still open, through the anchor.
        #expect(try text(bob.open(alice.seal("on the anchored init", now: Self.now), now: Self.now)) == "on the anchored init")
        let reset = try alice.reset(now: Self.now + 120_000)
        #expect(try bob.open(reset, now: Self.now + 120_000, resetRequested: true).failure == .downgradeRefused)
        #expect(bob.session == held)
    }

    @Test func anInitThatDerivesTheDrainingPreviousRootIsExempt() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        let early = try alice.seal("early", now: Self.now)
        let late = try alice.seal("late", now: Self.now)
        #expect(try text(bob.open(early, now: Self.now)) == "early")
        // Bob re-roots, post-quantum: alice's classical era drains as bob's previous root.
        let reRoot = try bob.reset(now: Self.now + 120_000, pq: true)
        #expect(bob.session?.prevRoot != nil)
        bob.peerLocked = true
        // A late frame of that classical era, its init one bob answered, opens there rather than being refused.
        #expect(try text(bob.open(late, now: Self.now + 120_001)) == "late")
        #expect(try text(alice.open(reRoot, now: Self.now + 120_001, resetRequested: true)) == "reset")
    }

    @Test func adoptingAPostQuantumInitOverOurOwnClassicalOneMarksTheReSeal() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        let ownInit = try #require(alice.session?.establishedAt)
        try bob.initiate(now: Self.now, pq: true)
        let opened = try #require(try alice.open(bob.seal("pq", now: Self.now), now: Self.now).opened)
        #expect(opened.delta.abandonedOwnInitAt == ownInit && !opened.delta.abandonedOwnReset)
    }

    @Test func adoptingAPostQuantumInitOverOurOwnClassicalResetAsksAgain() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        #expect(try text(bob.open(alice.seal("hello", now: Self.now), now: Self.now)) == "hello")
        _ = try alice.reset(now: Self.now + 120_000)
        try bob.initiate(now: Self.now + 120_001, pq: true)
        let opened = try #require(try alice.open(bob.seal("pq", now: Self.now + 120_001), now: Self.now + 120_002).opened)
        // A race over our own pending reset, its drained root in the slot: the whole window, and the ask goes again.
        #expect(opened.delta.abandonedOwnInitAt == 0 && opened.delta.abandonedOwnReset)
    }

    @Test func aRaceWonOverOurOwnPendingResetStillReSealsTheDay() throws {
        let (alice, bob) = try pqPair()
        try bob.initiate(now: Self.now)
        #expect(try text(alice.open(bob.seal("hello", now: Self.now), now: Self.now)) == "hello")
        // Alice, the smaller id, resets; bob initiates afresh across it, of the same kind: alice wins.
        _ = try alice.reset(now: Self.now + 120_000)
        try bob.initiate(now: Self.now + 120_001)
        let opened = try #require(try alice.open(bob.seal("crossing", now: Self.now + 120_001), now: Self.now + 120_002).opened)
        #expect(alice.session?.weAreInitiator == true)
        #expect(opened.delta.abandonedOwnInitAt == 0 && !opened.delta.abandonedOwnReset)
    }

    /// Won a second time over the same pending reset, the race re-seals nothing more (§8, revision 37): the first win anchored
    /// a peer init and re-sealed already, and the slot now holds that peer's root.
    @Test func aSecondRaceWonOverOurOwnPendingResetReSealsNothing() throws {
        let (alice, bob) = try pqPair()
        try bob.initiate(now: Self.now)
        #expect(try text(alice.open(bob.seal("hello", now: Self.now), now: Self.now)) == "hello")
        _ = try alice.reset(now: Self.now + 120_000)
        try bob.initiate(now: Self.now + 120_001)
        let first = try #require(try alice.open(bob.seal("crossing", now: Self.now + 120_001), now: Self.now + 120_002).opened)
        #expect(first.delta.abandonedOwnInitAt == 0, "the first win re-seals")
        try bob.initiate(now: Self.now + 120_003)
        let second = try #require(try alice.open(bob.seal("again", now: Self.now + 120_003), now: Self.now + 120_004).opened)
        #expect(alice.session?.weAreInitiator == true)
        #expect(second.delta.abandonedOwnInitAt == nil, "a second win re-seals nothing")
    }

    /// Lost over our own pending reset from no session, no previous root in the slot, the race still re-seals the day (§8,
    /// revision 37): whatever the slot holds, the abandoned init was our own reset.
    @Test func aRaceLostOverOurOwnResetFromNoSessionReSealsTheDay() throws {
        let (alice, bob) = try pqPair()
        _ = try alice.reset(now: Self.now)
        #expect(alice.session?.prevRoot == nil && alice.session?.weAreInitiator == true)
        try bob.initiate(now: Self.now + 1, pq: true)
        let opened = try #require(try alice.open(bob.seal("pq", now: Self.now + 1), now: Self.now + 2).opened)
        #expect(alice.session?.weAreInitiator == false, "lost by kind")
        #expect(opened.delta.abandonedOwnInitAt == 0 && opened.delta.abandonedOwnReset)
    }

    /// Lost over a restore's after-wipe mark on a pending first contact, the race re-seals the day (§8, revision 40): the mark
    /// is a pending classical reset as §9 defines it, with no previous root and its stamp past its init's.
    @Test func aRaceLostOverAnAfterWipeMarkOnAFirstContactReSealsTheDay() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        var marked = try #require(alice.session)
        marked.lastResetSentAt = Self.now + 1
        alice.session = marked
        #expect(alice.session?.prevRoot == nil && alice.session?.lastResetSentAt != alice.session?.establishedAt)
        try bob.initiate(now: Self.now + 2, pq: true)
        let opened = try #require(try alice.open(bob.seal("pq", now: Self.now + 2), now: Self.now + 3).opened)
        #expect(alice.session?.weAreInitiator == false, "lost by kind")
        #expect(opened.delta.abandonedOwnInitAt == 0, "the whole window, not from the init's stamp")
        #expect(opened.delta.abandonedOwnReset)
    }
}
