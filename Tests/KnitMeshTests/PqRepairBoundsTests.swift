import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The in-memory bounds of the `pqxdh` contract's revision 22 repairs, and their reads that fail: the ✓✓ held apart
/// (``QuietReAcks``) keep the newest ``HeldTicks/maxPerAuthor`` ids per author and ``QuietReAcks/maxAuthors`` authors;
/// the follow-up asks (``RemnantResets``) keep ``RemnantResets/maxEphemerals`` ephemerals per peer and
/// ``RemnantResets/maxPeers`` peers; and a held reset whose roster read fails stays held.
@Suite struct PqRepairBoundsTests {
    private func peer(_ index: Int) -> NodeId {
        guard let id = NodeId(bytes: [0xCD, UInt8(index >> 8), UInt8(index & 0xFF)] + Array(repeating: 0, count: 13)) else {
            fatalError("any 16 bytes are a node id")
        }
        return id
    }

    @Test func theHoldApartKeepsTheNewestIdsPerAuthorAndTheNewestAuthors() {
        var held = QuietReAcks()
        let ids = (0..<(HeldTicks.maxPerAuthor + 6)).map { "dm-\($0)" }
        held.hold(ids, for: peer(0), now: 0)
        #expect(held.take(for: peer(0), now: 1) == Array(ids.suffix(HeldTicks.maxPerAuthor)), "the newest, oldest first")
        #expect(held.take(for: peer(0), now: 1).isEmpty, "taken, and nothing held now")
        for index in 0...QuietReAcks.maxAuthors {
            held.hold(["dm"], for: peer(index), now: Int64(index))
        }
        #expect(held.authors.count == QuietReAcks.maxAuthors)
        #expect(!held.holds(peer(0)) && held.holds(peer(QuietReAcks.maxAuthors)), "the author held longest goes")
    }

    @Test func theAsksKeepTheNewestEphemeralsPerPeerAndTheNewestPeers() {
        var asks = RemnantResets()
        let floor = RemnantResets.floorMilliseconds
        let ephemerals = (0...RemnantResets.maxEphemerals).map { [UInt8](repeating: UInt8($0), count: 32) }
        for (index, eph) in ephemerals.enumerated() {
            asks.raised(peer(0), eph: eph, now: Int64(index) * floor)
        }
        let later = Int64(ephemerals.count + 1) * floor
        #expect(asks.mayRaise(peer(0), eph: ephemerals[0], now: later), "the oldest ephemeral forgotten")
        #expect(!asks.mayRaise(peer(0), eph: ephemerals[1], now: later), "the rest remembered")
        for index in 1...RemnantResets.maxPeers {
            asks.raised(peer(index), eph: ephemerals[0], now: later + Int64(index))
        }
        #expect(asks.mayRaise(peer(0), eph: ephemerals[1], now: later + 1), "the peer asked longest ago forgotten")
        #expect(!asks.mayRaise(peer(1), eph: ephemerals[1], now: later + 2), "a newer one still floored")
    }

    @Test func theOwedResetsKeepAtMostMaxPeersAndRefreshOnANewerRemnant() throws {
        var resets = RemnantResets()
        let owed = OwedRemnantReset(frameId: "x", sentAt: 0, initAt: 10, owedAt: 0, declines: 0, retryAt: 0)
        for index in 0..<RemnantResets.maxPeers {
            resets.owe(peer(index), owed)
        }
        // Full, a new direct debt evicts the oldest of its tier (the `pqxdh` contract, §8, revision 42).
        let newest = peer(RemnantResets.maxPeers)
        resets.owe(newest, owed)
        #expect(resets.owedPeers.count == RemnantResets.maxPeers && resets.owed(newest) != nil, "full, and the new debt kept")
        let gone = try #require((0..<RemnantResets.maxPeers).map(peer).first { resets.owed($0) == nil }, "one evicted")
        resets.owe(newest, owed)
        #expect(resets.owedPeers.count == RemnantResets.maxPeers, "a peer held is kept in place")
        resets.refresh(newest, initAt: 20, now: 500)
        #expect(resets.owed(newest)?.owedAt == 500 && resets.owed(newest)?.initAt == 20, "its day runs from the newest")
        resets.refresh(gone, initAt: 20, now: 500)
        #expect(resets.owed(gone) == nil, "nothing owed, nothing refreshed")
        resets.settle(newest)
        #expect(resets.owed(newest) == nil)
    }

    @Test func aDeclineBacksOffFromAMinuteDoublingToTheFloor() {
        #expect(RemnantResets.declineRetryAt(0, declines: 1) == 60_000)
        #expect(RemnantResets.declineRetryAt(0, declines: 3) == 240_000)
        #expect(RemnantResets.declineRetryAt(0, declines: 40) == RemnantResets.floorMilliseconds)
    }
}

/// A group store whose reads fail the open unit when told to.
final class FailingGroupReads: GroupStore, @unchecked Sendable {
    private let held: any GroupStore
    private let transactor: any StoreTransactor
    private let failing = Lock(false)

    init(_ held: any GroupStore, transactor: any StoreTransactor) {
        self.held = held
        self.transactor = transactor
    }

    /// Whether reads fail.
    var failsReads: Bool {
        get { failing.withLock { $0 } }
        set { failing.withLock { $0 = newValue } }
    }

    func group(_ id: String) -> GroupRecord? {
        guard !failsReads else {
            (transactor as? MemoryTransactor)?.failCurrentUnit()
            return nil
        }
        return held.group(id)
    }

    func groups() -> [GroupRecord] {
        guard !failsReads else {
            (transactor as? MemoryTransactor)?.failCurrentUnit()
            return []
        }
        return held.groups()
    }

    func save(_ group: GroupRecord) { held.save(group) }
}

extension MeshStores {
    /// These stores with `groups` swapped in, a wrapper over the transactor's own store.
    func replacing(groups: any GroupStore) -> Self {
        MeshStores(
            custody: custody,
            peers: peers,
            messages: messages,
            conversations: conversations,
            blocks: blocks,
            groups: groups,
            ownProfile: ownProfile,
            blobs: blobs,
            ratchet: ratchet,
            groupRatchet: groupRatchet,
            groupRoots: groupRoots,
            presenceKeys: presenceKeys,
            spoolMiner: spoolMiner,
            contactRequests: contactRequests,
            intros: intros,
            transactor: transactor
        )
    }
}
