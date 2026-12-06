import KnitCrypto
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The pure tables revision 37 of the `pqxdh` contract moved: `pqDowngradeRefused`'s memo (§10), the owed entry's refresh
/// (§8), and the one-off want asked only for a kept peer (§5).
@Suite struct PqRevision37Tests {
    /// Each sender's id counts once; past the per-sender bound the oldest id is forgotten, and past the senders' bound the
    /// least recently refused sender.
    @Test func aRefusedFrameCountsOncePerSenderAndId() {
        var memo = PqCountedRefusals()
        let (bob, carol) = (fixtureNodeId(1), fixtureNodeId(2))
        let (once, again, other) = (memo.first(bob, id: "a"), memo.first(bob, id: "a"), memo.first(carol, id: "a"))
        #expect(once && !again)
        #expect(other, "ids are per sender")
        for index in 0..<PqCountedRefusals.perSender {
            _ = memo.first(bob, id: "id-\(index)")
        }
        let forgotten = memo.first(bob, id: "a")
        #expect(forgotten, "the oldest id was forgotten")
        for index in 0..<PqCountedRefusals.maxSenders {
            _ = memo.first(fixtureNodeId(100 + index), id: "x")
        }
        let gone = memo.first(carol, id: "a")
        #expect(gone, "the least recently refused sender was forgotten")
    }

    /// A refresh raises the stored stamp to the larger of the stored one and the new remnant's, each clamped at its own read
    /// by the caller, and restarts the day; a smaller stamp lowers nothing, and with nothing owed nothing moves.
    @Test func aRefreshRaisesTheStoredStampToTheLarger() {
        var resets = RemnantResets()
        let peer = fixtureNodeId(1)
        resets.refresh(peer, initAt: 9, now: 9)
        #expect(resets.owed(peer) == nil)
        resets.owe(peer, OwedRemnantReset(frameId: "f", sentAt: 1, initAt: 100, owedAt: 10, declines: 2, retryAt: 50))
        resets.refresh(peer, initAt: 90, now: 20)
        #expect(resets.owed(peer)?.initAt == 100 && resets.owed(peer)?.owedAt == 20, "a smaller stamp keeps the stored one")
        resets.refresh(peer, initAt: 150, now: 15)
        #expect(resets.owed(peer)?.initAt == 150 && resets.owed(peer)?.owedAt == 20, "a larger one raises it; a clock back keeps the day")
        #expect(resets.owed(peer)?.declines == 2 && resets.owed(peer)?.retryAt == 50)
    }

    /// The refused-init want of a peer that left the keep set is held but not asked, and asking resumes once it is back.
    @Test func aOneOffWantIsAskedOnlyWhileItsPeerIsKept() {
        var wants = PqKeyWants()
        let (me, author) = (fixtureNodeId(0), fixtureNodeId(1))
        wants.want(author, atLeast: 3, reason: .refusedClassicalInit, now: 0)
        let grace = PqKeyWants.graceMilliseconds
        let held = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [], now: grace)
        #expect(held.isEmpty, "not asked")
        #expect(wants.peers == [author], "but held")
        let asks = wants.plan(me: me, linked: [author], kept: [], others: [], keepSet: [author], now: grace + 1)
        #expect(asks[author] == [PqWant(nodeId: author.string, version: 3)], "asked once it is back")
    }

    /// A full owed table gives the roster-only debt owed longest up to a direct contact's (revision 39); another roster-only
    /// debt finds no slot.
    @Test func aFullOwedTableMakesRoomForADirectContactsDebt() {
        var resets = RemnantResets()
        func debt(_ at: Int64, direct: Bool) -> OwedRemnantReset {
            var owed = OwedRemnantReset(frameId: "f", sentAt: at, initAt: at, owedAt: at, declines: 0, retryAt: 0)
            owed.direct = direct
            return owed
        }
        for index in 0..<RemnantResets.maxPeers {
            resets.owe(wideNodeId(100 + index), debt(Int64(index), direct: false))
        }
        let contact = wideNodeId(1)
        resets.owe(contact, debt(9999, direct: true))
        #expect(resets.owed(contact) != nil, "the contact's debt takes a slot")
        #expect(resets.owed(wideNodeId(100)) == nil, "the roster-only debt owed longest gave it up")
        #expect(resets.owedPeers.count == RemnantResets.maxPeers)
        resets.owe(wideNodeId(2), debt(10_000, direct: false))
        #expect(resets.owed(wideNodeId(2)) != nil, "a new roster-only debt evicts the oldest roster-only one (revision 42)")
        #expect(resets.owed(wideNodeId(101)) == nil)
        resets.owe(contact, debt(10_001, direct: true))
        #expect(resets.owed(contact)?.owedAt == 10_001, "a debt held is updated in place")
    }

    /// Over a full table of direct debts, a new direct debt evicts the oldest, and a new roster-only one is dropped, being
    /// the only debt of the lowest tier present (revision 42).
    @Test func aFullTableOfDirectDebtsEvictsItsOldestForADirectOneAndDropsARosterOnlyOne() {
        var resets = RemnantResets()
        func debt(_ at: Int64, direct: Bool) -> OwedRemnantReset {
            var owed = OwedRemnantReset(frameId: "f", sentAt: at, initAt: at, owedAt: at, declines: 0, retryAt: 0)
            owed.direct = direct
            return owed
        }
        for index in 0..<RemnantResets.maxPeers {
            resets.owe(wideNodeId(100 + index), debt(Int64(index), direct: true))
        }
        resets.owe(wideNodeId(1), debt(9999, direct: false))
        #expect(resets.owed(wideNodeId(1)) == nil, "dropped")
        resets.owe(wideNodeId(2), debt(9999, direct: true))
        #expect(resets.owed(wideNodeId(2)) != nil && resets.owed(wideNodeId(100)) == nil, "the oldest direct debt went")
        #expect(resets.owedPeers.count == RemnantResets.maxPeers)
    }

    /// A refused-init want lives while its peer is owed a downgrade reset, past the 30 min expiry, and ends with the debt
    /// (revision 42); with no debt, the expiry takes it as before.
    @Test func aOneOffWantLivesWhileItsDebtDoes() {
        var wants = PqKeyWants()
        let author = fixtureNodeId(1)
        wants.want(author, atLeast: 3, reason: .refusedClassicalInit, now: 0)
        let late = PqKeyWants.expiryMilliseconds + 1
        let kept = wants.sweep(now: late, owed: [author])
        #expect(kept == 0 && wants.peers == [author], "kept while owed")
        wants.dropRefusedInitWant(of: author)
        #expect(wants.peers.isEmpty, "ends with the debt")
        wants.want(author, atLeast: 3, reason: .refusedClassicalInit, now: 0)
        let swept = wants.sweep(now: late, owed: [])
        #expect(swept == 1, "with no debt, the expiry takes it")
    }
}

/// A node id distinct for every `n` up to 65,535: `fixtureNodeId` repeats every 256 seeds.
private func wideNodeId(_ n: Int) -> NodeId {
    var bytes = fixtureBytes(NodeId.byteCount, seed: n % 256)
    bytes[0] ^= UInt8(n / 256 + 1)
    guard let id = NodeId(bytes: bytes) else {
        fatalError("any 16 bytes are a node id")
    }
    return id
}
