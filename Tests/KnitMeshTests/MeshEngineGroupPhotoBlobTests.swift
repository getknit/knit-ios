import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A group's photo's bytes (ADR 2026-11.ra3t, items 1 to 5; knit-next ADR 2026-09.nxcq): wanted, shown and kept only for an
/// accepted group we have not left, under a face's ceiling, with the far side's frames signed by ``TestPeer``s. The two
/// engines that pull it from each other are ``LinkPipeGroupPhotoTests``.
@Suite struct MeshEngineGroupPhotoBlobTests {
    let alice = TestPeer(seed: 1)
    let bob = TestPeer(seed: 2)
    let carol = TestPeer(seed: 3)
    let dave = TestPeer(seed: 4)
    let eve = TestPeer(seed: 5)
    let start = EngineFixture.start

    /// A JPEG's bytes, as far as anyone looks: its start marker and `tag`, so two tags are two photos.
    func jpeg(_ tag: UInt8, count: Int = 64) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xE0, tag] + [UInt8](repeating: tag, count: count)
    }

    /// Bob's group with us and Carol, deciding `photo` at `clock`.
    func group(_ photo: String?, clock: Int64? = nil, creator: TestPeer? = nil, with others: [TestPeer]? = nil) -> GroupInfo {
        var info = roster([bob, alice] + (others ?? [carol]), createdBy: creator ?? bob)
        info.photoHash = photo
        info.photoUpdatedAt = clock
        return info
    }

    /// `sender`'s roster frame carrying `info`.
    func update(_ info: GroupInfo, from sender: TestPeer, _ label: String, at sentAt: Int64) throws -> TestFrame {
        try sender.groupUpdate(info, id: frameIdOf(label), sentAt: sentAt)
    }

    /// Our engine, Bob and Carol pinned, and `accepted` the group's thread accepted by the user.
    func fixture(accepting info: GroupInfo?, stores: MeshStores = .inMemory()) throws -> EngineFixture {
        let fixture = EngineFixture(alice, stores: stores)
        try fixture.pin(bob)
        try fixture.pin(carol)
        try fixture.pin(dave)
        if let info {
            fixture.stores.conversations.accept(info.id)
        }
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        return fixture
    }

    /// The row `info` makes, deciding its photo at `start`, showing `shown`, left when `left` says so.
    func row(_ info: GroupInfo, shown: BlobHash? = nil, left: Bool = false) -> GroupRecord {
        GroupRecord(
            id: info.id,
            createdBy: info.createdBy,
            createdAt: 1,
            hasLeft: left,
            photoHash: info.photoHash,
            photoUpdatedAt: start,
            photoShownHash: shown,
            roster: info.members.map { GroupMember(nodeId: $0) }
        )
    }

    func hold(_ bytes: [UInt8], in fixture: EngineFixture) {
        #expect(fixture.stores.blobs.insert(bytes, hash: BlobHash(of: bytes), mime: "image/jpeg", storedAt: start))
    }

    func file(_ bytes: [UInt8], from peer: TestPeer) -> InboundFile {
        InboundFile(from: peer.nodeId, kind: .attachment, hash: BlobHash(of: bytes), mime: "image/jpeg", bytes: bytes)
    }

    func asked(_ fixture: EngineFixture, for hash: BlobHash) throws -> [NodeId?] {
        try fixture.transport.written(.blobRequest).filter { try BlobRequestContent(decoding: $0.envelope.payload).hash == hash.string }
            .map(\.to)
    }

    func shown(_ fixture: EngineFixture, _ info: GroupInfo) -> BlobHash? {
        fixture.stores.groups.group(info.id)?.photoShownHash
    }

    func photoLines(_ fixture: EngineFixture, _ info: GroupInfo) -> Int {
        fixture.stores.messages.messages(in: info.id).count { $0.kind == .groupPhoto }
    }

    // MARK: Deciding and landing

    /// An accepted group's new photo is wanted as a photo of the member whose frame decided it, and shown once it lands.
    @Test func anAcceptedGroupsDecidedPhotoIsWantedFromItsSenderAndShownOnArrival() throws {
        let photo = jpeg(1)
        let hash = BlobHash(of: photo)
        let info = group(hash.string, clock: start)
        let fixture = try fixture(accepting: info)
        fixture.link(bob)
        fixture.transport.clear()
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        #expect(fixture.engine.blobExchange.isWanted(hash) && fixture.engine.blobExchange.isPhotoOnly(hash))
        #expect(fixture.transport.photoOnly.contains(hash), "the links keep it to a face's ceiling")
        #expect(try asked(fixture, for: hash) == [bob.nodeId], "its sender first")
        #expect(shown(fixture, info) == nil)
        _ = fixture.engine.drainEvents()
        fixture.engine.receiveFile(file(photo, from: bob))
        #expect(shown(fixture, info) == hash && fixture.stores.blobs.contains(hash))
        #expect(fixture.engine.drainEvents().contains(.groupChanged(info.id)))
        #expect(fixture.log.all.contains { $0.hasPrefix("info mesh group \(info.id) shows its photo \(LinkManager.shown(hash.string))") })
        #expect(!fixture.log.all.contains { ($0.hasPrefix("warning ") || $0.hasPrefix("error ")) && $0.contains(info.id) })
    }

    /// Bytes already here, as a message's or a set of ours left them, show at once, with no want.
    @Test func heldBytesShowWhenTheFrameDecidesThem() throws {
        let photo = jpeg(1)
        let hash = BlobHash(of: photo)
        let info = group(hash.string, clock: start)
        let fixture = try fixture(accepting: info)
        hold(photo, in: fixture)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        #expect(shown(fixture, info) == hash && !fixture.engine.blobExchange.isWanted(hash))
    }

    /// The deciding frame's sender counts toward acceptance for the want (`settleGroupPhotoBlobs`), but the bytes it brings
    /// show only under the rows' acceptance, which counts no frame: shown at the accept, with no frame.
    @Test func theDecidingSenderCountsForTheWantAndTheRowsForTheShow() throws {
        let photo = jpeg(1)
        let hash = BlobHash(of: photo)
        let info = group(hash.string, clock: start)
        let fixture = try fixture(accepting: nil)
        fixture.befriend(bob)
        fixture.link(bob)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        #expect(fixture.engine.blobExchange.isWanted(hash), "Bob is a contact")
        fixture.engine.receiveFile(file(photo, from: bob))
        #expect(fixture.stores.blobs.contains(hash) && shown(fixture, info) == nil, "no row of Bob's accepts the group yet")
        #expect(!fixture.engine.blobsTheRowsName().contains(hash))
        fixture.engine.accept(info.id)
        #expect(shown(fixture, info) == hash && fixture.engine.blobsTheRowsName().contains(hash))
    }

    /// A stranger's group is a message request: its photo is neither wanted nor shown, and a file of it pushed unasked, at
    /// 8 MiB, is refused and never stored, whatever link brings it.
    @Test func aStrangersRequestGroupWantsNothingAndItsUnaskedPushIsRefused() throws {
        let huge = jpeg(9, count: FileIntake.maxFileBytes - 5)
        let hash = BlobHash(of: huge)
        let info = group(hash.string, clock: start, creator: dave, with: [dave])
        let fixture = try fixture(accepting: nil)
        fixture.link(dave)
        fixture.transport.clear()
        fixture.deliver(try dave.groupUpdate(info, id: frameIdOf("gu-dave"), sentAt: start), from: dave)
        #expect(fixture.stores.groups.group(info.id)?.photoHash == hash.string, "decided, as the roster carries it")
        #expect(!fixture.engine.blobExchange.isWanted(hash))
        #expect(try asked(fixture, for: hash).isEmpty)
        fixture.engine.rewantMissingBlobs(sparing: [])
        #expect(!fixture.engine.blobExchange.isWanted(hash), "nor at the re-arm")
        #expect(!fixture.engine.blobsTheRowsName().contains(hash), "a request names nothing")
        fixture.engine.receiveFile(file(huge, from: dave))
        #expect(!fixture.stores.blobs.contains(hash) && fixture.engine.filesRejected == 1)
        #expect(fixture.log.all.contains { $0.contains("from \(dave.nodeId) was not asked for; dropped") })
        #expect(shown(fixture, info) == nil)
    }

    /// A stranger's group decides H and a neighbour's ask brings it here as an echo: charged to the echo budget, never shown,
    /// and swept; once accepted before the sweep, named, kept and shown, with no group frame.
    @Test(arguments: [false, true])
    func anEchoOfARequestGroupsPhotoIsChargedAndSweptUntilAccepted(acceptsFirst: Bool) throws {
        let photo = jpeg(3)
        let hash = BlobHash(of: photo)
        let info = group(hash.string, clock: start, creator: dave, with: [dave])
        let fixture = try fixture(accepting: nil)
        fixture.link(carol, dave)
        fixture.deliver(try dave.groupUpdate(info, id: frameIdOf("gu-dave"), sentAt: start), from: dave)
        fixture.deliver(carol.blobRequest(for: hash.string, id: frameIdOf("breq-echo"), pull: 3), from: carol)
        #expect(fixture.engine.blobExchange.isEcho(hash))
        fixture.engine.receiveFile(file(photo, from: dave))
        #expect(fixture.stores.blobs.contains(hash) && shown(fixture, info) == nil)
        #expect(fixture.engine.blobExchange.echoBudget.heldForOthers == Int64(photo.count), "charged to the echo budget")
        if acceptsFirst {
            fixture.engine.accept(info.id)
            #expect(shown(fixture, info) == hash && fixture.engine.blobsTheRowsName().contains(hash))
        }
        fixture.clock.advance(BlobExchange.wantMilliseconds + 1)
        fixture.engine.sweepUnnamedBlobs(storedBefore: fixture.clock.wallMilliseconds() - BlobExchange.wantMilliseconds)
        #expect(fixture.stores.blobs.contains(hash) == acceptsFirst)
        #expect(shown(fixture, info) == (acceptsFirst ? hash : nil), "nothing moves the request's shown photo")
    }

    /// A stranger's group whose bytes were swept: the accept wants them, as a photo with no author.
    @Test func theAcceptWantsARequestGroupsPhoto() throws {
        let hash = BlobHash(of: jpeg(3))
        let info = group(hash.string, clock: start, creator: dave, with: [dave])
        let fixture = try fixture(accepting: nil)
        fixture.link(dave)
        fixture.deliver(try dave.groupUpdate(info, id: frameIdOf("gu-dave"), sentAt: start), from: dave)
        #expect(!fixture.engine.blobExchange.isWanted(hash))
        fixture.engine.accept(info.id)
        #expect(fixture.engine.blobExchange.isWanted(hash) && fixture.engine.blobExchange.isPhotoOnly(hash))
        #expect(fixture.engine.blobExchange.wants[hash]?.author == nil)
    }

    /// Bytes over a face's ceiling, held because a message names them: an accepted group deciding them shows nothing new,
    /// and the hash is refused as a photo, its bytes kept for the message.
    @Test func bytesOverTheCeilingAreNeverShownAndRefusedAsAPhoto() throws {
        let big = jpeg(5, count: FileIntake.maxAvatarBytes - 4)
        #expect(big.count == FileIntake.maxAvatarBytes + 1)
        let hash = BlobHash(of: big)
        let old = jpeg(6)
        let info = group(hash.string, clock: start + 10)
        let fixture = try fixture(accepting: info)
        hold(big, in: fixture)
        hold(old, in: fixture)
        fixture.befriend(carol)
        let post = ChatContent(body: "Look", attachmentHash: hash.string, attachmentMime: "image/jpeg")
        fixture.deliver(try carol.roomPost("Look", id: frameIdOf("post-big"), sentAt: start, content: post), from: carol)
        fixture.deliver(try update(group(nil), from: bob, "gu-0", at: start), from: bob)
        var held = try #require(fixture.stores.groups.group(info.id))
        held.photoShownHash = BlobHash(of: old)
        fixture.stores.groups.save(held)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start + 10), from: bob)
        #expect(shown(fixture, info) == BlobHash(of: old), "shown unchanged")
        #expect(fixture.engine.isRefusedPhoto(hash) && fixture.stores.blobs.contains(hash), "the message keeps its bytes")
        #expect(!fixture.engine.blobExchange.isWanted(hash))
        #expect(fixture.log.all.contains("info mesh photo \(LinkManager.shown(hash.string)) is over the photo's ceiling; not shown"))
        // Refused once: a re-assertion and the re-arm decline nothing again.
        let lines = fixture.log.all.count { $0.contains("is over the photo's ceiling; not shown") }
        fixture.deliver(try update(info, from: carol, "gu-2", at: start + 20), from: carol)
        fixture.engine.rewantMissingBlobs(sparing: [])
        #expect(fixture.log.all.count { $0.contains("is over the photo's ceiling; not shown") } == lines)
    }

    /// A shown photo found over the ceiling, as one shown before the ceiling was, is cleared at the sweep and let go.
    @Test func theSweepClearsAShownGroupPhotoOverTheCeiling() throws {
        let big = jpeg(5, count: FileIntake.maxAvatarBytes)
        let small = jpeg(6)
        let fixture = try fixture(accepting: nil)
        hold(big, in: fixture)
        hold(small, in: fixture)
        let over = group(BlobHash(of: big).string, clock: start)
        let fits = group(BlobHash(of: small).string, clock: start, with: [dave])
        for (info, bytes) in [(over, big), (fits, small)] {
            fixture.stores.groups.save(row(info, shown: BlobHash(of: bytes)))
        }
        fixture.stores.groups.save(row(group(nil, with: [eve])))
        fixture.engine.sweep()
        #expect(shown(fixture, over) == nil && !fixture.stores.blobs.contains(BlobHash(of: big)))
        #expect(shown(fixture, fits) == BlobHash(of: small), "within the ceiling, kept")
        #expect(fixture.engine.drainEvents().contains(.groupChanged(over.id)))
    }
}
