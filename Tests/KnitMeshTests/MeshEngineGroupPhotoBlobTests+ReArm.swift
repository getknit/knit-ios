import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

// The re-arm and the convergence of a group's photo, apart from the suite's body for its length.
extension MeshEngineGroupPhotoBlobTests {
    // MARK: The re-arm

    /// Bytes held but not shown, as an upgrade leaves a decided photo (v28's NULL), show at the re-arm and at the accept,
    /// with no group frame; and a decided photo not held is wanted at the first re-arm, over both store kinds.
    @Test(arguments: StoreKind.allCases)
    func theReArmShowsHeldBytesAndWantsMissingOnes(kind: StoreKind) throws {
        let directory = scratchDirectory("group-photo-rearm")
        defer { try? FileManager.default.removeItem(at: directory) }
        let stores = try kind.storesRefusingRows(blobs: directory, failures: ReportedFailures().record).0
        let heldPhoto = jpeg(1)
        let missing = BlobHash(of: jpeg(2))
        let accepted = group(BlobHash(of: heldPhoto).string, clock: start)
        let request = group(missing.string, clock: start, with: [dave])
        let twin = group(BlobHash(of: heldPhoto).string, clock: start, with: [carol, dave])
        let wanting = group(missing.string, clock: start, creator: carol, with: [carol, eve])
        // The rows as v28 leaves a v27 row with a decided photo: shown NULL.
        for info in [accepted, request, twin, wanting] {
            stores.groups.save(row(info))
        }
        let left = group(BlobHash(of: jpeg(7)).string, clock: start, with: [eve])
        stores.groups.save(row(left, left: true))
        let fixture = EngineFixture(alice, stores: stores, started: false)
        for info in [accepted, twin, wanting] {
            stores.conversations.accept(info.id)
        }
        stores.conversations.accept(left.id)
        hold(heldPhoto, in: fixture)
        fixture.engine.start()
        #expect(shown(fixture, accepted) == BlobHash(of: heldPhoto) && shown(fixture, twin) == BlobHash(of: heldPhoto))
        #expect(fixture.engine.blobExchange.isWanted(missing), "the accepted twin of the request wants it")
        #expect(fixture.engine.blobExchange.wanted.count == 1, "one want per hash, and none for a left group's")
        #expect(shown(fixture, request) == nil)
        let events = fixture.engine.drainEvents()
        #expect(events.contains(.groupChanged(accepted.id)) && events.contains(.groupChanged(twin.id)))
        // The request's held bytes show at its accept.
        hold(jpeg(2), in: fixture)
        fixture.engine.accept(request.id)
        #expect(shown(fixture, request) == missing)
    }

    /// A photo a message row wants already keeps that want: the group adds none, so its kind and deadline stand.
    @Test func aPhotoTheRowsWantIsLeftToTheirWant() throws {
        let hash = BlobHash(of: jpeg(4))
        let info = group(hash.string, clock: start)
        let fixture = try fixture(accepting: info)
        fixture.befriend(carol)
        let post = ChatContent(body: "Look", attachmentHash: hash.string, attachmentMime: "image/jpeg")
        fixture.deliver(try carol.roomPost("Look", id: frameIdOf("post-4"), sentAt: start, content: post), from: carol)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        fixture.engine.rewantMissingBlobs(sparing: [])
        #expect(fixture.engine.blobExchange.isWanted(hash) && !fixture.engine.blobExchange.isPhotoOnly(hash))
    }

    /// A want lost to a restart is wanted again from the row; then a member re-asserting the photo re-arms it with no line.
    @Test func aPullLostToARestartIsWantedAgainFromTheRowAndByAReassertion() throws {
        let hash = BlobHash(of: jpeg(1))
        let info = group(hash.string, clock: start)
        let stores = MeshStores.inMemory()
        let first = try fixture(accepting: info, stores: stores)
        first.deliver(try update(group(nil), from: bob, "gu-0", at: start), from: bob)
        first.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        #expect(first.engine.blobExchange.isWanted(hash) && photoLines(first, info) == 1)
        let again = EngineFixture(alice, stores: stores)
        #expect(again.engine.blobExchange.isWanted(hash), "the start's re-arm reads the row")
        // The want gone again, as the memo's 30 minutes take it: a re-assertion re-arms it, Carol, who asserts it, its author.
        _ = again.engine.blobExchange.obtained(hash, from: nil)
        #expect(!again.engine.blobExchange.isWanted(hash))
        again.deliver(try update(info, from: carol, "gu-2", at: start + 50), from: carol)
        #expect(again.engine.blobExchange.isWanted(hash) && again.engine.blobExchange.wants[hash]?.author == carol.nodeId)
        #expect(photoLines(again, info) == 1, "a re-assertion writes no line")
        // A want that stands is not stepped again by the next frame.
        let asks = try asked(again, for: hash).count
        again.deliver(try update(info, from: bob, "gu-3", at: start + 60), from: bob)
        #expect(try asked(again, for: hash).count == asks)
    }

    /// A landing after a newer photo was decided is not shown, and the replaced decided photo goes.
    @Test func aLateLandingAfterANewerDecisionIsNotShown() throws {
        let (first, second) = (jpeg(1), jpeg(2))
        let info = group(BlobHash(of: first).string, clock: start)
        let fixture = try fixture(accepting: info)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        fixture.deliver(try update(group(BlobHash(of: second).string, clock: start + 5), from: carol, "gu-2", at: start + 5), from: carol)
        #expect(fixture.engine.blobExchange.isWanted(BlobHash(of: second)))
        fixture.engine.receiveFile(file(first, from: bob))
        #expect(shown(fixture, info) == nil, "Bob's photo is no longer the group's")
        fixture.engine.receiveFile(file(second, from: carol))
        #expect(shown(fixture, info) == BlobHash(of: second))
        // A third photo, its bytes here: the shown one moves, and the one it replaced goes.
        let third = jpeg(3)
        hold(third, in: fixture)
        fixture.deliver(try update(group(BlobHash(of: third).string, clock: start + 9), from: bob, "gu-3", at: start + 9), from: bob)
        #expect(shown(fixture, info) == BlobHash(of: third) && !fixture.stores.blobs.contains(BlobHash(of: second)))
    }

    /// A member still pulling a new photo re-asserts it in every frame: those who show it already never switch back.
    @Test func aMemberStillPullingNeverSwitchesOthersBack() throws {
        let fixture = try fixture(accepting: nil)
        let ours = try #require(fixture.engine.createGroup(with: [bob, carol].map(\.nodeId)))
        let (old, new) = (jpeg(1), jpeg(2))
        _ = try #require(fixture.engine.setGroupPhoto(ours.id, jpeg: old))
        fixture.clock.advance(1000)
        let set = try #require(fixture.engine.setGroupPhoto(ours.id, jpeg: new))
        // Bob, who shows the old photo still, sends the decided pair; a stale build sends the old one at the new clock.
        var info = set.info
        fixture.deliver(try bob.groupUpdate(info, id: frameIdOf("gu-bob"), sentAt: start + 2000), from: bob)
        info.photoHash = BlobHash(of: old).string
        fixture.deliver(try carol.groupUpdate(info, id: frameIdOf("gu-carol"), sentAt: start + 2000), from: carol)
        let held = try #require(fixture.stores.groups.group(ours.id))
        #expect(held.photoHash == BlobHash(of: new).string && held.photoShownHash == BlobHash(of: new))
        #expect(!fixture.engine.blobExchange.isWanted(BlobHash(of: old)))
    }

    /// A `photoHash` that is not a ``BlobHash`` is repeated, never wanted, shown or named.
    @Test func aPhotoHashThatIsNotABlobHashIsNeverWanted() throws {
        let info = group("NOT-A-HASH", clock: start)
        let fixture = try fixture(accepting: info)
        fixture.link(bob)
        fixture.transport.clear()
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        fixture.engine.rewantMissingBlobs(sparing: [])
        #expect(fixture.stores.groups.group(info.id)?.photoHash == "NOT-A-HASH")
        #expect(fixture.engine.blobExchange.wanted.isEmpty && fixture.transport.written(.blobRequest).isEmpty)
        #expect(fixture.engine.groupPhotosTheRowsName().isEmpty)
    }
}
