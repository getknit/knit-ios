import KnitWire
import Testing

@testable import KnitMesh

/// The reopen guards' table on its own, ported from knit-next's `SeenSetTest` guard cases at `main` (`bfdbad276`):
/// the tries, the settle and the full table. The cases that read a seen set's marks are `RouterReopenGuardTests`.
/// `#expect` cannot call a mutating method, so each step is recorded first.
@Suite struct ReopenGuardsTests {
    private static let window = SeenSet.defaultWindowMilliseconds
    private static let alice = "alice"
    /// A guard table small enough to fill by hand (`SMALL_TABLE`).
    private static let smallTable = 8

    /// Arms a guard on each of `ids` for `sender` at `now`, as a copy that failed would, and records whether each armed.
    private static func reopenAll(_ guards: inout ReopenGuards, _ ids: [String], _ sender: String, now: Int64 = 1000) {
        for id in ids {
            let armed = guards.reopen(id, sender: sender, now: now)
            #expect(armed, "reopened \(id)")
        }
    }

    private static func sig(_ text: String) -> [UInt8] { Array(text.utf8) }

    @Test func aGuardNamesItsSenderUntilItLapses() {
        var guards = ReopenGuards()
        Self.reopenAll(&guards, ["dm"], Self.alice)
        #expect(guards.sender(guarding: "dm", now: 1000) == ExactKey(Self.alice), "the reopen leaves a guard")
        #expect(guards.sender(guarding: "other", now: 1000) == nil, "an id never reopened has no guard")
        #expect(guards.sender(guarding: "dm", now: 1000 + ReopenGuards.guardMilliseconds - 1) != nil, "short of the lapse")
        #expect(guards.sender(guarding: "dm", now: 1000 + ReopenGuards.guardMilliseconds) == nil, "lapsed")
        let spent = guards.spendTry("dm", signature: Self.sig("sig"), now: 1000 + ReopenGuards.guardMilliseconds)
        #expect(!spent, "a lapsed guard has no tries to spend")
        let rearmed = guards.reopen("dm", sender: Self.alice, now: 1000 + ReopenGuards.guardMilliseconds)
        #expect(rearmed, "and fails into a fresh reopen")
    }

    @Test func aSenderComparesByItsBytes() {
        // ADR 2026-09.jc2x: Swift's == folds a combining acute onto its letter; the guard must not.
        var guards = ReopenGuards()
        Self.reopenAll(&guards, ["dm"], "caf\u{E9}")
        #expect(guards.guards("dm", sender: "caf\u{E9}", now: 1000))
        #expect(!guards.guards("dm", sender: "cafe\u{301}", now: 1000), "equal to Swift, another sender to the guard")
        let settled = guards.settle("dm", sender: "cafe\u{301}", now: 1000)
        #expect(!settled && guards.guards("dm", sender: "caf\u{E9}", now: 1000))
    }

    @Test func aSettledGuardStillRefusesASecondReopenInsideTheWindow() {
        var guards = ReopenGuards()
        Self.reopenAll(&guards, ["dm"], Self.alice)
        let settled = guards.settle("dm", sender: Self.alice, now: 1000 + 5 * 60_000)
        #expect(settled && guards.sender(guarding: "dm", now: 1000 + 5 * 60_000) == nil, "settled: no guard")
        // A stale copy that failed beside the one that opened: its reopen is refused, so the mark the settle took stands.
        let again = guards.reopen("dm", sender: Self.alice, now: 1000 + 5 * 60_000)
        #expect(!again, "refused inside the window")
        let later = guards.reopen("dm", sender: Self.alice, now: 1000 + Self.window)
        #expect(later, "a window on from the first reopen, a new one")
    }

    @Test func aSettleOfAnIdWithNoGuardIsANoOp() {
        var guards = ReopenGuards()
        let settled = guards.settle("never-seen", sender: Self.alice, now: 1000)
        #expect(!settled && guards.sender(guarding: "never-seen", now: 1000) == nil)
    }

    @Test func aSignatureHasThreeTriesAWindowAndRefillsAfterIt() {
        var guards = ReopenGuards()
        let none = guards.spendTry("dm", signature: Self.sig("sig"), now: 1000)
        #expect(!none, "an id with no guard has no tries")
        Self.reopenAll(&guards, ["dm"], Self.alice)
        let tries = (0..<ReopenGuards.triesPerWindow).map { _ in guards.spendTry("dm", signature: Self.sig("sig"), now: 1000) }
        let fourth = guards.spendTry("dm", signature: Self.sig("sig"), now: 1000)
        let other = guards.spendTry("dm", signature: Self.sig("other"), now: 1000)
        #expect(!tries.contains(false) && !fourth, "three, and not the fourth inside the window")
        #expect(other, "another signature has tries of its own")
        let short = guards.spendTry("dm", signature: Self.sig("sig"), now: 1000 + Self.window - 1)
        let refilled = guards.spendTry("dm", signature: Self.sig("sig"), now: 1000 + Self.window)
        #expect(!short && refilled, "a window on from the first try, the count refills")
        _ = guards.settle("dm", sender: Self.alice, now: 1000 + Self.window)
        let settled = guards.spendTry("dm", signature: Self.sig("other"), now: 1000 + Self.window)
        #expect(!settled, "none once settled")
    }

    @Test func aGuardKeepsEightSignaturesAndTheNewestAlwaysPasses() {
        var guards = ReopenGuards()
        Self.reopenAll(&guards, ["dm"], Self.alice)
        let spend = { (guards: inout ReopenGuards, text: String) in guards.spendTry("dm", signature: Self.sig(text), now: 1000) }
        for _ in 0..<ReopenGuards.triesPerWindow {
            _ = spend(&guards, "spent")
        }
        let fresh = (1..<ReopenGuards.signaturesPerGuard).map { spend(&guards, "sig\($0)") }
        #expect(!fresh.contains(false), "a new signature passes")
        // Eight held. Tried again, the spent one is the most recently used, so the next new signature evicts sig1.
        let retried = spend(&guards, "spent")
        let ninth = spend(&guards, "sig\(ReopenGuards.signaturesPerGuard)")
        let kept = spend(&guards, "spent")
        #expect(!retried && ninth, "a ninth signature still passes")
        #expect(!kept, "the spent signature kept its count")
        // Eight newer ones push it out: the least recently tried goes, and its count with it.
        let newer = (1...ReopenGuards.signaturesPerGuard).map { spend(&guards, "new\($0)") }
        let evicted = spend(&guards, "spent")
        #expect(!newer.contains(false) && evicted, "an evicted signature starts again")
    }

    @Test func aSettleBySomeoneElseLeavesTheGuardStanding() {
        var guards = ReopenGuards()
        Self.reopenAll(&guards, ["dm"], "mallory")
        // A copy of the id from its true sender opening must not end a guard another sender's frame set, nor the other way.
        let byAlice = guards.settle("dm", sender: Self.alice, now: 1000)
        #expect(!byAlice && guards.sender(guarding: "dm", now: 1000) != nil, "still guarded")
        let byMallory = guards.settle("dm", sender: "mallory", now: 1000)
        #expect(byMallory && guards.sender(guarding: "dm", now: 1000) == nil)
    }

    @Test func aFullGuardTableDropsWhatNoLongerGuardsFirst() {
        var guards = ReopenGuards()
        Self.reopenAll(&guards, ["settled"], Self.alice)
        _ = guards.settle("settled", sender: Self.alice, now: 1000)
        Self.reopenAll(&guards, ["lapsing"], "carol")
        let later = 1000 + ReopenGuards.guardMilliseconds
        Self.reopenAll(&guards, ["x"], "bob", now: later)
        Self.reopenAll(&guards, (1...ReopenGuards.defaultCapacity - 3).map { "m\($0)" }, "mallory", now: later)
        // Full. Neither earlier entry guards any more, so the next two reopens take their places and no live guard's.
        Self.reopenAll(&guards, ["m-next", "m-after"], "mallory", now: later)
        #expect(guards.sender(guarding: "x", now: later) != nil, "bob's guard stands")
        #expect((1...ReopenGuards.defaultCapacity - 3).allSatisfy { guards.sender(guarding: "m\($0)", now: later) != nil })
        #expect(guards.sender(guarding: "m-next", now: later) != nil && guards.sender(guarding: "m-after", now: later) != nil)
        #expect(guards.count == ReopenGuards.defaultCapacity)
    }

    @Test func aFullGuardTableDropsTheOldestSettledEntryBeforeAnyLiveGuard() {
        var guards = ReopenGuards(capacity: Self.smallTable)
        Self.reopenAll(&guards, ["s1", "s2"], Self.alice)
        _ = guards.settle("s1", sender: Self.alice, now: 1000)
        _ = guards.settle("s2", sender: Self.alice, now: 1000)
        Self.reopenAll(&guards, ["x"], "bob")
        Self.reopenAll(&guards, (1...Self.smallTable - 3).map { "m\($0)" }, "mallory")
        // Full, nothing lapsed: two settled entries and live guards. One more reopen drops the older settled entry.
        Self.reopenAll(&guards, ["m-next"], "mallory")
        #expect(guards.sender(guarding: "x", now: 1000) != nil, "bob's guard stands")
        #expect((1...Self.smallTable - 3).allSatisfy { guards.sender(guarding: "m\($0)", now: 1000) != nil })
        #expect(guards.sender(guarding: "m-next", now: 1000) != nil, "her newest too")
        // An entry still held refuses a second reopen inside its window; a dropped one has no refusal left.
        let s2 = guards.reopen("s2", sender: Self.alice, now: 1000)
        let s1 = guards.reopen("s1", sender: Self.alice, now: 1000)
        #expect(!s2, "the newer settled entry is kept")
        #expect(s1, "the older settled entry made room")
    }

    @Test func aFullGuardTableEvictsTheNewestGuardOfTheSenderHoldingTheMost() {
        var guards = ReopenGuards()
        let max = ReopenGuards.defaultCapacity
        Self.reopenAll(&guards, ["x"], "bob")
        Self.reopenAll(&guards, ["y1", "y2"], "carol")
        Self.reopenAll(&guards, (1...max - 3).map { "m\($0)" }, "mallory")
        // Full, every guard live: one sender's reopens push out that sender's own newest guard, never another sender's.
        Self.reopenAll(&guards, (1...max).map { "more\($0)" }, "mallory")
        #expect(guards.sender(guarding: "x", now: 1000) != nil, "bob's guard stands")
        #expect(guards.sender(guarding: "y1", now: 1000) != nil && guards.sender(guarding: "y2", now: 1000) != nil, "carol's stand")
        #expect(guards.sender(guarding: "more\(max)", now: 1000) != nil, "mallory's newest is kept")
        #expect(guards.sender(guarding: "more\(max - 1)", now: 1000) == nil, "the one before it made room")
        #expect(guards.sender(guarding: "m1", now: 1000) != nil, "and her oldest are untouched")
    }

    @Test func aTieGoesToTheSenderWhoseGuardIsNewest() {
        var guards = ReopenGuards()
        let max = ReopenGuards.defaultCapacity
        for index in 1...max {
            Self.reopenAll(&guards, ["id\(index)"], "sender\(index)")
        }
        Self.reopenAll(&guards, ["late"], "late-sender")
        #expect(guards.sender(guarding: "id\(max)", now: 1000) == nil, "the newest of the tied made room")
        #expect(guards.sender(guarding: "id1", now: 1000) != nil, "the oldest stands")
        #expect(guards.sender(guarding: "late", now: 1000) != nil)
    }

    /// The second pass leaves ``ResetReseal/secondPassMilliseconds`` after the first, which can leave up to a window after
    /// the failure that set the guard; a guard shorter than that lets a copy between the passes mark the id again.
    @Test func theGuardOutlastsTheResetsSecondPass() {
        #expect(ReopenGuards.guardMilliseconds >= SeenSet.defaultWindowMilliseconds + ResetReseal.secondPassMilliseconds + 60_000)
        #expect(ReopenGuards.guardMilliseconds == 2 * SeenSet.defaultWindowMilliseconds + 2 * 60_000, "Kotlin's REOPEN_GUARD_MS")
        #expect(ReopenGuards.triesPerWindow == 3 && ReopenGuards.signaturesPerGuard == 8 && ReopenGuards.defaultCapacity == 1024)
    }
}
