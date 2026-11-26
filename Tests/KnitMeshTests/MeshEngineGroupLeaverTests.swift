import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A member who left changes neither a group's name nor its photo, by any frame carrying its roster, until a frame of their
/// own brings them back (knit-ios #62, knit-next #363; ``GroupRoster``'s rules are ``GroupRosterLeaverTests``).
@Suite struct MeshEngineGroupLeaverTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let start = EngineFixture.start

    /// Bob's accepted group named "Hikers", showing no photo, which Carol has left.
    private func carolsLeft() throws -> (EngineFixture, GroupInfo) {
        let fixture = EngineFixture(alice)
        try fixture.pin(bob)
        try fixture.pin(carol)
        let info = roster([bob, carol, alice], name: "Hikers", createdBy: bob)
        fixture.stores.conversations.accept(info.id)
        fixture.deliver(try bob.groupUpdate(info, id: frameIdOf("gu-1"), sentAt: start), from: bob)
        fixture.deliver(try carol.groupLeave(info.id, id: frameIdOf("leave-1"), sentAt: start + 10), from: carol)
        return (fixture, info)
    }

    /// `info`, a roster naming "Carol's", with `photo` decided at `clock`.
    private func edits(_ info: GroupInfo, _ photo: BlobHash, at clock: Int64) -> GroupInfo {
        var edited = info
        edited.name = "Carol's"
        edited.photoHash = photo.string
        edited.photoUpdatedAt = clock
        return edited
    }

    /// Whether the group still has the name and photo ``carolsLeft()`` gave it, with no line of a rename or a photo and
    /// `photos` unwanted. The group decides no photo, so nothing else is ever wanted.
    private func keepsNameAndPhoto(_ fixture: EngineFixture, _ info: GroupInfo, unwanted photos: [BlobHash]) throws {
        let group = try #require(fixture.stores.groups.group(info.id))
        #expect(group.name == "Hikers" && group.nameUpdatedAt == start)
        #expect(group.photoHash == nil && group.photoUpdatedAt == nil && group.photoShownHash == nil)
        #expect(group.departed == [carol.nodeId.string])
        let lines = fixture.stores.messages.messages(in: info.id)
        #expect(!lines.contains { $0.kind == .groupRenamed || $0.kind == .groupPhoto })
        #expect(!photos.contains { fixture.engine.blobExchange.isWanted($0) })
    }

    /// A member who left changes neither the name nor the photo until a frame of their own brings them back (knit-ios #62,
    /// knit-next #363), and that frame changes both.
    @Test func aMemberWhoLeftChangesNeitherNameNorPhotoUntilTheyRejoin() throws {
        let (fixture, info) = try carolsLeft()
        let carolsPhoto = BlobHash(of: [3, 3, 3])
        let gone = edits(roster([bob, alice], departed: [carol], createdBy: bob), carolsPhoto, at: start + 20)
        #expect(gone.id == info.id)
        fixture.deliver(try carol.groupUpdate(gone, id: frameIdOf("gu-2"), sentAt: start + 20), from: carol)
        try keepsNameAndPhoto(fixture, info, unwanted: [carolsPhoto])
        let back = edits(roster([bob, carol, alice], createdBy: bob), carolsPhoto, at: start + 40)
        fixture.deliver(try carol.groupUpdate(back, id: frameIdOf("gu-3"), sentAt: start + 40), from: carol)
        let rejoined = try #require(fixture.stores.groups.group(info.id))
        #expect(rejoined.name == "Carol's" && rejoined.nameUpdatedAt == start + 40)
        #expect(rejoined.photoHash == carolsPhoto.string && rejoined.photoUpdatedAt == start + 40 && rejoined.departed.isEmpty)
        let kinds = fixture.stores.messages.messages(in: info.id).map(\.kind)
        #expect(kinds.filter { $0 == .groupRenamed || $0 == .groupPhoto || $0 == .memberRejoined }.count == 3)
        #expect(fixture.engine.blobExchange.isWanted(carolsPhoto), "the rejoined member's photo is fetched")
    }

    /// The same holds for the roster a chat carries. Whether the chat itself is delivered is not this rule's.
    @Test func aMemberWhoLeftChangesNeitherNameNorPhotoByAChat() throws {
        let (fixture, info) = try carolsLeft()
        let photo = BlobHash(of: [4, 4, 4])
        let chat = edits(roster([bob, alice], departed: [carol], createdBy: bob), photo, at: start + 30)
        fixture.deliver(
            try carol.groupMessage("Still here", in: chat, to: [alice, bob], id: frameIdOf("gm-1"), sentAt: start + 30), from: carol)
        try keepsNameAndPhoto(fixture, info, unwanted: [photo])
    }

    /// Her frame re-arms the pull of the photo the group decided and does not show yet, as any frame carrying no photo
    /// does, and never wants her own (`aDepartedMembersUpdateReArmsTheHeldPhotosPullAndNotItsOwn` in knit-next).
    @Test func aLeaversFrameReArmsTheHeldPhotosPullAndNotItsOwn() throws {
        let (fixture, info) = try carolsLeft()
        let heldPhoto = BlobHash(of: [1, 1, 1])
        var decided = try #require(fixture.stores.groups.group(info.id))
        decided.photoHash = heldPhoto.string
        decided.photoUpdatedAt = start
        fixture.stores.groups.save(decided)
        #expect(!fixture.engine.blobExchange.isWanted(heldPhoto), "no want stands before her frame")
        let carolsPhoto = BlobHash(of: [3, 3, 3])
        let gone = edits(roster([bob, alice], departed: [carol], createdBy: bob), carolsPhoto, at: start + 20)
        fixture.deliver(try carol.groupUpdate(gone, id: frameIdOf("gu-2"), sentAt: start + 20), from: carol)
        let group = try #require(fixture.stores.groups.group(info.id))
        #expect(group.photoHash == heldPhoto.string && group.photoUpdatedAt == start && group.photoShownHash == nil)
        #expect(!fixture.stores.messages.messages(in: info.id).contains { $0.kind == .groupPhoto })
        #expect(fixture.engine.blobExchange.isWanted(heldPhoto), "the held decided photo's pull is re-armed")
        #expect(!fixture.engine.blobExchange.isWanted(carolsPhoto))
    }

    // MARK: The seed and the replay

    /// A departed sender's seed reaches `reconcile` through the seed's own door, since a departed sender's seed awaits its
    /// roster (`GroupRatchetInbound.awaitsRoster`). Re-served from before her leave, it names the group anew, and the name
    /// stands, the seed parked as before (`aReServedPreLeaveSeedNamingTheGroupAnewLeavesTheName` in knit-next). A seed's
    /// roster never carries a photo (``GroupKeyPayload/group``), so only the name is tried.
    @Test func aReServedPreLeaveSeedNamingTheGroupAnewLeavesTheName() throws {
        let fixture = try EngineFixture.ratcheting(alice)
        let android = try AndroidPeer(carol)
        try fixture.pin(android)
        let info = fixture.holdGroup(with: [carol])
        var named = try #require(fixture.stores.groups.group(info.id))
        named.name = "Hikers"
        named.nameUpdatedAt = 2
        fixture.stores.groups.save(named)
        try fixture.depart(carol, from: info, at: start + 10)
        var renamed = info
        renamed.name = "Carol's"
        let seed = try GroupFormAuthor(android, in: info.id).seedDm(
            to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("seed-renamed"), sentAt: start + 8, roster: renamed)
        fixture.deliver(seed, from: android)
        let group = try #require(fixture.stores.groups.group(info.id))
        #expect(group.name == "Hikers" && group.nameUpdatedAt == 2)
        #expect(!fixture.stores.messages.messages(in: info.id).contains { $0.kind == .groupRenamed })
        #expect(group.departed == [carol.nodeId.string])
        #expect(fixture.engine.groupCounts == RatchetGroupCounts(groupSeedsHeld: 1), "parked for her rejoin, as before")
    }

    /// Her `groupupdate` from before her leave, held in our custody with no verdict applied (as a failed unit leaves it),
    /// comes back at the start's replay, where ties keep the row: it changes neither the name nor the decided photo, and
    /// wants nothing of its own. The held decided photo, not shown yet, is wanted after the start as before, and held back
    /// while the group is a request. Custody never holds a frame of hers listing her under `departed`: its group gate takes
    /// only a sender the frame lists as a member (`CustodyRules.carriesGroup`), so a frame of hers that replays and is not
    /// current is one from before the leave.
    @Test(arguments: [true, false])
    func aLeaversFrameReplayedFromCustodyChangesNeitherNameNorPhoto(accepted: Bool) throws {
        let stores = MeshStores.inMemory()
        let first = EngineFixture(alice, stores: stores)
        try first.pin(bob)
        try first.pin(carol)
        let info = first.holdGroup(with: [bob, carol])
        let heldPhoto = BlobHash(of: [1, 1, 1])
        var decided = try #require(stores.groups.group(info.id))
        decided.name = "Hikers"
        decided.nameUpdatedAt = start
        decided.photoHash = heldPhoto.string
        decided.photoUpdatedAt = start
        stores.groups.save(decided)
        if accepted {
            stores.conversations.accept(info.id)
        }
        try first.depart(carol, from: info, at: start + 10)
        let carolsPhoto = BlobHash(of: [3, 3, 3])
        let early = edits(info, carolsPhoto, at: start + 5)
        let frame = try carol.groupUpdate(early, id: frameIdOf("gu-early"), sentAt: start + 5)
        let carried = CarriedFrame(envelope: frame.envelope, sig: frame.wire.sig, signed: frame.wire.signed)
        stores.custody.store(carried, origin: .relayed, now: start + 5)
        #expect(stores.custody.contains(frameIdOf("gu-early")))
        #expect(!first.engine.blobExchange.isWanted(heldPhoto), "no want stands before the replay")
        let restarted = EngineFixture(alice, stores: stores, wall: start + 60_000, seed: 9)
        let group = try #require(stores.groups.group(info.id))
        #expect(group.name == "Hikers" && group.nameUpdatedAt == start)
        #expect(group.photoHash == heldPhoto.string && group.photoUpdatedAt == start && group.photoShownHash == nil)
        #expect(group.departed == [carol.nodeId.string])
        #expect(!stores.messages.messages(in: info.id).contains { $0.kind == .groupRenamed || $0.kind == .groupPhoto })
        #expect(!restarted.engine.blobExchange.isWanted(carolsPhoto))
        #expect(restarted.engine.blobExchange.isWanted(heldPhoto) == accepted)
    }
}
