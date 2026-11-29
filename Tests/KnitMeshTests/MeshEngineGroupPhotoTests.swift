import Foundation
import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Setting a group's photo (ADR 2026-11.ra3t; `GroupDetailsViewModel.confirmGroupPhoto` and `MeshManager.sendGroupUpdate`
/// at knit-next `f018bc8ce`): one store unit, then one `groupupdate`, and where this port differs from Kotlin: the unit
/// fails closed, the clock passes the held one, and a request group, oversized bytes and anything but a JPEG are refused.
@Suite struct MeshEngineGroupPhotoTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let start = EngineFixture.start

    /// A JPEG's bytes, as far as the engine looks: its start marker and `tag`, so two tags are two photos.
    private func jpeg(_ tag: UInt8) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xE0, tag] + [UInt8](repeating: tag, count: 64)
    }

    /// A group we made with Bob and Carol, so it is accepted: our own created line is a row we wrote in it.
    private func ourGroup(_ fixture: EngineFixture) throws -> GroupRecord {
        let group = try #require(fixture.engine.createGroup(with: [bob.nodeId, carol.nodeId]))
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        return group
    }

    private func photoLines(_ fixture: EngineFixture, _ groupId: String) -> [MessageRecord] {
        fixture.stores.messages.messages(in: groupId).filter { $0.kind == .groupPhoto }
    }

    @Test func aSetKeepsDecidesAndShowsThePhotoThenFloodsOneGroupUpdate() throws {
        let fixture = EngineFixture(alice)
        let group = try ourGroup(fixture)
        let bytes = jpeg(1)
        let hash = BlobHash(of: bytes)
        let set = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: bytes))
        #expect(set.photoHash == hash.string && set.photoShownHash == hash && set.photoUpdatedAt == start)
        #expect(fixture.stores.groups.group(group.id) == set)
        #expect(fixture.stores.blobs.bytes(of: hash) == bytes && fixture.stores.blobs.mime(of: hash) == "image/jpeg")
        let updates = fixture.transport.written(.groupUpdate)
        #expect(updates.count == 1 && fixture.transport.written.count == 1, "one frame on the air, and no push of the bytes")
        let update = try #require(updates.first)
        #expect(update.envelope.group == set.info && update.envelope.payload.isEmpty && update.envelope.sentAt == start)
        #expect(update.envelope.group?.photoHash == hash.string && update.envelope.group?.photoUpdatedAt == start)
        #expect(update.wire.relay && fixture.stores.custody.contains(update.envelope.id))
        #expect(photoLines(fixture, group.id).isEmpty, "only receivers write a line")
        #expect(fixture.engine.drainEvents() == [.groupChanged(group.id)])
        #expect(!fixture.log.all.contains { $0.hasPrefix("warning ") || $0.hasPrefix("error ") })
    }

    /// Item 8: a photo decided by a member whose clock runs ahead still loses to ours, where Kotlin's `now` would lose.
    @Test func ourClockPassesTheHeldPhotosClock() throws {
        let fixture = EngineFixture(alice)
        var group = try ourGroup(fixture)
        group.photoHash = BlobHash(of: jpeg(9)).string
        group.photoUpdatedAt = start + 240_000
        fixture.stores.groups.save(group)
        let set = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(set.photoUpdatedAt == start + 240_001)
        #expect(fixture.transport.written(.groupUpdate).first?.envelope.sentAt == start, "the frame keeps our clock")
    }

    @Test func thePhotoAlreadyDecidedChangesAndSendsNothing() throws {
        let fixture = EngineFixture(alice)
        let group = try ourGroup(fixture)
        let set = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        fixture.clock.advance(5000)
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)) == set)
        #expect(fixture.stores.groups.group(group.id) == set && fixture.transport.written.isEmpty)
        #expect(fixture.engine.drainEvents().isEmpty)
    }

    /// The photo already decided but not yet shown, nothing drawn or an older photo drawn, picked again: shown at once
    /// from our own bytes, its clock kept and nothing sent, since every receiver's `photoWins` refuses the same hash.
    @Test(arguments: [false, true])
    func aDecidedPhotoNotYetShownIsShownFromOurPickAndNothingIsSent(showingOlder: Bool) throws {
        let fixture = EngineFixture(alice)
        var group = try ourGroup(fixture)
        let older = jpeg(8)
        if showingOlder {
            fixture.stores.blobs.insert(older, hash: BlobHash(of: older), mime: "image/jpeg", storedAt: start)
            group.photoShownHash = BlobHash(of: older)
        }
        let hash = BlobHash(of: jpeg(1))
        group.photoHash = hash.string
        group.photoUpdatedAt = start + 500
        fixture.stores.groups.save(group)
        let shown = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(shown.photoShownHash == hash && shown.photoHash == hash.string && shown.photoUpdatedAt == start + 500)
        #expect(fixture.stores.groups.group(group.id) == shown && fixture.stores.blobs.contains(hash))
        #expect(fixture.transport.written.isEmpty, "a same hash moves no receiver")
        #expect(!fixture.stores.blobs.contains(BlobHash(of: older)), "the photo it stopped showing goes")
        #expect(fixture.engine.drainEvents() == [.groupChanged(group.id)])
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)) == shown, "decided and shown: unchanged")
        #expect(fixture.engine.drainEvents().isEmpty && fixture.transport.written.isEmpty)
    }

    /// A request group's decided photo is never shown from our pick: no rows name it there, so it would be swept.
    @Test func aRequestsDecidedPhotoIsNotShownFromOurPick() throws {
        let fixture = EngineFixture(alice)
        let info = fixture.holdGroup(with: [bob])
        var group = try #require(fixture.stores.groups.group(info.id))
        group.photoHash = BlobHash(of: jpeg(1)).string
        group.photoUpdatedAt = start
        fixture.stores.groups.save(group)
        #expect(fixture.engine.setGroupPhoto(info.id, jpeg: jpeg(1)) == nil)
        #expect(fixture.stores.groups.group(info.id) == group && !fixture.stores.blobs.contains(BlobHash(of: jpeg(1))))
        #expect(fixture.transport.written.isEmpty && fixture.engine.drainEvents().isEmpty)
    }

    /// Top-level only: inside another unit its writes join that unit, and nothing is sent, released or announced.
    @Test func aSetInsideAnotherUnitSendsNothing() throws {
        let fixture = EngineFixture(alice)
        let group = try ourGroup(fixture)
        let outer = fixture.stores.transactor.atomically { () -> GroupRecord?? in
            fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1))
        }
        guard case .committed(let answer) = outer else {
            Issue.record("expected the outer unit to commit, got \(outer)")
            return
        }
        #expect(answer == .some(nil) && fixture.transport.written.isEmpty && fixture.engine.drainEvents().isEmpty)
        #expect(
            fixture.log.all.contains("warning mesh set a group's photo inside a store unit: nothing sent, the outer unit keeps its writes"))
        #expect(!fixture.log.all.contains { $0.contains("a store failed") })
    }

    @Test func aSetGoesNowhereItCannot() throws {
        let fixture = EngineFixture(alice)
        let request = fixture.holdGroup(with: [bob])
        #expect(fixture.engine.setGroupPhoto(request.id, jpeg: jpeg(1)) == nil, "a request: its rows would name no photo")
        #expect(fixture.engine.setGroupPhoto("g-unknown", jpeg: jpeg(1)) == nil)
        let group = try ourGroup(fixture)
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: [0x89, 0x50, 0x4E, 0x47] + jpeg(1)) == nil, "not a JPEG")
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: []) == nil)
        let over = jpeg(1) + [UInt8](repeating: 0, count: FileIntake.maxAvatarBytes)
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: over) == nil, "over the face ceiling")
        let ceiling = [0xFF, 0xD8] + [UInt8](repeating: 0, count: FileIntake.maxAvatarBytes - 2)
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: ceiling) != nil, "at the ceiling itself")
        fixture.transport.clear()
        #expect(fixture.engine.leaveGroup(group.id))
        fixture.transport.clear()
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(2)) == nil, "a group we left")
        #expect(fixture.transport.written.isEmpty)
        for refused in [jpeg(1), over, jpeg(2)] {
            #expect(!fixture.stores.blobs.contains(BlobHash(of: refused)), "no bytes kept for a refusal")
        }
        #expect(fixture.stores.groups.group(request.id)?.photoHash == nil)
    }

    /// Item 7: a unit that fails leaves the old photo decided, no bytes kept and nothing on the air, over both store kinds.
    @Test(arguments: StoreKind.allCases)
    func aFailedUnitPutsNothingOnTheAirAndKeepsTheOldPhoto(kind: StoreKind) throws {
        let directory = scratchDirectory("group-photo-unit-fails")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try kind.storesRefusingConversationReads(blobs: directory, failures: ReportedFailures().record)
        let fixture = EngineFixture(alice, stores: stores)
        let group = try ourGroup(fixture)
        let old = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        refusing.failsReads = true
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(2)) == nil)
        refusing.failsReads = false
        #expect(fixture.stores.groups.group(group.id) == old)
        #expect(!fixture.stores.blobs.contains(BlobHash(of: jpeg(2))) && fixture.stores.blobs.contains(BlobHash(of: jpeg(1))))
        #expect(fixture.transport.written.isEmpty && fixture.engine.drainEvents().isEmpty)
        let warning = try #require(fixture.log.all.first { $0.hasPrefix("warning ") })
        #expect(warning == "warning mesh left a group's photo as it was: a store failed")
        #expect(!warning.contains(group.id) && !warning.contains(LinkManager.shown(BlobHash(of: jpeg(2)).string)))
    }

    /// The same with the row's save refused, after the bytes went in: the unit takes the bytes' row back with it.
    @Test(arguments: StoreKind.allCases)
    func aRefusedSaveTakesTheBytesBackAndSendsNothing(kind: StoreKind) throws {
        let directory = scratchDirectory("group-photo-save-refused")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (base, _) = try kind.storesRefusingRows(blobs: directory, failures: ReportedFailures().record)
        let groups = RefusingGroupSaves(base.groups, transactor: base.transactor)
        let stores = MeshStores(
            custody: base.custody,
            peers: base.peers,
            messages: base.messages,
            conversations: base.conversations,
            blocks: base.blocks,
            groups: groups,
            ownProfile: base.ownProfile,
            blobs: base.blobs,
            ratchet: base.ratchet,
            groupRatchet: base.groupRatchet,
            groupRoots: base.groupRoots,
            presenceKeys: base.presenceKeys,
            spoolMiner: base.spoolMiner,
            contactRequests: base.contactRequests,
            intros: base.intros,
            transactor: base.transactor
        )
        let fixture = EngineFixture(alice, stores: stores)
        let group = try ourGroup(fixture)
        groups.refusesSaves = true
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)) == nil)
        groups.refusesSaves = false
        #expect(fixture.stores.groups.group(group.id) == group && !fixture.stores.blobs.contains(BlobHash(of: jpeg(1))))
        #expect(fixture.transport.written.isEmpty && fixture.engine.drainEvents().isEmpty)
        #expect(fixture.log.all.contains("warning mesh left a group's photo as it was: a store failed"))
    }

    /// Inside a unit a blob store's `false` may only mean doing nothing: bytes that did not go in abandon the set.
    @Test func bytesThatWereNotKeptAbandonTheSet() throws {
        let memory = MeshStores.inMemory()
        let stores = MeshStores(
            custody: memory.custody,
            peers: memory.peers,
            messages: memory.messages,
            conversations: memory.conversations,
            blocks: memory.blocks,
            groups: memory.groups,
            ownProfile: memory.ownProfile,
            blobs: FullBlobStore(),
            ratchet: memory.ratchet,
            groupRatchet: memory.groupRatchet,
            groupRoots: memory.groupRoots,
            presenceKeys: memory.presenceKeys,
            spoolMiner: memory.spoolMiner,
            contactRequests: memory.contactRequests,
            intros: memory.intros,
            transactor: memory.transactor
        )
        let fixture = EngineFixture(alice, stores: stores)
        let group = try ourGroup(fixture)
        #expect(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)) == nil)
        #expect(fixture.stores.groups.group(group.id) == group && fixture.transport.written.isEmpty)
        #expect(fixture.log.all.contains("warning mesh left a group's photo as it was: its bytes were not kept"))
    }

    /// The photos the row stops naming go once the unit commits, decided and shown alike, and the new one stays.
    @Test func theReplacedPhotosAreReleasedAndTheNewOneKept() throws {
        let fixture = EngineFixture(alice)
        var group = try ourGroup(fixture)
        let (decided, shown) = (jpeg(7), jpeg(8))
        for bytes in [decided, shown] {
            fixture.stores.blobs.insert(bytes, hash: BlobHash(of: bytes), mime: "image/jpeg", storedAt: start)
        }
        group.photoHash = BlobHash(of: decided).string
        group.photoUpdatedAt = start - 1
        group.photoShownHash = BlobHash(of: shown)
        fixture.stores.groups.save(group)
        let set = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(!fixture.stores.blobs.contains(BlobHash(of: decided)) && !fixture.stores.blobs.contains(BlobHash(of: shown)))
        #expect(fixture.stores.blobs.contains(BlobHash(of: jpeg(1))) && set.photoShownHash == BlobHash(of: jpeg(1)))
        let again = try #require(fixture.engine.setGroupPhoto(group.id, jpeg: jpeg(2)))
        #expect(!fixture.stores.blobs.contains(BlobHash(of: jpeg(1))) && fixture.stores.blobs.contains(BlobHash(of: jpeg(2))))
        #expect(again.photoHash == BlobHash(of: jpeg(2)).string && again.photoUpdatedAt == start + 1, "past the held clock")
    }

    /// Two engines: Alice sets the photo, Bob decides it from her frame and writes the line credited to her, and Alice
    /// writes none (ADR 2026-11.ra3t).
    @Test func aMemberDecidesAnotherMembersSetAndWritesTheLine() throws {
        let lab = EngineLab([EngineFixture(alice, seed: 11), EngineFixture(bob, seed: 12)])
        lab.link(0, 1)
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        let group = try #require(lab[0].engine.createGroup(with: [bob.nodeId, carol.nodeId]))
        #expect(lab[0].engine.renameGroup(group.id, to: "Hikers") != nil)
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        let pinned = try #require(lab[1].stores.groups.group(group.id), "Bob holds the group from the rename")
        #expect(pinned.photoHash == nil)
        lab.advance(1000)
        let set = try #require(lab[0].engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        let decided = try #require(lab[1].stores.groups.group(group.id))
        let hash = BlobHash(of: jpeg(1))
        #expect(decided.photoHash == hash.string && decided.photoUpdatedAt == set.photoUpdatedAt)
        #expect(decided.photoShownHash == nil, "Bob shows it only once the bytes are his")
        let lines = photoLines(lab[1], group.id)
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        #expect(line.id == "gphoto:\(group.id):\(hash)" && line.senderId == alice.nodeId && line.body.isEmpty)
        let update = try #require(lab[0].transport.written(.groupUpdate).last)
        #expect(line.sentAt == update.envelope.sentAt, "the frame's clock")
        #expect(photoLines(lab[0], group.id).isEmpty, "the setter writes no line")
    }
}

/// A blob store that keeps nothing, as a full disk keeps nothing.
private final class FullBlobStore: BlobStore {
    func contains(_: BlobHash) -> Bool { false }
    func held(among _: Set<BlobHash>) -> Set<BlobHash> { [] }
    func mime(of _: BlobHash) -> String? { nil }
    func size(of _: BlobHash) -> Int? { nil }
    func read(_: BlobHash, offset _: Int, count _: Int) -> [UInt8]? { nil }
    func bytes(of _: BlobHash) -> [UInt8]? { nil }
    func insert(_: [UInt8], hash _: BlobHash, mime _: String, storedAt _: Int64) -> Bool { false }
    func remove(_: BlobHash) {
        // Nothing is held.
    }
    func allHashes() -> [BlobHash] { [] }
    func hashes(storedBefore _: Int64) -> [BlobHash] { [] }
    func totalBytes(among _: Set<BlobHash>) -> Int { 0 }
}

/// A group store whose save is refused when told to, failing the store unit it runs in, as a full disk fails it: a memory
/// unit is told so, and the database is handed a roster SQLite refuses.
private final class RefusingGroupSaves: GroupStore {
    private let held: any GroupStore
    private let transactor: any StoreTransactor
    private let refusing = Lock(false)

    init(_ held: any GroupStore, transactor: any StoreTransactor) {
        self.held = held
        self.transactor = transactor
    }

    var refusesSaves: Bool {
        get { refusing.withLock { $0 } }
        set { refusing.withLock { $0 = newValue } }
    }

    func group(_ id: String) -> GroupRecord? { held.group(id) }
    func groups() -> [GroupRecord] { held.groups() }

    func save(_ group: GroupRecord) {
        guard refusesSaves else {
            held.save(group)
            return
        }
        if let memory = transactor as? MemoryTransactor {
            memory.failCurrentUnit()
        } else {
            // A roster naming a member twice breaks its key: the write SQLite refuses, inside the open unit.
            let member = GroupMember(nodeId: "refused")
            held.save(GroupRecord(id: "g-refused", createdBy: "refused", createdAt: 1, roster: [member, member]))
        }
    }
}
