import Foundation
import KnitWire
import Testing

@testable import KnitCrypto

/// Crypto scheme v4's eras (the `pqxdh` contract, §8): the kind rule in a race and a replacement, a floored v4 reset, the v4
/// loser's remnant, and the row's post-quantum bookkeeping at every era change.
extension RatchetEngineTests {
    // MARK: The kind rule

    @Test func aPostQuantumInitBeatsAClassicalOneWhateverTheIds() throws {
        // Alice sorts first, so by ids she would win; by kind, bob's post-quantum init does.
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        try bob.initiate(now: Self.now, pq: true)
        let fromAlice = try alice.seal("classical", now: Self.now)
        let fromBob = try bob.seal("post-quantum", now: Self.now)
        let aliceRoot = try #require(alice.session?.root)
        let bobRoot = try #require(bob.session?.root)

        let lost = try #require(try alice.open(fromBob, now: Self.now).opened)
        #expect(String(bytes: lost.plaintext, encoding: .utf8) == "post-quantum")
        #expect(lost.delta.adoptedPqRoot)
        let loser = try #require(alice.session)
        #expect(loser.root == bobRoot && loser.prevRoot == aliceRoot && !loser.weAreInitiator && loser.confirmed)
        #expect(loser.pq == RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: false))
        #expect(loser.prevRootOwnInitAt == nil, "a race lost by kind is never reclaimed: that would be a downgrade")

        #expect(try text(bob.open(fromAlice, now: Self.now)) == "classical", "the winner reads the loser's frame read-only")
        let winner = try #require(bob.session)
        #expect(winner.root == bobRoot && winner.prevRoot == aliceRoot && winner.weAreInitiator && !winner.confirmed)
        #expect(winner.pq.postQuantum && winner.pq.kct != nil)
        #expect(!winner.pq.previousPostQuantum, "the winner's drained slot holds the classical loser's root: its kind")

        // They converge on bob's post-quantum root.
        #expect(try text(bob.open(alice.seal("on yours", now: Self.now), now: Self.now)) == "on yours")
        #expect(bob.session?.confirmed == true && bob.session?.pq.kct == nil)
    }

    @Test func aClassicalInitFromTheSmallerIdStillLosesToAPostQuantumOne() throws {
        // Bob sorts first here: by ids his classical init would win.
        let (alice, bob) = try RatchetSide.pair("b", "a")
        try alice.mintKem()
        try bob.mintKem()
        try alice.initiate(now: Self.now, pq: true)
        try bob.initiate(now: Self.now)
        let fromAlice = try alice.seal("pq", now: Self.now)
        let fromBob = try bob.seal("classical", now: Self.now)
        #expect(try text(bob.open(fromAlice, now: Self.now)) == "pq")
        #expect(bob.session?.weAreInitiator == false && bob.session?.pq.postQuantum == true)
        #expect(try text(alice.open(fromBob, now: Self.now)) == "classical")
        #expect(alice.session?.weAreInitiator == true)
        #expect(alice.session?.pq.previousPostQuantum == false, "the winner's slot follows the classical loser's init")
    }

    @Test func twoPostQuantumInitsAreSettledByTheSmallerId() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        try bob.initiate(now: Self.now + 1, pq: true)
        let fromAlice = try alice.seal("a", now: Self.now)
        let fromBob = try bob.seal("b", now: Self.now + 1)
        let ownInit = try #require(bob.session?.establishedAt)
        #expect(try text(bob.open(fromAlice, now: Self.now + 2)) == "a")
        let loser = try #require(bob.session)
        #expect(!loser.weAreInitiator && loser.pq == RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: true))
        #expect(loser.prevRootOwnInitAt == ownInit, "lost by ids, the reclaim rule stands")
        #expect(try text(alice.open(fromBob, now: Self.now + 2)) == "b")
        let winner = try #require(alice.session)
        #expect(winner.weAreInitiator && winner.pq.postQuantum && winner.pq.previousPostQuantum)
    }

    @Test func aClassicalInitNeverReplacesAPostQuantumSession() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        #expect(try text(bob.open(alice.seal("pq", now: Self.now), now: Self.now)) == "pq")
        let held = try #require(bob.session)
        // A newer classical reset from the same peer: past the anchor, the held roots and the staleness check, refused. Its
        // restarted `se = 1 n = 0` meets the index bob already spent, and flagged, the refusal outranks `DUPLICATE` (the
        // contract, §8, revision 13); unflagged at that index it stays `DUPLICATE`; its follow-up is the refusal.
        let classical = try alice.reset(now: Self.now + 120_000)
        let followUp = try alice.seal("follow-up", now: Self.now + 120_000)
        #expect(classical.scheme == .named && classical.header.initial?.pq == nil)
        #expect(try bob.open(classical, now: Self.now + 120_000, resetRequested: true).failure == .downgradeRefused)
        #expect(try bob.open(classical, now: Self.now + 120_000).failure == .duplicate, "unflagged, below DUPLICATE")
        #expect(try bob.open(followUp, now: Self.now + 120_000).failure == .downgradeRefused)
        #expect(bob.session == held, "nothing moved")
        // A post-quantum reset does replace it, and the row says what it left.
        let postQuantum = try alice.reset(now: Self.now + 240_000, pq: true)
        let opened = try #require(try bob.open(postQuantum, now: Self.now + 240_000, resetRequested: true).opened)
        #expect(opened.delta.adoptedPqRoot && opened.delta.purgePeerRecvState)
        #expect(bob.session?.pq == RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: true))
    }

    @Test func aPostQuantumResetReplacesAClassicalSessionAndTheRowSaysSo() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        #expect(try text(bob.open(alice.seal("classical", now: Self.now), now: Self.now)) == "classical")
        #expect(bob.session?.pq.postQuantum == false)
        let reset = try alice.reset(now: Self.now + 120_000, pq: true)
        #expect(reset.scheme == .pqInit && reset.header.flags == RatchetHeader.resetFlag)
        #expect(alice.session?.pq == RatchetEngine.PqSession(postQuantum: true, kpkid: 1, kct: reset.header.initial?.pq?.kct))
        let opened = try #require(try bob.open(reset, now: Self.now + 120_000, resetRequested: true).opened)
        #expect(opened.delta.adoptedPqRoot)
        #expect(bob.session?.pq == RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: false))
        #expect(bob.session?.root == alice.session?.root)
    }

    @Test func aFlooredV4ResetDerivesItsRootByDecapsulating() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        #expect(try text(bob.open(alice.seal("classical", now: Self.now), now: Self.now)) == "classical")
        let reset = try alice.reset(now: Self.now + 1000, pq: true)
        // Inside the floor: a root bob never held, so `RESET_FLOORED`, which `holds` derives through the KEM half.
        #expect(try bob.open(reset, now: Self.now + 1000, resetRequested: true, allowReplacement: false).failure == .resetFloored)
        // Once the floor ends, it opens.
        #expect(try text(bob.open(reset, now: Self.now + 61_000, resetRequested: true)) == "reset")
    }

    // MARK: The remnant and the bookkeeping

    @Test func aV4LosersRemnantOpensByDecapsulatingItsKct() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        try bob.initiate(now: Self.now, pq: true)
        // Bob's opening DM on his own, losing, v4 init: it rides custody and arrives last.
        let late = try bob.seal("late", now: Self.now)
        #expect(late.scheme == .pqInit && late.header.pe == 0)
        // Bob adopts alice's init and answers under it, which confirms alice before she ever reads bob's init.
        #expect(try text(bob.open(alice.seal("first", now: Self.now), now: Self.now)) == "first")
        #expect(try text(alice.open(bob.seal("answer", now: Self.now), now: Self.now)) == "answer")
        let held = try #require(alice.session)
        #expect(held.confirmed && held.weAreInitiator && held.peerInitEphPub == nil)
        // The remnant: read-only under the loser's root, decapsulated from its `kct`, and nothing moves.
        let opened = try #require(try alice.open(late, now: Self.now + 1).opened)
        #expect(String(bytes: opened.plaintext, encoding: .utf8) == "late")
        #expect(!opened.delta.adoptedPqRoot)
        #expect(alice.session?.root == held.root && alice.session?.peerInitEphPub == nil)
    }

    @Test func aReclaimSwapsTheKindsWithTheirSlots() {
        var session = RatchetEngine.SessionState(
            peerId: .repeating("b"),
            confirmed: true,
            weAreInitiator: false,
            root: [1],
            prevRoot: [2],
            prevRootWeAreInitiator: true,
            prevRootExpiresAt: Self.now + 1,
            prevRootOwnInitAt: Self.now - 5,
            establishedAt: Self.now,
            pq: RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: false, kpkid: 3, kct: [4])
        )
        var reclaimed = RatchetEngine.reclaim(session, root: [2], ownInitAt: Self.now - 5, now: Self.now)
        #expect(reclaimed.pq == RatchetEngine.PqSession(postQuantum: false, previousPostQuantum: true))
        session.pq = RatchetEngine.PqSession(postQuantum: false, previousPostQuantum: true)
        reclaimed = RatchetEngine.reclaim(session, root: [2], ownInitAt: Self.now - 5, now: Self.now)
        #expect(reclaimed.pq == RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: false))
    }

    @Test func retiringThePreviousRootDropsItsKind() {
        let session = RatchetEngine.SessionState(
            peerId: .repeating("b"),
            confirmed: true,
            weAreInitiator: false,
            root: [1],
            prevRoot: [2],
            prevRootExpiresAt: Self.now,
            establishedAt: Self.now,
            pq: RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: true)
        )
        let retired = RatchetEngine.retirePrevRoot(session, now: Self.now)
        #expect(retired.prevRoot == nil && retired.pq == RatchetEngine.PqSession(postQuantum: true, previousPostQuantum: false))
        #expect(RatchetEngine.retirePrevRoot(session, now: Self.now - 1).pq.previousPostQuantum, "not yet past its drain")
    }

    @Test func theSchemeIsTheRowsWhateverIsOffered() throws {
        let (alice, _) = try pqPair()
        try alice.initiate(now: Self.now, pq: true)
        let pending = try #require(alice.session)
        #expect(RatchetEngine.sealScheme(pending, compactOffered: true) == .pqInit)
        #expect(RatchetEngine.sealScheme(pending, compactOffered: false) == .pqInit)
        var confirmed = pending
        confirmed.confirmed = true
        #expect(RatchetEngine.sealScheme(confirmed, compactOffered: true) == .compact)
        #expect(RatchetEngine.sealScheme(confirmed, compactOffered: false) == .named)
        var classical = pending
        classical.pq = RatchetEngine.PqSession()
        #expect(RatchetEngine.sealScheme(classical, compactOffered: true) == .compact, "a classical init seals as before")
    }

    @Test func anEncapsulationThatFailsStartsNothing() throws {
        let refuse: PostQuantumCrypto.Encapsulate = { _ throws(PostQuantumError) in
            throw .invalidKey
        }
        let failing = RatchetEngine(encapsulate: refuse)
        let (alice, bob) = try RatchetSide.pair(engine: failing)
        try bob.mintKem()
        #expect(throws: RatchetCryptoError.postQuantum(.invalidKey)) {
            try alice.initiate(now: Self.now, pq: true)
        }
        #expect(alice.session == nil)
    }

    /// The remnant guard goes by kind first (the contract, §8, revision 13): the smaller id's classical opener, landing after
    /// the post-quantum init that beat it has confirmed, is a remnant whatever the ids, read read-only and adopting nothing.
    @Test func aLateClassicalOpenerAfterTheKindWinnerConfirmsOpensReadOnly() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        try bob.initiate(now: Self.now, pq: true)
        let late = try alice.seal("late classical", now: Self.now)
        // Alice loses by kind, adopts bob's root and answers, which confirms bob before he ever reads her init.
        #expect(try text(alice.open(bob.seal("pq", now: Self.now), now: Self.now)) == "pq")
        #expect(try text(bob.open(alice.seal("answer", now: Self.now), now: Self.now)) == "answer")
        let held = try #require(bob.session)
        #expect(held.confirmed && held.weAreInitiator && held.peerInitEphPub == nil && held.pq.postQuantum)
        let opened = try #require(try bob.open(late, now: Self.now + 1).opened)
        #expect(String(bytes: opened.plaintext, encoding: .utf8) == "late classical")
        #expect(!opened.delta.adoptedPqRoot && !opened.delta.purgePeerRecvState)
        #expect(bob.session?.root == held.root && bob.session?.peerInitEphPub == nil, "never adopted, never anchored")
    }

    /// Only the anchored init keeps the X25519 base alone (the contract, §6, revision 13): a v4 init the session is not
    /// anchored on, whose `kpkid` is in range and not held, reads `EPOCH_GONE` while a session is held, never `AEAD_FAIL`.
    @Test func aNonAnchoredV4InitWithAnUnknownKpkidIsEpochGoneUnderAHeldSession() throws {
        let (alice, bob) = try pqPair()
        try alice.initiate(now: Self.now)
        #expect(try text(bob.open(alice.seal("classical", now: Self.now), now: Self.now)) == "classical")
        #expect(try text(alice.open(bob.seal("ok", now: Self.now), now: Self.now)) == "ok")
        _ = try alice.reset(now: Self.now + 120_000, pq: true)
        // An epoch bob holds no chain for, so nothing stored decides it and the fresh rung needs the init's base.
        let fresh = try alice.seal("next epoch", now: Self.now + 120_000, force: true)
        #expect(fresh.header.se == 2 && fresh.header.pe == 0 && fresh.scheme == .pqInit)
        let initial = try #require(fresh.header.initial)
        let pq = try #require(initial.pq)
        var unknown = fresh
        unknown.header.initial = RatchetInit(eph: initial.eph, pkid: initial.pkid, at: initial.at, pq: PqInit(kpkid: 2, kct: pq.kct))
        #expect(try bob.open(unknown, now: Self.now + 120_000).failure == .epochGone)
        #expect(try bob.open(unknown, now: Self.now + 120_000, resetRequested: true).failure == .epochGone)
    }
}
