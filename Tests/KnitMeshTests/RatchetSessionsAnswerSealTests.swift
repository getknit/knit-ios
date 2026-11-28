import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// An answer's seal (`sealAnswer` and `declinesOwnInit`, knit-next `RatchetSessions.kt:413-451` at `989abec66`, its
/// `927eeba98`), over two real session facades: it seals only under a session the peer holds, never starting one and never
/// on our own reset still unanswered, and rides our first-contact init only when asked to; a decline changes nothing. And
/// the hold a declined ✓✓ waits in (``HeldTicks``, `heldTicks`, `MeshManager.kt:4374-4400`).
@Suite struct RatchetSessionsAnswerSealTests {
    static let t0: Int64 = 100_000_000
    static let t1 = t0 + 600_000

    /// `side`'s answer to its peer, at `now`, against the peer's prekey 1.
    private func answer(_ side: RatchetSessionSide, now: Int64, rides: Bool) throws -> RatchetSessions.Answer<RatchetSessions.Sealing> {
        side.sessions.sealAnswer(
            to: side.peer.identity.bundle,
            prekey: try side.prekey(),
            plaintext: [0xA0],
            aad: RatchetSessionSide.aad,
            now: now,
            ridesOwnFirstContact: rides
        )
    }

    /// The header an answer sealed under, or a failed expectation.
    private func header(
        _ answer: RatchetSessions.Answer<RatchetSessions.Sealing>, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> RatchetHeader {
        guard case .settled(.sealed(let envelope, rootTag: _)) = answer else {
            Issue.record("expected a sealed answer, got \(answer)", sourceLocation: sourceLocation)
            throw RatchetSessionSide.Unexpected()
        }
        return try #require(envelope.ratchet, sourceLocation: sourceLocation)
    }

    @Test func withNoSessionAnAnswerDeclinesAndStartsNone() throws {
        let (alice, _) = try RatchetSessionSide.pair()
        for rides in [false, true] {
            #expect(try answer(alice, now: Self.t0, rides: rides) == .settled(.declined))
        }
        #expect(alice.session == nil, "no init, though the peer's prekey was there")
        #expect(alice.sessions.generation == 0)
    }

    @Test func aResponderAndAConfirmedInitiatorAnswer() throws {
        let (alice, bob) = try RatchetSessionSide.pair()
        #expect(plaintext(try bob.open(alice.seal("hello", now: Self.t0), now: Self.t0)) != nil)
        let theirs = try header(answer(bob, now: Self.t0 + 1, rides: false))
        #expect(theirs.initial == nil && theirs.flags == 0, "the responder's answer")
        #expect(plaintext(try alice.open(bob.seal("back", now: Self.t0 + 2), now: Self.t0 + 2)) != nil)
        let ours = try header(answer(alice, now: Self.t0 + 3, rides: false))
        #expect(ours.initial == nil && ours.flags == 0, "ours, once answered")
    }

    /// knit-next ADR 2026-10.8hn6's rule 5: the exists-gate's re-ack rides our own first-contact init, which the peer already
    /// has in custody; the held ✓✓'s flush does not.
    @Test func ourFirstContactInitRidesOnlyWhenAsked() throws {
        let (alice, _) = try RatchetSessionSide.pair()
        _ = try alice.seal("hello", now: Self.t0)
        let before = try #require(alice.session)
        #expect(try answer(alice, now: Self.t0 + 1, rides: false) == .settled(.declined))
        #expect(try #require(alice.session) == before, "a decline changes nothing")
        let rode = try header(answer(alice, now: Self.t0 + 2, rides: true))
        #expect(rode.initial?.eph == before.initEphPub, "the first-contact init rides, as it is")
        #expect(rode.flags & RatchetHeader.resetFlag == 0)
    }

    /// knit-next #90's floor: our reset, re-rooted and unanswered, is never ridden by an answer, whatever the flag says, and
    /// once the peer answers it, the answer seals under the new root.
    @Test func ourUnansweredResetDeclinesEveryAnswerUntilItIsAnswered() throws {
        let (alice, bob) = try RatchetSessionSide.pair()
        #expect(plaintext(try bob.open(alice.seal("hello", now: Self.t0), now: Self.t0)) != nil)
        #expect(plaintext(try alice.open(bob.seal("back", now: Self.t0 + 1), now: Self.t0 + 1)) != nil)
        let reset = try sealedReset(alice.reset(now: Self.t1))
        #expect(reset.reRooted)
        let pending = try #require(alice.session)
        for rides in [false, true] {
            #expect(try answer(alice, now: Self.t1 + 1, rides: rides) == .settled(.declined))
        }
        #expect(try #require(alice.session) == pending, "nothing spent")

        #expect(plaintext(try bob.open(reset.envelope, now: Self.t1 + 2)) != nil)
        #expect(plaintext(try alice.open(bob.seal("answer", now: Self.t1 + 3), now: Self.t1 + 3)) != nil)
        let sealed = try header(answer(alice, now: Self.t1 + 4, rides: false))
        #expect(sealed.initial == nil && sealed.flags == 0)
    }

    /// The predicate alone, over rows (`declinesOwnInit`): only our own unconfirmed init declines, and with the ride only
    /// while its reset stamp is set.
    @Test func theDeclineRuleReadsTheRowAlone() {
        let firstContact = RatchetEngine.SessionState(
            peerId: fixtureNodeId(2), confirmed: false, weAreInitiator: true, root: [1], establishedAt: 7, initEphPub: [3])
        #expect(RatchetSessions.declinesOwnInit(firstContact, ridesOwnFirstContact: false))
        #expect(!RatchetSessions.declinesOwnInit(firstContact, ridesOwnFirstContact: true), "stamp 0 rides")
        var reset = firstContact
        reset.prevRoot = [2]
        reset.lastResetSentAt = 7
        var marked = firstContact
        marked.lastResetSentAt = 9
        var afterWipe = firstContact
        afterWipe.lastResetSentAt = 7
        for state in [reset, marked, afterWipe] {
            #expect(RatchetSessions.declinesOwnInit(state, ridesOwnFirstContact: true), "a reset's init never rides")
            #expect(RatchetSessions.declinesOwnInit(state, ridesOwnFirstContact: false))
        }
        var confirmed = reset
        confirmed.confirmed = true
        var responder = firstContact
        responder.weAreInitiator = false
        for state in [confirmed, responder] {
            #expect(!RatchetSessions.declinesOwnInit(state, ridesOwnFirstContact: false))
        }
    }

    // MARK: The hold

    @Test func theHoldKeepsEachIdOnceOldestFirstAndAtMostSixtyFourPerAuthor() {
        let author = fixtureNodeId(2)
        let other = fixtureNodeId(3)
        var held = HeldTicks()
        held.hold(["a", "b"], for: author)
        held.hold(["a", "c"], for: author)
        held.hold(["z"], for: other)
        #expect(held.count(for: author) == 3)
        #expect(held.authors == [author, other].sorted())
        held.release(["b", "q"], for: author)
        #expect(held.take(for: author) == ["a", "c"])
        #expect(held.take(for: author).isEmpty, "taken whole")
        #expect(held.count(for: other) == 1, "another author's hold is its own")

        held.hold((0..<70).map { "id-\($0)" }, for: author)
        #expect(held.count(for: author) == HeldTicks.maxPerAuthor)
        #expect(held.take(for: author).first == "id-6", "the oldest went")
    }

    /// The total cap, this port's own: past 4,096 ids across every author, the author holding the most loses its oldest,
    /// ties going to the author whose newest id is newest.
    @Test func theHoldStaysAtItsTotalCapAndTheLargestHolderLosesItsOldest() {
        var held = HeldTicks()
        let authors = (0..<64).map { fixtureNodeId(100 + $0) }
        for (index, author) in authors.enumerated() {
            held.hold((0..<HeldTicks.maxPerAuthor).map { "a\(index)-\($0)" }, for: author)
        }
        #expect(held.count == HeldTicks.maxTotal)
        let newcomer = fixtureNodeId(999)
        held.hold(["late"], for: newcomer)
        #expect(held.count == HeldTicks.maxTotal, "at the cap")
        let last = authors[63]
        #expect(held.count(for: last) == HeldTicks.maxPerAuthor - 1, "the tie goes to the author whose newest id is newest")
        #expect(held.count(for: newcomer) == 1)
        #expect(authors.dropLast().allSatisfy { held.count(for: $0) == HeldTicks.maxPerAuthor })
        #expect(held.take(for: last).first == "a63-1", "its oldest went")

        held.hold((0..<10).map { "b\($0)" }, for: newcomer)
        held.hold((0..<60).map { "c\($0)" }, for: last)
        #expect(held.count == HeldTicks.maxTotal)
        #expect(held.count(for: newcomer) == 11)
        #expect(held.count(for: authors[62]) == HeldTicks.maxPerAuthor - 1, "the largest holder, newest of the tie, loses one")
        #expect(held.take(for: authors[62]).first == "a62-1")
    }

    /// Ids compare by their bytes (ADR 2026-09.jc2x): two spellings Swift's `String` calls equal are two ids.
    @Test func theHoldComparesIdsByTheirBytes() {
        let author = fixtureNodeId(2)
        var held = HeldTicks()
        held.hold(["\u{E9}", "e\u{301}"], for: author)
        #expect(held.count(for: author) == 2)
        held.release(["e\u{301}"], for: author)
        #expect(held.take(for: author) == ["\u{E9}"])
    }
}
