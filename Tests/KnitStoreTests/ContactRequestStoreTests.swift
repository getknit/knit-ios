import KnitStore
import KnitStoreSQL
import KnitTestSupport
import KnitWire
import Testing

/// The contact requests and the pending intros over every store kind (ADR 2026-11.a25p; the `one-sided-adds` contract §3
/// and §5): one request per sender, replaced by a new init; a dismissal remembered by sender and init; each bound kept on
/// every write, the oldest dropped first and never the row just written; and a unit that is undone takes every write along.
@Suite struct ContactRequestStoreTests {
    static let kinds = RepositoryKind.allCases

    /// The two stores of `kind` under the unit they commit in.
    struct Stores {
        let contactRequests: any ContactRequestStore
        let intros: any IntroStore
        let transactor: any StoreTransactor
    }

    static func make(_ kind: RepositoryKind) throws -> Stores {
        switch kind {
        case .memory:
            let requests = MemoryContactRequestStore()
            let intros = MemoryIntroStore()
            return Stores(contactRequests: requests, intros: intros, transactor: MemoryTransactor(stores: [requests, intros]))
        case .sql:
            let database = try KnitDatabase.inMemory(failures: recordFailure)
            return Stores(contactRequests: SQLContactRequestStore(database), intros: SQLIntroStore(database), transactor: database)
        }
    }

    static func peer(_ seed: Int) -> NodeId {
        fixtureNodeId(seed)
    }

    static func request(_ seed: Int, at stamp: Int64, eph: UInt8 = 1) -> ContactRequest {
        ContactRequest(peer: peer(seed), firstSeenAt: stamp, initEph: [UInt8](repeating: eph, count: 32))
    }

    @Test(arguments: kinds)
    func aRequestIsOnePerSenderAndANewInitReplacesIt(kind: RepositoryKind) throws {
        let store = try Self.make(kind).contactRequests
        #expect(store.requests().isEmpty && store.request(of: Self.peer(1)) == nil)
        store.record(Self.request(1, at: 10))
        store.record(Self.request(1, at: 20, eph: 2))
        #expect(store.requests() == [Self.request(1, at: 20, eph: 2)], "the new init replaced it")
        store.record(Self.request(2, at: 15))
        #expect(Set(store.requests().map(\.peer)) == [Self.peer(1), Self.peer(2)])
        store.clear(Self.peer(1))
        #expect(store.request(of: Self.peer(1)) == nil && store.request(of: Self.peer(2)) != nil)
        #expect(!store.isDismissed(Self.peer(1), initEph: Self.request(1, at: 20, eph: 2).initEph), "a clear remembers nothing")
    }

    @Test(arguments: kinds)
    func aReplacedRequestKeepsItsFlagAndTheCapDropsReplacedOnesFirst(kind: RepositoryKind) throws {
        let store = try Self.make(kind).contactRequests
        let replaced = ContactRequest(peer: Self.peer(1), firstSeenAt: 500, initEph: [UInt8](repeating: 9, count: 32), replaced: true)
        store.record(replaced)
        #expect(store.request(of: Self.peer(1)) == replaced, "the flag and the first-seen stamp round-trip")
        for seed in 2...ContactRequestBounds.maxRequests {
            store.record(Self.request(seed, at: Int64(seed)))
        }
        store.record(Self.request(40, at: 1000))
        #expect(store.requests().count == 32)
        #expect(store.request(of: Self.peer(1)) == nil, "the replaced one went, though the newest of the rest")
        #expect(store.request(of: Self.peer(2)) != nil, "and the oldest honest one stayed")
        store.record(Self.request(41, at: 1001))
        #expect(store.request(of: Self.peer(2)) == nil, "with none replaced, the oldest goes")
    }

    @Test(arguments: kinds)
    func aDismissalRemembersTheSenderAndTheInitAlone(kind: RepositoryKind) throws {
        let store = try Self.make(kind).contactRequests
        #expect(!store.dismiss(Self.peer(1), at: 5), "nothing stood, nothing written")
        store.record(Self.request(1, at: 10))
        #expect(store.dismiss(Self.peer(1), at: 11))
        #expect(store.request(of: Self.peer(1)) == nil)
        #expect(store.isDismissed(Self.peer(1), initEph: Self.request(1, at: 10).initEph))
        #expect(!store.isDismissed(Self.peer(1), initEph: Self.request(1, at: 10, eph: 2).initEph), "another init is not")
        #expect(!store.isDismissed(Self.peer(2), initEph: Self.request(1, at: 10).initEph), "nor another sender")
    }

    @Test(arguments: kinds)
    func atMostThirtyTwoRequestsTheOldestFirstSeenDropped(kind: RepositoryKind) throws {
        let store = try Self.make(kind).contactRequests
        for seed in 1...ContactRequestBounds.maxRequests {
            store.record(Self.request(seed, at: Int64(100 + seed)))
        }
        #expect(store.requests().count == 32)
        store.record(Self.request(40, at: 50))
        #expect(store.requests().count == 32)
        #expect(store.request(of: Self.peer(1)) == nil, "the oldest first seen went")
        #expect(store.request(of: Self.peer(40)) != nil, "never the one just written, however old")
    }

    @Test(arguments: kinds)
    func atMostThirtyTwoDismissalsTheOldestDropped(kind: RepositoryKind) throws {
        let store = try Self.make(kind).contactRequests
        for seed in 1...(ContactRequestBounds.maxDismissals + 1) {
            store.record(Self.request(seed, at: 1))
            store.dismiss(Self.peer(seed), at: Int64(1000 + seed))
        }
        #expect(!store.isDismissed(Self.peer(1), initEph: Self.request(1, at: 1).initEph), "the oldest dismissal went")
        for seed in 2...(ContactRequestBounds.maxDismissals + 1) {
            #expect(store.isDismissed(Self.peer(seed), initEph: Self.request(seed, at: 1).initEph))
        }
    }

    @Test(arguments: kinds)
    func anIntroRegistersOnceAndKeepsItsLastSend(kind: RepositoryKind) throws {
        let store = try Self.make(kind).intros
        #expect(store.register(Self.peer(1), at: 10))
        #expect(!store.register(Self.peer(1), at: 20), "already pending")
        #expect(store.intro(to: Self.peer(1)) == PendingIntro(peer: Self.peer(1), registeredAt: 10, sentAt: nil))
        store.markSent(Self.peer(1), at: 30)
        store.markSent(Self.peer(2), at: 30)
        #expect(store.pending() == [PendingIntro(peer: Self.peer(1), registeredAt: 10, sentAt: 30)], "none for a peer not pending")
        store.remove(Self.peer(1))
        #expect(store.pending().isEmpty)
    }

    @Test(arguments: kinds)
    func atMostEightIntrosTheOldestRegisteredDropped(kind: RepositoryKind) throws {
        let store = try Self.make(kind).intros
        for seed in 1...IntroBounds.maxPending {
            store.register(Self.peer(seed), at: Int64(seed))
        }
        store.register(Self.peer(20), at: 100)
        #expect(store.pending().count == 8)
        #expect(store.intro(to: Self.peer(1)) == nil && store.intro(to: Self.peer(20)) != nil)
        #expect(store.pending().map(\.registeredAt) == [2, 3, 4, 5, 6, 7, 8, 100], "oldest registered first")
    }

    @Test(arguments: kinds)
    func anUndoneUnitTakesEveryWriteAlong(kind: RepositoryKind) throws {
        let stores = try Self.make(kind)
        stores.contactRequests.record(Self.request(1, at: 1))
        let unit = stores.transactor.atomically { () -> Void? in
            stores.contactRequests.dismiss(Self.peer(1), at: 2)
            stores.contactRequests.record(Self.request(2, at: 3))
            stores.intros.register(Self.peer(3), at: 4)
            return nil
        }
        guard case .abandoned = unit else {
            Issue.record("the unit was undone")
            return
        }
        #expect(stores.contactRequests.requests() == [Self.request(1, at: 1)])
        #expect(!stores.contactRequests.isDismissed(Self.peer(1), initEph: Self.request(1, at: 1).initEph))
        #expect(stores.intros.pending().isEmpty)
    }

    @Test func eachValueShowsNoIdAndMirrorsNothing() {
        let request = Self.request(1, at: 7)
        let intro = PendingIntro(peer: Self.peer(1), registeredAt: 1, sentAt: 2)
        #expect(!String(describing: request).contains("\(request.initEph)"))
        #expect(Mirror(reflecting: request).children.isEmpty && Mirror(reflecting: intro).children.isEmpty)
        #expect(!String(describing: intro).contains(Self.peer(1).string))
        #expect(String(describing: PendingIntro(peer: Self.peer(1), registeredAt: 1, sentAt: nil)).hasSuffix("sent at never"))
    }
}
