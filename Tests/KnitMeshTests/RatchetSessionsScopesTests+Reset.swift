import KnitStore
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// Our own reset, waiting for its answer over a root it replaced (knit-next ADR 2026-10.j67x's rule 1, spec C-3.1-4): the
/// cases of knit-next's `RatchetSessionsExportTest` at `989abec66` that export it, and the port's own drain-end case.
extension RatchetSessionsScopesTests {
    /// `ourResetOverAConfirmedSessionExportsTheNewRootAndTheOneItReplacedCarryingTheReset` (`:159`): while our reset waits,
    /// the peer stays on the table, the reset's root live and the replaced one, which the peer is still on, retiring until
    /// its drain ends, both carrying the reset's own init. The peer adopts it and lands on the same two scopes, confirmed;
    /// its answer confirms us, and the init goes.
    @Test func ourResetOverAConfirmedSessionExportsTheNewRootAndTheOneItReplacedCarryingTheReset() throws {
        let (alice, bob) = try established()
        let before = try #require(alice.session).root
        let generation = alice.sessions.generation
        let seal = try sealedReset(alice.reset(now: Self.t1))
        #expect(seal.reRooted)
        let view = try only(alice.sessions.dmScopes(now: Self.t1)) // The peer stays on the table while our reset waits.
        let held = try #require(alice.session)
        #expect(held.confirmed == false)
        #expect(same(view.live, scope(held.root, alice.nodeId, bob.nodeId)))
        #expect(same(try #require(view.retiring), scope(before, alice.nodeId, bob.nodeId)), "the root the peer is still on")
        #expect(view.retiringUntil == held.prevRootExpiresAt && view.retiringUntil == Self.t1 + Self.drain)
        #expect(view.pendingResetInit == seal.envelope.ratchet?.initial?.eph, "the reset's own init names the refill")
        #expect(view.pendingResetInit != nil)
        #expect(alice.sessions.generation == generation + 1, "our reset moved the view")

        #expect(plaintext(try bob.open(seal.envelope, now: Self.t1 + 1)) != nil)
        let theirs = try only(bob.sessions.dmScopes(now: Self.t1 + 1))
        #expect(try #require(bob.session).confirmed)
        #expect(theirs.pendingResetInit == nil)
        #expect(same(theirs.live, view.live))
        #expect(same(try #require(theirs.retiring), try #require(view.retiring)))

        #expect(plaintext(try alice.open(bob.seal("answer", now: Self.t1 + 2), now: Self.t1 + 2)) != nil)
        let after = try only(alice.sessions.dmScopes(now: Self.t1 + 2))
        #expect(try #require(alice.session).confirmed)
        #expect(after.pendingResetInit == nil, "back to the ordinary pair, the reset dropped")
        #expect(same(after.live, theirs.live))
        #expect(same(try #require(after.retiring), try #require(theirs.retiring)))
        #expect(alice.sessions.generation == generation + 2, "the confirmation moved it again")
    }

    /// The port's own, from `ScopeRegistry.kt:200-203`: once the replaced root's drain closes, our reset is any other
    /// unconfirmed initiation, and the peer has no entry at all, not even the live scope, until the answer. The entry ends
    /// at `prevRootExpiresAt`, the instant the plane's own timer reads the table again (``RatchetSessions/DMScopes/retiringUntil``).
    @Test func pastTheDrainAPendingResetExportsNothing() throws {
        let (alice, _) = try established()
        _ = try sealedReset(alice.reset(now: Self.t1))
        let expires = try #require(alice.session).prevRootExpiresAt
        let last = try only(alice.sessions.dmScopes(now: expires - 1))
        #expect(last.retiring != nil && last.pendingResetInit != nil && last.retiringUntil == expires)
        #expect(alice.sessions.dmScopes(now: expires)?.isEmpty == true, "at the drain's end, nothing")
        #expect(alice.sessions.dmScopes(now: expires + 1)?.isEmpty == true)
        #expect(RatchetSessions.pendingResetInit(try #require(alice.session)) != nil, "the row still says pending")
    }

    /// `aDeclinedSecondResetLeavesTheViewWhereItWas` (`:334`): a reset the floor declines moves nothing, the scopes and the
    /// generation included.
    @Test func aDeclinedSecondResetLeavesTheViewWhereItWas() throws {
        let (alice, _) = try established()
        _ = try sealedReset(alice.reset(now: Self.t1))
        let view = try only(alice.sessions.dmScopes(now: Self.t1 + 1000))
        let generation = alice.sessions.generation
        #expect(isDeclined(try alice.reset(now: Self.t1 + 1000)))
        #expect(alice.sessions.generation == generation)
        let again = try only(alice.sessions.dmScopes(now: Self.t1 + 1000))
        #expect(again.pendingResetInit == view.pendingResetInit && same(again.live, view.live))
        let (againRetiring, viewRetiring) = (try #require(again.retiring), try #require(view.retiring))
        #expect(same(againRetiring, viewRetiring) && again.retiringUntil == view.retiringUntil)
    }

    /// `aResetRaceEndsWithBothSidesOnTheWinnersScopeAndTheLoserNoLongerCarryingItsReset` (`:353`): both sides reset at
    /// once. The winner keeps its root and drains the loser's, the root the loser is on until it adopts, so its reset still
    /// has a scope to ride; the loser adopts the winner's root and carries nothing. Once the winner hears the answer, both
    /// hold the same two scopes. Each step moves the generation on the side it changes.
    @Test func aResetRaceEndsWithBothSidesOnTheWinnersScopeAndTheLoserNoLongerCarryingItsReset() throws {
        let (one, two) = try established()
        let first = try sealedReset(one.reset(now: Self.t1))
        let second = try sealedReset(two.reset(now: Self.t1))
        #expect(try only(two.sessions.dmScopes(now: Self.t1)).pendingResetInit != nil, "each waited on its own reset")
        #expect(try only(one.sessions.dmScopes(now: Self.t1)).pendingResetInit != nil)
        let roots = (one: try #require(one.session).root, two: try #require(two.session).root)
        let generations = (one: one.sessions.generation, two: two.sessions.generation)

        // Each side opens the other's reset; one of them wins by the race rule, the other adopts.
        #expect(plaintext(try one.open(second.envelope, now: Self.t1 + 1)) != nil)
        #expect(plaintext(try two.open(first.envelope, now: Self.t1 + 2)) != nil)
        let oneKept = try #require(one.session).root == roots.one
        let (winner, loser) = oneKept ? (one, two) : (two, one)
        let (winnerRoot, loserRoot) = oneKept ? (roots.one, roots.two) : (roots.two, roots.one)
        let winnerInit = (oneKept ? first : second).envelope.ratchet?.initial?.eph
        #expect(try #require(loser.session).root == winnerRoot, "the loser is on the winner's root")
        #expect(one.sessions.generation > generations.one && two.sessions.generation > generations.two, "both views moved")

        let won = try only(winner.sessions.dmScopes(now: Self.t1 + 2))
        #expect(same(won.live, scope(winnerRoot, winner.nodeId, loser.nodeId)), "the winner keeps its root")
        #expect(same(try #require(won.retiring), scope(loserRoot, winner.nodeId, loser.nodeId)), "and drains the loser's")
        #expect(won.pendingResetInit == winnerInit && winnerInit != nil)

        let lost = try only(loser.sessions.dmScopes(now: Self.t1 + 2))
        #expect(try #require(loser.session).confirmed)
        #expect(lost.pendingResetInit == nil, "the loser's own reset no longer rides anything")
        #expect(same(lost.live, won.live))
        #expect(same(try #require(lost.retiring), try #require(won.retiring)), "its own root is only the drain now")

        let before = winner.sessions.generation
        #expect(plaintext(try winner.open(loser.seal("answer under your root", now: Self.t1 + 3), now: Self.t1 + 3)) != nil)
        let settled = try only(winner.sessions.dmScopes(now: Self.t1 + 3))
        #expect(try #require(winner.session).confirmed && settled.pendingResetInit == nil)
        let (settledRetiring, lostRetiring) = (try #require(settled.retiring), try #require(lost.retiring))
        #expect(same(settled.live, lost.live) && same(settledRetiring, lostRetiring))
        #expect(winner.sessions.generation == before + 1, "the answer moved the winner's view")
    }

    /// `aSecondResetOverOurUnansweredOneKeepsTheRootThePeerIsOn` (`:389`): past the one-minute floor, a second reset over
    /// our unanswered one keeps the root the first replaced in the slot, the one the peer is provably on (rule 3), restarts
    /// its drain, and carries the second reset's init; the generation moves, and the peer, adopting the second reset,
    /// derives the same two scopes.
    @Test func aSecondResetOverOurUnansweredOneKeepsTheRootThePeerIsOn() throws {
        let (alice, bob) = try established()
        let original = try #require(alice.session).root
        _ = try sealedReset(alice.reset(now: Self.t1)) // never reaches the peer
        let firstView = try only(alice.sessions.dmScopes(now: Self.t1))
        let generation = alice.sessions.generation
        let at = Self.t1 + RatchetResetPolicy.resetReplacementMilliseconds
        let second = try sealedReset(alice.reset(now: at))
        #expect(second.reRooted)
        #expect(alice.sessions.generation == generation + 1)
        let view = try only(alice.sessions.dmScopes(now: at))
        #expect(same(try #require(view.retiring), scope(original, alice.nodeId, bob.nodeId)), "the root the peer is on")
        #expect(view.pendingResetInit == second.envelope.ratchet?.initial?.eph && view.pendingResetInit != firstView.pendingResetInit)
        #expect(view.retiringUntil == at + Self.drain && view.retiringUntil != firstView.retiringUntil, "the drain restarts")
        #expect(!same(view.live, firstView.live))

        #expect(plaintext(try bob.open(second.envelope, now: at + 1)) != nil)
        let theirs = try only(bob.sessions.dmScopes(now: at + 1))
        #expect(same(theirs.live, view.live))
        #expect(same(try #require(theirs.retiring), try #require(view.retiring)), "both drain the same root")
        #expect(plaintext(try alice.open(bob.seal("answer", now: at + 2), now: at + 2)) != nil)
        #expect(try #require(alice.session).confirmed)
        #expect(try only(alice.sessions.dmScopes(now: at + 2)).pendingResetInit == nil)
    }

    /// The scopes print which they hold and nothing else, and reflect nothing: no peer id, key or init reaches a log line.
    @Test func theScopesPrintWhichTheyHoldAndNothingOfThePeerTheKeysOrTheInit() throws {
        let (alice, bob) = try established()
        let plain = try only(alice.sessions.dmScopes(now: Self.t0 + 2))
        #expect("\(plain)" == "DMScopes(live)" && String(reflecting: plain) == "DMScopes(live)")
        #expect(Mirror(reflecting: plain).children.isEmpty)
        _ = try sealedReset(alice.reset(now: Self.t1))
        let pending = try only(alice.sessions.dmScopes(now: Self.t1))
        let eph = try #require(pending.pendingResetInit)
        #expect("\(pending)" == "DMScopes(live, retiring, reset pending)")
        #expect(String(reflecting: pending) == "DMScopes(live, retiring, reset pending)")
        #expect(Mirror(reflecting: pending).children.isEmpty)
        let printed = "\(pending)" + String(reflecting: pending)
        #expect(
            !printed.contains(bob.nodeId.string) && !printed.contains(Hex.encode(eph)) && !printed.contains(Hex.encode(pending.live.id)))
    }
}
