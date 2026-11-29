import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The group scopes' reader (``GroupScopes``, ``MeshEngine/groupScopes(now:)``): which groups get a scope, the live and
/// retiring scopes it derives, the founding roster it hands over, and `nil` whenever a store cannot answer, so a caller
/// keeps the scopes it holds. Then the policy's callers' shape over a root store that fails: a unit that reads it decides
/// nothing, adopts nothing and mints nothing.
@Suite struct GroupScopesTests {
    static let now: Int64 = 1_756_200_000_000
    static let ann = fixtureNodeId(1).string
    static let bob = fixtureNodeId(2).string
    static let cid = fixtureNodeId(3).string

    static func root(_ seed: Int) -> [UInt8] {
        fixtureBytes(32, seed: seed)
    }

    static func group(_ id: String, hasLeft: Bool = false, departed: [String] = [cid]) -> GroupRecord {
        let roster = [ann, bob].map { GroupMember(nodeId: $0) } + departed.map { GroupMember(nodeId: $0, departed: true, leftAt: 5) }
        return GroupRecord(id: id, createdBy: ann, createdAt: 1, hasLeft: hasLeft, roster: roster)
    }

    static func held(_ id: String, version: Int = 2, prevExpiresAt: Int64 = now + 1) -> GroupRootRecord {
        GroupRootRecord(
            groupId: id,
            root: root(1),
            version: version,
            minter: ann,
            prevRoot: root(2),
            prevVersion: version - 1,
            prevExpiresAt: prevExpiresAt,
            firstEligibleAt: 1
        )
    }

    static func keys(_ root: [UInt8], _ id: String, _ version: Int) throws -> ScopeKeys {
        try #require(ScopeCrypto.groupScope(groupRoot: root, groupId: id, rootVersion: version))
    }

    /// Whether two scopes are one: the same id, and a frame sealed under one opens under the other.
    static func same(_ one: ScopeKeys?, _ other: ScopeKeys) -> Bool {
        guard let one, one.id == other.id,
            let sealed = ScopeCrypto.seal(one, sig: fixtureBytes(64, seed: 4), signed: fixtureBytes(40, seed: 5))
        else {
            return false
        }
        return ScopeCrypto.open(other, blobId: sealed.blobId, blob: sealed.blob) != nil
    }

    @Test func aHeldGroupWithARootGetsItsLiveAndRetiringScopes() throws {
        let stores = MeshStores.inMemory()
        stores.groups.save(Self.group("g-1"))
        stores.groupRoots.upsert(Self.held("g-1"))
        let scopes = try #require(
            GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now))
        let only = try #require(scopes.first)
        #expect(scopes.count == 1)
        #expect(only.groupId == "g-1")
        #expect(Self.same(only.live, try Self.keys(Self.root(1), "g-1", 2)))
        #expect(Self.same(only.retiring, try Self.keys(Self.root(2), "g-1", 1)))
        #expect(only.retiringUntil == Self.now + 1)
        #expect(only.members == [Self.ann, Self.bob])
        #expect(only.foundingRoster == [Self.ann, Self.bob, Self.cid], "the departed ride the founding roster")
    }

    /// The retiring scope drains on our clock: once `prevExpiresAt` is not past `now`, only the live scope is left.
    @Test func aDrainThatEndedLeavesTheLiveScopeAlone() throws {
        let stores = MeshStores.inMemory()
        stores.groups.save(Self.group("g-1"))
        stores.groupRoots.upsert(Self.held("g-1", prevExpiresAt: Self.now))
        let only = try #require(
            GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now)?.first)
        #expect(only.retiring == nil && only.retiringUntil == nil)
    }

    /// A left group, a root for a group the store does not hold, a row holding only the grace clock and a stored root that
    /// is not 32 bytes derive nothing.
    @Test func onlyGroupsHeldNotLeftAndHoldingARootGetAScope() throws {
        let stores = MeshStores.inMemory()
        stores.groups.save(Self.group("g-left", hasLeft: true))
        stores.groups.save(Self.group("g-clock"))
        stores.groups.save(Self.group("g-short"))
        stores.groups.save(Self.group("g-none"))
        stores.groups.save(Self.group("g-held"))
        stores.groupRoots.upsert(Self.held("g-left"))
        stores.groupRoots.upsert(Self.held("g-unknown"))
        stores.groupRoots.markEligible("g-clock", at: 1)
        var short = Self.held("g-short")
        short.root = fixtureBytes(31, seed: 1)
        stores.groupRoots.upsert(short)
        stores.groupRoots.upsert(Self.held("g-held"))
        let scopes = try #require(
            GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now))
        #expect(scopes.map(\.groupId) == ["g-held"])
    }

    /// The founding roster vets a sender by its bytes: an id Swift calls equal to a member's is not on it (ADR 2026-09.jc2x).
    @Test func theFoundingRosterComparesBytes() throws {
        let stores = MeshStores.inMemory()
        let plain = "Kaaa"
        stores.groups.save(GroupRecord(id: "g-1", createdBy: plain, createdAt: 1, roster: [GroupMember(nodeId: plain)]))
        stores.groupRoots.upsert(Self.held("g-1"))
        let only = try #require(
            GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now)?.first)
        #expect(only.founded(by: plain))
        #expect(!only.founded(by: "\u{212A}aaa"))
    }

    @Test func aRootStoreThatCannotBeReadAnswersNil() {
        let failing = FailableRootStores()
        failing.stores.groups.save(Self.group("g-1"))
        failing.roots.held.upsert(Self.held("g-1"))
        failing.roots.failsReads = true
        let stores = failing.stores
        #expect(GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now) == nil)
        failing.roots.failsReads = false
        #expect(GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now)?.count == 1)
    }

    /// Asked inside a caller's unit, it answers nil: its read stands only once it commits as the outermost.
    @Test func askedInsideAUnitItAnswersNil() {
        let stores = MeshStores.inMemory()
        stores.groups.save(Self.group("g-1"))
        stores.groupRoots.upsert(Self.held("g-1"))
        let outer = stores.transactor.atomically { () -> String? in
            GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now) == nil
                ? "nil" : "read"
        }
        #expect(outer == .committed("nil"))
    }

    /// The policy's callers' shape, an adoption and a mint each in a unit that reads the root store first: over a store
    /// that cannot answer, the read fails the unit, which writes nothing, whatever the fallback read as.
    @Test func aRootStoreThatFailsAdoptsNothingAndMintsNothing() {
        let failing = FailableRootStores()
        let stores = failing.stores
        failing.roots.failsReads = true
        let founding = Set([Self.ann, Self.bob].map(ExactKey.init))
        let offered = GroupRootPayload(root: Self.root(9), version: 1, minter: Self.bob)
        let adoption = stores.transactor.atomically { () -> String? in
            let held = stores.groupRoots.find("g-1")
            guard GroupRootPolicy.adoptable(offered, foundingRoster: founding, held: held) else {
                return "refused"
            }
            stores.groupRoots.upsert(
                GroupRootPolicy.rotated(
                    held, groupId: "g-1", to: offered, now: Self.now))
            return "adopted"
        }
        let mint = stores.transactor.atomically { () -> Int? in
            stores.groupRoots.markEligible("g-2", at: Self.now)
            let state = stores.groupRoots.find("g-2")
            guard let version = GroupRootPolicy.mintDue(state, ours: Self.ann, preferredMinter: Self.ann, now: Self.now) else {
                return 0
            }
            stores.groupRoots.upsert(
                GroupRootPolicy.rotated(
                    state, groupId: "g-2", to: GroupRootPayload(root: Self.root(8), version: version, minter: Self.ann), now: Self.now))
            return version
        }
        #expect(adoption == .failed && mint == .failed)
        failing.roots.failsReads = false
        #expect(stores.groupRoots.all().isEmpty, "nothing adopted, stamped or minted")
    }

    /// `MeshStores.inMemory()`'s unit covers the root store: a unit that fails, and one that answers nil, each put back
    /// the row as it was before an upsert, a stamp and a purge inside it.
    @Test(arguments: [true, false])
    func theInMemoryUnitUndoesRootWrites(failing: Bool) throws {
        let stores = MeshStores.inMemory()
        let transactor = try #require(stores.transactor as? MemoryTransactor)
        let before = Self.held("g-1")
        stores.groupRoots.upsert(before)
        let outcome = transactor.atomically { () -> String? in
            stores.groupRoots.upsert(Self.held("g-1", version: 3))
            stores.groupRoots.markEligible("g-2", at: Self.now)
            stores.groupRoots.purge("g-1")
            if failing {
                transactor.failCurrentUnit()
                return "written"
            }
            return nil
        }
        #expect(outcome == (failing ? .failed : .abandoned))
        #expect(stores.groupRoots.find("g-1") == before)
        #expect(stores.groupRoots.find("g-2") == nil)
    }

    /// The value names nothing: no key, no scope id, and no group beside them.
    @Test func groupScopesShowNothing() throws {
        let stores = MeshStores.inMemory()
        stores.groups.save(Self.group("g-1"))
        stores.groupRoots.upsert(Self.held("g-1"))
        let only = try #require(
            GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: Self.now)?.first)
        #expect(Mirror(reflecting: only).children.isEmpty)
        var dumped = ""
        dump(only, to: &dumped)
        for text in [String(describing: only), String(reflecting: only), "\(only)", dumped] {
            #expect(!text.contains("g-1"))
            for secret in [only.live.id, try #require(only.retiring).id, Self.root(1), Self.root(2)] {
                #expect(!text.contains(Hex.encode(secret)))
            }
        }
    }

    /// Two members holding one root derive one scope through their engines, so they meet in it.
    @Test func twoMembersHoldingOneRootDeriveOneScope() throws {
        let first = TestPeer(seed: 1)
        let second = TestPeer(seed: 2)
        let roster = [first.nodeId.string, second.nodeId.string]
        let groupId = GroupId.derive(roster)
        var fixtures: [EngineFixture] = []
        for (peer, seed) in [(first, UInt64(11)), (second, 12)] {
            let fixture = EngineFixture(peer, seed: seed)
            fixture.stores.groups.save(
                GroupRecord(id: groupId, createdBy: roster[0], createdAt: 1, roster: roster.map { GroupMember(nodeId: $0) }))
            fixture.stores.groupRoots.upsert(
                GroupRootPolicy.rotated(
                    nil, groupId: groupId, to: GroupRootPayload(root: Self.root(5), version: 1, minter: roster[0]), now: EngineFixture.start
                ))
            fixtures.append(fixture)
        }
        let scopes = try fixtures.map { try #require($0.engine.groupScopes(now: EngineFixture.start)?.first) }
        #expect(Self.same(scopes[0].live, scopes[1].live))
        #expect(Self.same(scopes[0].live, try Self.keys(Self.root(5), groupId, 1)))
        #expect(scopes.allSatisfy { $0.retiring == nil })
    }
}

/// A root store whose reads fail when told to, as a database that cannot read its file: a failing read fails the open unit
/// and answers the fallback the SQL store answers (no row). Everything else goes to the memory store it wraps, which the
/// unit checkpoints.
final class FailingGroupRootReads: GroupRootStore, @unchecked Sendable {
    let held: MemoryGroupRootStore
    let transactor: MemoryTransactor
    /// Whether reads fail. Read on the test's one thread only.
    var failsReads = false

    init(_ held: MemoryGroupRootStore, transactor: MemoryTransactor) {
        self.held = held
        self.transactor = transactor
    }

    func find(_ group: String) -> GroupRootRecord? {
        guard !failsReads else {
            transactor.failCurrentUnit()
            return nil
        }
        return held.find(group)
    }

    func all() -> [GroupRootRecord] {
        guard !failsReads else {
            transactor.failCurrentUnit()
            return []
        }
        return held.all()
    }

    func upsert(_ record: GroupRootRecord) { held.upsert(record) }
    func markEligible(_ group: String, at: Int64) { held.markEligible(group, at: at) }
    func markRemintDue(_ group: String, at: Int64) { held.markRemintDue(group, at: at) }
    func purge(_ group: String) { held.purge(group) }
    func sweep(now: Int64) { held.sweep(now: now) }
}

/// Memory stores whose root store's reads can be told to fail, under one transactor that checkpoints the store it wraps.
struct FailableRootStores {
    let stores: MeshStores
    let roots: FailingGroupRootReads

    init() {
        let groups = MemoryGroupStore()
        let held = MemoryGroupRootStore()
        let transactor = MemoryTransactor(stores: [groups, held])
        roots = FailingGroupRootReads(held, transactor: transactor)
        let memory = MeshStores.inMemory()
        stores = MeshStores(
            custody: memory.custody,
            peers: memory.peers,
            messages: memory.messages,
            conversations: memory.conversations,
            blocks: memory.blocks,
            groups: groups,
            ownProfile: memory.ownProfile,
            blobs: memory.blobs,
            ratchet: memory.ratchet,
            groupRatchet: memory.groupRatchet,
            groupRoots: roots,
            presenceKeys: memory.presenceKeys,
            spoolMiner: memory.spoolMiner,
            contactRequests: memory.contactRequests,
            intros: memory.intros,
            transactor: transactor
        )
    }
}
