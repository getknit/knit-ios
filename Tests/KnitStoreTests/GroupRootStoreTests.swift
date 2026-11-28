import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// The shared group roots' store over every store kind: knit-next's `GroupRootRepositoryTest` (`data/`, at `989abec66`)
/// case by case, for row fidelity, the two stamps that never move once set, the drain sweep and the purge, and
/// `GroupRootDaoTest`'s upsert rules (the row kept in place is `SQLGroupRootStoreTests`'). Then what this port adds: the
/// re-mint stamp is `max(at, 1)`, group ids are their bytes, a unit that is undone takes the writes along, and no
/// description shows a root, the group or the minter.
@Suite struct GroupRootStoreTests {
    static let kinds = RepositoryKind.allCases
    static let group = "group-1"
    static let t0: Int64 = 1_700_000_000_000

    func minted(
        _ groupId: String = Self.group, version: Int = 1, prevExpiresAt: Int64 = 0, remintDueAt: Int64 = 0
    ) -> GroupRootRecord {
        GroupRootRecord(
            groupId: groupId,
            root: [UInt8](repeating: UInt8(version), count: 32),
            version: version,
            minter: "minter-\(version)",
            prevRoot: version > 1 ? [UInt8](repeating: UInt8(version - 1), count: 32) : nil,
            prevVersion: version > 1 ? version - 1 : 0,
            prevExpiresAt: prevExpiresAt,
            firstEligibleAt: Self.t0,
            remintDueAt: remintDueAt
        )
    }

    // MARK: GroupRootRepositoryTest

    @Test(arguments: kinds)
    func aRootRoundTripsEveryColumnAndUpsertReplacesInPlace(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        store.upsert(minted(version: 2, prevExpiresAt: Self.t0 + 10, remintDueAt: Self.t0 + 5))
        let state = try #require(store.find(Self.group))
        #expect(state == minted(version: 2, prevExpiresAt: Self.t0 + 10, remintDueAt: Self.t0 + 5), "every column comes back")
        #expect(state.root == [UInt8](repeating: 2, count: 32) && state.prevRoot == [UInt8](repeating: 1, count: 32))

        // A rotation writes the next lineage over the same row: one row per group, the newest wins.
        store.upsert(minted(version: 3))
        #expect(store.find(Self.group)?.version == 3)
        #expect(store.all().map(\.groupId) == [Self.group])
    }

    @Test(arguments: kinds)
    func findIsNilForAGroupNeverSeenAndAllListsEveryGroup(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        #expect(store.find("nobody") == nil)
        store.upsert(minted("g2"))
        store.upsert(minted("g1"))
        #expect(store.all().map(\.groupId) == ["g1", "g2"], "ordered by the ids' bytes")
    }

    @Test(arguments: kinds)
    func markEligibleCreatesARootlessRowAndNeverMovesAStampAlreadySet(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        // The grace clock has to survive restarts, so the first stamp is a row of its own, with no root yet.
        store.markEligible(Self.group, at: Self.t0)
        #expect(store.find(Self.group) == GroupRootRecord(groupId: Self.group, firstEligibleAt: Self.t0))

        // A second pass, as every pass is, would restart the grace, and the phone would never mint.
        store.markEligible(Self.group, at: Self.t0 + 60_000)
        #expect(store.find(Self.group)?.firstEligibleAt == Self.t0)

        // Nor does adopting a root in between reset it: the stamp rides on the row the root lands in.
        store.upsert(
            GroupRootRecord(groupId: Self.group, root: [UInt8](repeating: 1, count: 32), version: 1, minter: "m", firstEligibleAt: Self.t0))
        store.markEligible(Self.group, at: Self.t0 + 120_000)
        #expect(store.find(Self.group)?.firstEligibleAt == Self.t0)
    }

    @Test(arguments: kinds)
    func markEligibleStampsARowThatHoldsARootButNoClockYet(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        // A root adopted from gossip before this phone was ever eligible: the row's clock is 0, and the first eligibility
        // lands on it rather than being skipped because the row is there.
        let adopted = GroupRootRecord(groupId: Self.group, root: [UInt8](repeating: 7, count: 32), version: 1, minter: "m")
        store.upsert(adopted)
        store.markEligible(Self.group, at: Self.t0)
        var stamped = adopted
        stamped.firstEligibleAt = Self.t0
        #expect(store.find(Self.group) == stamped, "the root survived the stamp")
    }

    @Test(arguments: kinds)
    func markRemintDueNeedsARootAndNeverMovesOnceRecorded(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        // No row, and a row with no root: nothing to rotate, so nothing is owed.
        store.markRemintDue(Self.group, at: Self.t0)
        #expect(store.find(Self.group) == nil)
        store.markEligible(Self.group, at: Self.t0)
        store.markRemintDue(Self.group, at: Self.t0 + 1)
        #expect(store.find(Self.group)?.remintDueAt == 0)

        store.upsert(minted())
        store.markRemintDue(Self.group, at: Self.t0 + 10)
        #expect(store.find(Self.group)?.remintDueAt == Self.t0 + 10)

        // A departure processed again leaves the deadline it set the first time where it was.
        store.markRemintDue(Self.group, at: Self.t0 + 500_000)
        #expect(store.find(Self.group)?.remintDueAt == Self.t0 + 10)
    }

    @Test(arguments: kinds)
    func theAnsweringMintClearsTheObligationThroughUpsert(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        store.upsert(minted())
        store.markRemintDue(Self.group, at: Self.t0 + 10)
        store.upsert(minted(version: 2, prevExpiresAt: Self.t0 + 1000, remintDueAt: 0))
        #expect(store.find(Self.group)?.remintDueAt == 0)
    }

    @Test(arguments: kinds)
    func sweepRetiresADrainedPreviousLineageInPlaceAndLeavesEverythingElse(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        store.upsert(minted("drained", version: 2, prevExpiresAt: Self.t0 + 100))
        store.upsert(minted("draining", version: 2, prevExpiresAt: Self.t0 + 100_000))
        store.upsert(minted("fresh", version: 1))
        store.markRemintDue("drained", at: Self.t0 + 50)

        store.sweep(now: Self.t0 + 100) // inclusive: a drain that ends at now is over

        var drained = minted("drained", version: 2, remintDueAt: Self.t0 + 50)
        drained.prevRoot = nil
        drained.prevVersion = 0
        #expect(store.find("drained") == drained, "the live root and every other column are untouched")
        #expect(store.find("draining") == minted("draining", version: 2, prevExpiresAt: Self.t0 + 100_000))
        #expect(store.find("fresh") == minted("fresh", version: 1))
        #expect(store.all().count == 3)
    }

    @Test(arguments: kinds)
    func purgeDropsTheGroupsRowOnly(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        store.upsert(minted("g1"))
        store.upsert(minted("g2"))
        store.purge("g1")
        #expect(store.find("g1") == nil)
        #expect(store.find("g2") != nil)
    }

    // MARK: GroupRootDaoTest

    /// `a second root write for the same group overwrites every column in place` and `a null root overwrites a held one`:
    /// the upsert writes the record as it stands, `nil`s and all, in either direction.
    @Test(arguments: kinds)
    func anUpsertOverwritesEveryColumnNilsIncluded(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        let bare = GroupRootRecord(groupId: Self.group, firstEligibleAt: 50)
        let full = GroupRootRecord(
            groupId: Self.group,
            root: [UInt8](repeating: 7, count: 32),
            version: 2,
            minter: "minter-2",
            prevRoot: [UInt8](repeating: 6, count: 32),
            prevVersion: 1,
            prevExpiresAt: 9000,
            firstEligibleAt: 60,
            remintDueAt: 70
        )
        store.upsert(bare)
        store.upsert(full)
        #expect(store.find(Self.group) == full)
        store.upsert(bare)
        #expect(store.find(Self.group) == bare)
        #expect(store.all().count == 1)
    }

    @Test(arguments: kinds)
    func aRootWriteForAnotherGroupIsItsOwnRow(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        store.upsert(GroupRootRecord(groupId: Self.group, firstEligibleAt: 50))
        store.upsert(minted("group-2", version: 2))
        #expect(store.find(Self.group) == GroupRootRecord(groupId: Self.group, firstEligibleAt: 50))
        #expect(store.find("group-2") == minted("group-2", version: 2))
    }

    // MARK: This port's own

    /// The stamp is `max(at, 1)`, so a recorded re-mint always reads as owed, and does not move once recorded.
    @Test(arguments: kinds)
    func aRemintStampedAtOrBeforeTheEpochStillCountsAsOwed(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        for (name, at) in [("zero", Int64(0)), ("negative", -5), ("minimum", .min)] {
            store.upsert(minted(name))
            store.markRemintDue(name, at: at)
            #expect(store.find(name)?.remintDueAt == 1, "\(name)")
            store.markRemintDue(name, at: Self.t0)
            #expect(store.find(name)?.remintDueAt == 1, "\(name) stays put")
        }
    }

    /// Two ids Swift calls equal are two groups, and an id that starts with U+FEFF reads back with every byte (ADR
    /// 2026-09.jc2x), as does a minter.
    @Test(arguments: kinds)
    func groupIdsAndMintersAreTheirBytes(kind: RepositoryKind) throws {
        let store = try kind.make().groupRoots
        let kelvin = "g-\u{212A}"
        var marked = minted("\u{FEFF}g-1")
        marked.minter = "\u{FEFF}m"
        store.upsert(minted("g-K"))
        store.upsert(minted(kelvin, version: 2))
        store.upsert(marked)
        #expect(store.find("g-K")?.version == 1 && store.find(kelvin)?.version == 2)
        #expect(store.find("\u{FEFF}g-1") == marked)
        #expect(store.find("g-1") == nil)
        store.markEligible("g-K", at: 1)
        store.purge(kelvin)
        #expect(store.find("g-K") != nil && store.find(kelvin) == nil)
    }

    /// A unit that is undone takes every root write in it along, a stamp's as much as an upsert's and a purge's.
    @Test(arguments: kinds)
    func aUnitThatIsUndoneTakesItsRootWritesAlong(kind: RepositoryKind) throws {
        let made = try kind.make()
        made.groupRoots.upsert(minted())
        let outcome = made.transactor.atomically { () -> String? in
            made.groupRoots.upsert(minted(version: 2))
            made.groupRoots.markEligible("other", at: Self.t0)
            made.groupRoots.purge(Self.group)
            return nil
        }
        guard case .abandoned = outcome else {
            Issue.record("the unit was \(outcome)")
            return
        }
        #expect(made.groupRoots.find(Self.group) == minted())
        #expect(made.groupRoots.find("other") == nil)
    }

    /// The roots are secrets, and the group and the minter say who this phone talks with: nothing that describes or
    /// reflects a record shows any of them.
    @Test func aRecordShowsNoRootGroupOrMinter() {
        let record = minted(version: 2, prevExpiresAt: 9)
        #expect(Mirror(reflecting: record).children.isEmpty)
        var dumped = ""
        dump(record, to: &dumped)
        for text in [String(describing: record), String(reflecting: record), "\(record)", dumped] {
            #expect(text.contains("version: 2"))
            #expect(!text.contains(record.groupId) && !text.contains(record.minter))
            for secret in [record.root, record.prevRoot].compactMap(\.self) {
                #expect(!text.contains(Hex.encode(secret)) && !text.contains(secret.map(String.init).joined(separator: ", ")))
            }
        }
    }
}
