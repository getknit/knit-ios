import KnitTestSupport
import Testing

@testable import KnitMesh

/// The ledger's read of the ✓✓ an abandoned init carried (the `pqxdh` contract, §9, revision 22, F2): one author's entries
/// under one root, oldest receipt first, as Kotlin's `LinkedHashMap` walks them, within the TTL, and read only.
extension DmReAckLedgerTests {
    private static let base: Int64 = 1_000_000_000
    private static let anHour: Int64 = 3_600_000

    @Test func sealedUnderAnswersOneAuthorsEntriesUnderOneRootOldestFirst() {
        var ledger = DmReAckLedger()
        ledger.record(acked: "dm-b", author: "alice", rootTag: 7, receiptId: "r1", now: Self.base)
        ledger.record(acked: "dm-a", author: "alice", rootTag: 7, receiptId: "r2", now: Self.base + 1)
        ledger.record(acked: "dm-c", author: "alice", rootTag: 8, receiptId: "r3", now: Self.base + 2)
        ledger.record(acked: "dm-d", author: "bob", rootTag: 7, receiptId: "r4", now: Self.base + 3)
        // A re-record moves an entry to the newest end, so it comes last.
        ledger.record(acked: "dm-b", author: "alice", rootTag: 7, receiptId: "r5", now: Self.base + 4)

        #expect(ledger.sealedUnder(author: "alice", rootTag: 7, now: Self.base + 5) == ["dm-a", "dm-b"])
        #expect(ledger.sealedUnder(author: "alice", rootTag: 8, now: Self.base + 5) == ["dm-c"])
        #expect(ledger.sealedUnder(author: "carol", rootTag: 7, now: Self.base + 5).isEmpty)
    }

    /// Past the TTL, or dated ahead of `now` (a clock stepped back), an entry is skipped, and never dropped: the read is pure.
    @Test func sealedUnderSkipsAnEntryPastTheTTLOrDatedAheadAndDropsNothing() {
        var ledger = DmReAckLedger()
        ledger.record(acked: "old", author: "alice", rootTag: 7, receiptId: "r1", now: Self.base)
        ledger.record(acked: "new", author: "alice", rootTag: 7, receiptId: "r2", now: Self.base + Self.anHour)
        let ttl = ledger.ttlMilliseconds

        #expect(ledger.sealedUnder(author: "alice", rootTag: 7, now: Self.base + ttl) == ["new"], "the first past its TTL")
        #expect(ledger.sealedUnder(author: "alice", rootTag: 7, now: Self.base + Self.anHour - 1) == ["old"], "the second ahead")
        #expect(ledger.sealedUnder(author: "alice", rootTag: 7, now: .min).isEmpty, "an age that overflows reads as none")
        #expect(ledger.count == 2, "nothing dropped")
    }

    /// The author compares by its bytes, never by Unicode equivalence (ADR 2026-09.jc2x).
    @Test func sealedUnderComparesTheAuthorByItsBytes() {
        var ledger = DmReAckLedger()
        ledger.record(acked: "dm", author: "e\u{301}", rootTag: 7, receiptId: "r1", now: Self.base)
        #expect(ledger.sealedUnder(author: "\u{e9}", rootTag: 7, now: Self.base + 1).isEmpty)
        #expect(ledger.sealedUnder(author: "e\u{301}", rootTag: 7, now: Self.base + 1) == ["dm"])
    }

    /// Seventy ids under one root come back whole, and the hold they go into keeps the newest 64, as Kotlin's `MAX_HELD_TICKS`
    /// does.
    @Test func seventyIdsUnderOneRootKeepTheNewestSixtyFourOnceHeld() {
        var ledger = DmReAckLedger()
        let ids = (0..<70).map { "dm-\($0)" }
        for (index, id) in ids.enumerated() {
            ledger.record(acked: id, author: "alice", rootTag: 7, receiptId: "r-\(index)", now: Self.base + Int64(index))
        }
        let read = ledger.sealedUnder(author: "alice", rootTag: 7, now: Self.base + 100)
        #expect(read == ids)
        var held = HeldTicks()
        let author = fixtureNodeId(1)
        held.hold(read, for: author)
        #expect(held.take(for: author) == Array(ids.suffix(HeldTicks.maxPerAuthor)))
    }
}
