import Crypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The shared group root's convergence rules: knit-next's `GroupRootPolicyTest` (`mesh/spool/`, `:46-205` at `989abec66`)
/// case by case, then what this port adds: the minter's order is UTF-16's, as on the JVM, while membership compares bytes;
/// a clock or a version at its limit never traps; and every root `ratchet-v1.json`'s `groupRoot` scenario offers is adopted
/// or refused, and rotated, as Android's pipeline did (`applies.groupRoot`, `groupState.root`).
@Suite struct GroupRootPolicyTests {
    static let groupId = "g-00112233445566778899aabb"
    static let ann = "aaaaaaaaaaaaaaaaaaaaaaaaaa"
    static let bob = "bbbbbbbbbbbbbbbbbbbbbbbbbb"
    static let cid = "cccccccccccccccccccccccccc"
    static let rosterOrder = [ann, bob, cid]
    static let roster = Set(rosterOrder.map(ExactKey.init))
    static let grace = GroupRootPolicy.mintGraceMilliseconds

    static func root(_ seed: UInt8) -> [UInt8] {
        [UInt8](repeating: seed, count: 32)
    }

    static func held(_ version: Int, _ minter: String, remintDueAt: Int64 = 0, firstEligibleAt: Int64 = 0) -> GroupRootRecord {
        GroupRootRecord(
            groupId: groupId, root: root(1), version: version, minter: minter, firstEligibleAt: firstEligibleAt, remintDueAt: remintDueAt)
    }

    static func payload(_ version: Int, _ minter: String, root: [UInt8] = root(2)) -> GroupRootPayload {
        GroupRootPayload(root: root, version: version, minter: minter)
    }

    // MARK: Ordering

    @Test func anythingBeatsHoldingNoRoot() {
        #expect(GroupRootPolicy.isNewer(version: 1, minter: Self.ann, than: nil))
        #expect(GroupRootPolicy.isNewer(version: 1, minter: Self.ann, than: GroupRootRecord(groupId: Self.groupId, firstEligibleAt: 5)))
    }

    @Test func versionDominatesAndTheMinterBreaksATie() {
        #expect(GroupRootPolicy.isNewer(version: 2, minter: Self.ann, than: Self.held(1, Self.cid)))
        #expect(!GroupRootPolicy.isNewer(version: 1, minter: Self.cid, than: Self.held(2, Self.ann)))
        #expect(GroupRootPolicy.isNewer(version: 1, minter: Self.cid, than: Self.held(1, Self.bob)))
        #expect(!GroupRootPolicy.isNewer(version: 1, minter: Self.ann, than: Self.held(1, Self.bob)))
        // Idempotent: the same pair gossiped again is not newer, so a re-served ctl DM changes nothing.
        #expect(!GroupRootPolicy.isNewer(version: 1, minter: Self.bob, than: Self.held(1, Self.bob)))
    }

    // MARK: Who mints

    @Test func theCreatorMintsWhileAMemberElseTheSmallestRemainingId() {
        #expect(GroupRootPolicy.preferredMinter(createdBy: Self.cid, members: Self.rosterOrder) == Self.cid)
        #expect(GroupRootPolicy.preferredMinter(createdBy: "departed", members: [Self.cid, Self.ann, Self.bob]) == Self.ann)
        #expect(GroupRootPolicy.preferredMinter(createdBy: Self.ann, members: []) == nil)
    }

    @Test func thePreferredMinterMintsVersionOneAtOnceWithNoStateAtAll() {
        #expect(GroupRootPolicy.mintDue(nil, ours: Self.ann, preferredMinter: Self.ann, now: 0) == 1)
    }

    @Test func aMemberThatIsNotPreferredWaitsOutTheGraceBeforeMintingVersionOne() {
        let stamped = GroupRootRecord(groupId: Self.groupId, firstEligibleAt: 1000)
        #expect(GroupRootPolicy.mintDue(stamped, ours: Self.bob, preferredMinter: Self.ann, now: 1000 + Self.grace - 1) == nil)
        #expect(GroupRootPolicy.mintDue(stamped, ours: Self.bob, preferredMinter: Self.ann, now: 1000 + Self.grace) == 1)
    }

    @Test func anUnstampedMemberThatIsNotPreferredMintsNothing() {
        // The caller stamps eligibility before it asks; with no stamp there is no clock, and "mint now" would make every
        // restart a fresh lineage.
        #expect(GroupRootPolicy.mintDue(nil, ours: Self.bob, preferredMinter: Self.ann, now: .max / 2) == nil)
    }

    /// With no member left to prefer, `preferredMinter` answers `nil`, and nobody mints at once: a first mint and a re-mint
    /// each wait out the grace, as Kotlin's `selfId == null` is false.
    @Test func withNoPreferredMinterEveryMintWaitsOutTheGrace() {
        let stamped = GroupRootRecord(groupId: Self.groupId, firstEligibleAt: 1000)
        #expect(GroupRootPolicy.mintDue(stamped, ours: Self.ann, preferredMinter: nil, now: 1000 + Self.grace - 1) == nil)
        #expect(GroupRootPolicy.mintDue(stamped, ours: Self.ann, preferredMinter: nil, now: 1000 + Self.grace) == 1)
        let owed = Self.held(1, Self.cid, remintDueAt: 500)
        #expect(GroupRootPolicy.mintDue(owed, ours: Self.ann, preferredMinter: nil, now: 500) == nil)
        #expect(GroupRootPolicy.mintDue(owed, ours: Self.ann, preferredMinter: nil, now: 500 + Self.grace) == 2)
    }

    @Test func holdingARootWithNothingOwedMintsNothing() {
        #expect(GroupRootPolicy.mintDue(Self.held(1, Self.ann), ours: Self.ann, preferredMinter: Self.ann, now: 9_999_999) == nil)
    }

    @Test func aStampedDepartureRemintsTheNextVersionAtOnceForThePreferredAndAfterTheGraceForOthers() {
        let owed = Self.held(1, Self.cid, remintDueAt: 500)
        #expect(GroupRootPolicy.mintDue(owed, ours: Self.ann, preferredMinter: Self.ann, now: 500) == 2)
        #expect(GroupRootPolicy.mintDue(owed, ours: Self.bob, preferredMinter: Self.ann, now: 500) == nil)
        // The grace is what keeps a preferred minter that never comes back from freezing the rotation for good.
        #expect(GroupRootPolicy.mintDue(owed, ours: Self.bob, preferredMinter: Self.ann, now: 500 + Self.grace) == 2)
    }

    @Test func mintingStopsAtTheVersionCeiling() {
        let owed = Self.held(GroupRootPolicy.maxRootVersion, Self.ann, remintDueAt: 1)
        #expect(GroupRootPolicy.mintDue(owed, ours: Self.ann, preferredMinter: Self.ann, now: .max / 2) == nil)
        let below = Self.held(GroupRootPolicy.maxRootVersion - 1, Self.ann, remintDueAt: 1)
        #expect(GroupRootPolicy.mintDue(below, ours: Self.ann, preferredMinter: Self.ann, now: 1) == GroupRootPolicy.maxRootVersion)
    }

    // MARK: Adoption

    @Test func aStrictlyNewerWellFormedRootFromARosterMinterIsAdopted() {
        #expect(GroupRootPolicy.adoptable(Self.payload(2, Self.bob), foundingRoster: Self.roster, held: Self.held(1, Self.ann)))
        #expect(GroupRootPolicy.adoptable(Self.payload(1, Self.ann), foundingRoster: Self.roster, held: nil))
    }

    @Test func aMinterOutsideTheFoundingRosterIsRefused() {
        // Without this, a member would win every tie for good by naming a minter that sorts last and belongs to nobody.
        let stranger = Self.payload(1, "zzzzzzzzzzzzzzzzzzzzzzzzzz")
        #expect(!GroupRootPolicy.adoptable(stranger, foundingRoster: Self.roster, held: Self.held(1, Self.ann)))
    }

    @Test func aGriefMintPastTheCeilingOrTheJumpBoundIsRefused() {
        #expect(!GroupRootPolicy.adoptable(Self.payload(.max, Self.bob), foundingRoster: Self.roster, held: Self.held(1, Self.ann)))
        #expect(
            !GroupRootPolicy.adoptable(Self.payload(GroupRootPolicy.maxRootVersion + 1, Self.bob), foundingRoster: Self.roster, held: nil))
        #expect(
            !GroupRootPolicy.adoptable(
                Self.payload(GroupRootPolicy.maxRootVersionJump + 1, Self.bob), foundingRoster: Self.roster, held: nil))
        // A phone that missed every departure of a full roster still fits inside the jump bound.
        #expect(
            GroupRootPolicy.adoptable(Self.payload(GroupRootPolicy.maxRootVersionJump, Self.bob), foundingRoster: Self.roster, held: nil))
    }

    @Test func aMalformedRootIsRefused() {
        let held = Self.held(1, Self.ann)
        for count in [0, 16, 31, 33] {
            let short = Self.payload(2, Self.bob, root: [UInt8](repeating: 2, count: count))
            #expect(!GroupRootPolicy.adoptable(short, foundingRoster: Self.roster, held: held), "\(count) bytes")
        }
        #expect(!GroupRootPolicy.adoptable(Self.payload(0, Self.bob), foundingRoster: Self.roster, held: held))
        #expect(!GroupRootPolicy.adoptable(Self.payload(-1, Self.bob), foundingRoster: Self.roster, held: nil))
    }

    /// A row that holds only the grace clock holds version 0, whatever its version column says.
    @Test func aRowHoldingNoRootHoldsNothing() {
        let rootless = GroupRootRecord(groupId: Self.groupId, version: 9, minter: Self.cid, firstEligibleAt: 5)
        #expect(GroupRootPolicy.adoptable(Self.payload(1, Self.ann), foundingRoster: Self.roster, held: rootless))
        #expect(!GroupRootPolicy.adoptable(Self.payload(9, Self.ann), foundingRoster: Self.roster, held: rootless), "past the jump from 0")
    }

    // MARK: Rotation

    @Test func rotationRetiresTheOutgoingLineageIntoTheDrainAndDischargesTheObligation() {
        let before = Self.held(1, Self.ann, remintDueAt: 500, firstEligibleAt: 100)
        let after = GroupRootPolicy.rotated(
            before, groupId: Self.groupId, to: GroupRootPayload(root: Self.root(9), version: 2, minter: Self.bob), now: 1000)
        #expect(
            after
                == GroupRootRecord(
                    groupId: Self.groupId,
                    root: Self.root(9),
                    version: 2,
                    minter: Self.bob,
                    prevRoot: Self.root(1),
                    prevVersion: 1,
                    prevExpiresAt: 1000 + GroupRootPolicy.drainMilliseconds,
                    firstEligibleAt: 100,
                    remintDueAt: 0
                ))
    }

    @Test func aFirstMintHasNoLineageToDrain() {
        let fresh = GroupRootRecord(groupId: Self.groupId, firstEligibleAt: 7)
        let after = GroupRootPolicy.rotated(
            fresh, groupId: Self.groupId, to: GroupRootPayload(root: Self.root(9), version: 1, minter: Self.ann), now: 1000)
        #expect(after.prevRoot == nil && after.prevVersion == 0 && after.prevExpiresAt == 0 && after.firstEligibleAt == 7)
        let unseen = GroupRootPolicy.rotated(
            nil, groupId: Self.groupId, to: GroupRootPayload(root: Self.root(9), version: 1, minter: Self.ann), now: 1000)
        #expect(unseen.firstEligibleAt == 1000, "a fresh row starts its clock at the mint")
    }

    /// One lineage drains at a time: a second rotation inside the drain replaces the first's.
    @Test func aSecondRotationInsideTheDrainReplacesTheDrainingLineage() {
        let once = GroupRootPolicy.rotated(
            Self.held(1, Self.ann), groupId: Self.groupId, to: Self.payload(2, Self.bob), now: 10)
        let twice = GroupRootPolicy.rotated(
            once, groupId: Self.groupId, to: GroupRootPayload(root: Self.root(3), version: 3, minter: Self.cid), now: 20)
        #expect(twice.prevRoot == Self.root(2) && twice.prevVersion == 2 && twice.prevExpiresAt == 20 + GroupRootPolicy.drainMilliseconds)
    }

    // MARK: Convergence

    @Test func threeMembersThatAllMintVersionOneCollapseOntoTheLargestMinter() throws {
        // The grace damps this rather than forbidding it: every grace can end at once. Gossiping the newest each holds
        // ends on one lineage for everyone.
        var devices: [String: GroupRootRecord] = [:]
        for (index, id) in Self.rosterOrder.enumerated() {
            devices[id] = GroupRootPolicy.rotated(
                nil, groupId: Self.groupId, to: GroupRootPayload(root: Self.root(UInt8(index + 1)), version: 1, minter: id), now: 1000)
        }
        for _ in 0..<2 {
            for receiver in Self.rosterOrder {
                for sender in Self.rosterOrder {
                    let theirs = try #require(devices[sender])
                    let offered = Self.payload(theirs.version, theirs.minter, root: try #require(theirs.root))
                    if GroupRootPolicy.adoptable(offered, foundingRoster: Self.roster, held: devices[receiver]) {
                        devices[receiver] = GroupRootPolicy.rotated(
                            devices[receiver], groupId: Self.groupId, to: offered, now: 2000)
                    }
                }
            }
        }
        let winner = try #require(devices[Self.ann])
        #expect(winner.minter == Self.cid)
        for id in Self.rosterOrder {
            #expect(devices[id]?.minter == winner.minter && devices[id]?.root == winner.root)
        }
        // A further round changes nothing, so the gossip ends rather than oscillating.
        let again = Self.payload(winner.version, winner.minter, root: try #require(winner.root))
        #expect(!GroupRootPolicy.adoptable(again, foundingRoster: Self.roster, held: winner))
    }

    // MARK: This port's own

    /// The minter's order is Kotlin's `String` order, UTF-16 code units: U+FFFF is one unit, `FFFF`, and U+10000 two,
    /// `D800 DC00`, so U+FFFF sorts last there, where its UTF-8 bytes (`EF BF BF` against `F0 90 80 80`) sort first. An
    /// order by bytes would leave iPhones and Androids on two roots for good.
    @Test func theMinterSortsByUTF16CodeUnitsAsOnTheJVM() {
        let bmp = "\u{FFFF}"
        let astral = "\u{10000}"
        let founders = Set([bmp, astral].map(ExactKey.init))
        #expect(GroupRootPolicy.isNewer(version: 1, minter: bmp, than: Self.heldWith(astral)))
        #expect(!GroupRootPolicy.isNewer(version: 1, minter: astral, than: Self.heldWith(bmp)))
        #expect(GroupRootPolicy.adoptable(Self.payload(1, bmp), foundingRoster: founders, held: Self.heldWith(astral)))
        #expect(GroupRootPolicy.preferredMinter(createdBy: "gone", members: [bmp, astral]) == astral)
        #expect(GroupRootPolicy.preferredMinter(createdBy: "gone", members: [astral, bmp]) == astral)
    }

    /// Membership and equality compare bytes: a minter Swift calls equal to a member's id is not on the roster, and a
    /// creator Swift calls equal to a member is not the creator (ADR 2026-09.jc2x).
    @Test func membershipComparesBytes() {
        let kelvin = "\u{212A}aaa"
        let plain = "Kaaa"
        #expect(kelvin == plain, "Swift calls them equal")
        let founders = Set([plain].map(ExactKey.init))
        #expect(!GroupRootPolicy.adoptable(Self.payload(1, kelvin), foundingRoster: founders, held: nil))
        let preferred = GroupRootPolicy.preferredMinter(createdBy: kelvin, members: [plain, "zzz"])
        #expect(preferred.map(ExactKey.init) == ExactKey(plain), "the creator is not a member, so the smallest member mints")
        #expect(GroupRootPolicy.mintDue(nil, ours: kelvin, preferredMinter: plain, now: 0) == nil, "not the preferred minter")
    }

    /// Clocks at their limits answer and never trap: a stamp far after `now` has not waited, a `now` far after the stamp
    /// has, and a drain that would pass `Int64.max` ends there.
    @Test func clocksAtTheirLimitsNeverTrap() {
        let stamped = GroupRootRecord(groupId: Self.groupId, firstEligibleAt: .max)
        #expect(GroupRootPolicy.mintDue(stamped, ours: Self.bob, preferredMinter: Self.ann, now: .min) == nil)
        let early = GroupRootRecord(groupId: Self.groupId, firstEligibleAt: 1)
        #expect(GroupRootPolicy.mintDue(early, ours: Self.bob, preferredMinter: Self.ann, now: .max) == 1)
        #expect(
            GroupRootPolicy.mintDue(Self.held(.max, Self.ann, remintDueAt: 1), ours: Self.ann, preferredMinter: Self.ann, now: 2) == nil)
        let late = GroupRootPolicy.rotated(
            Self.held(1, Self.ann), groupId: Self.groupId, to: Self.payload(2, Self.bob), now: .max - 1)
        #expect(late.prevExpiresAt == .max)
        #expect(!GroupRootPolicy.adoptable(Self.payload(1, Self.bob), foundingRoster: Self.roster, held: Self.held(.max, Self.ann)))
    }

    static func heldWith(_ minter: String) -> GroupRootRecord {
        held(1, minter)
    }
}

// The vector replay, apart from the suite only to keep its body inside the lint's length.
extension GroupRootPolicyTests {
    /// Every root the `groupRoot` scenario's group-key DMs offer, adopted or refused through ``GroupRootPolicy/adoptable(_:foundingRoster:held:)``
    /// as Android's pipeline decided (`applies.groupRoot.adopted`), against the receiver's root before the step; an
    /// adoption then rotates into the root the step's `groupState.root` lists. Names map to the parties' node ids, so the
    /// tie between Alice's and Carol's v1 roots breaks by their ids, as on Android.
    @Test func theRatchetVectorsRootOffersAdoptAsAndroidDecided() throws {
        let scenario = try #require(RatchetVectors.file.group.first { $0.name == "groupRoot" })
        let nodeIds = scenario.parties.mapValues(\.nodeId)
        let rootsBySha = Dictionary(
            uniqueKeysWithValues: try (scenario.fixtures?.roots ?? []).map { fixture in
                let root = try #require(Hex.decode(fixture.root))
                return (Self.sha256Hex(root), root)
            })
        let founding = Set(try scenario.founders.map { ExactKey(try #require(nodeIds[$0])) })
        var holding: [String: RatchetVectors.GroupRootHeld] = [:]
        for fixture in scenario.fixtures?.roots ?? [] {
            let root = try #require(Hex.decode(fixture.root))
            holding[fixture.holder] = RatchetVectors.GroupRootHeld(
                version: fixture.version, minter: fixture.minter, rootSha256: Self.sha256Hex(root), prevVersion: 0, prevRootSha256: nil)
        }
        var offers = 0
        for step in scenario.steps {
            if let offer = step.applies?.groupRoot {
                offers += 1
                let held = try Self.record(holding[step.actor], roots: rootsBySha, nodeIds: nodeIds)
                let offered = GroupRootPayload(
                    root: try #require(rootsBySha[offer.rootSha256]), version: offer.version, minter: try #require(nodeIds[offer.minter]))
                #expect(
                    GroupRootPolicy.adoptable(offered, foundingRoster: founding, held: held) == offer.adopted, "step \(step.step)")
                if offer.adopted {
                    let after = GroupRootPolicy.rotated(
                        held, groupId: scenario.groupId, to: offered, now: step.now
                    )
                    #expect(Self.listed(after, nodeIds: nodeIds) == step.groupState.root, "step \(step.step)")
                }
            }
            holding[step.actor] = step.groupState.root
        }
        #expect(offers == 3, "the scenario's three offers: two adopted, one refused as older")
    }

    /// A listed root as the record its holder keeps.
    private static func record(
        _ listed: RatchetVectors.GroupRootHeld?, roots: [String: [UInt8]], nodeIds: [String: String]
    ) throws -> GroupRootRecord? {
        guard let listed else {
            return nil
        }
        let root: [UInt8] = try #require(roots[listed.rootSha256])
        let prevRoot: [UInt8]? = try listed.prevRootSha256.map { sha -> [UInt8] in try #require(roots[sha]) }
        return GroupRootRecord(
            groupId: "",
            root: root,
            version: listed.version,
            minter: try #require(nodeIds[listed.minter]),
            prevRoot: prevRoot,
            prevVersion: listed.prevVersion
        )
    }

    /// A record as a `groupState.root` lists it, by party name.
    private static func listed(_ record: GroupRootRecord, nodeIds: [String: String]) -> RatchetVectors.GroupRootHeld? {
        guard let root = record.root, let minter = nodeIds.first(where: { $0.value == record.minter })?.key else {
            return nil
        }
        return RatchetVectors.GroupRootHeld(
            version: record.version,
            minter: minter,
            rootSha256: sha256Hex(root),
            prevVersion: record.prevVersion,
            prevRootSha256: record.prevRoot.map(sha256Hex)
        )
    }

    private static func sha256Hex(_ bytes: [UInt8]) -> String {
        Hex.encode(Array(SHA256.hash(data: bytes)))
    }
}
