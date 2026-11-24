import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

// What keeps a group's photo, and what must not withdraw its want, apart from the suite's body for its length.
extension MeshEngineGroupPhotoBlobTests {
    // MARK: Keeping

    /// Our own set photo is named, so neither the start's sweep nor one of every age takes it; a left group names nothing.
    @Test func ourSetPhotoSurvivesEverySweepUntilWeLeave() throws {
        let stores = MeshStores.inMemory()
        let fixture = EngineFixture(alice, stores: stores)
        let ours = try #require(fixture.engine.createGroup(with: [bob, carol].map(\.nodeId)))
        let hash = BlobHash(of: jpeg(1))
        _ = try #require(fixture.engine.setGroupPhoto(ours.id, jpeg: jpeg(1)))
        fixture.engine.sweepUnnamedBlobs(storedBefore: nil)
        #expect(stores.blobs.contains(hash))
        _ = EngineFixture(alice, stores: stores)
        #expect(stores.blobs.contains(hash), "the start's sweep")
        #expect(fixture.engine.leaveGroup(ours.id))
        fixture.engine.sweepUnnamedBlobs(storedBefore: nil)
        #expect(!stores.blobs.contains(hash), "a left group names nothing")
    }

    /// Naming follows a peer's photo's rule: an unheld hash refused this session names nothing, held bytes within the
    /// ceiling name it whatever the session refused.
    @Test func naming() throws {
        let hash = BlobHash(of: jpeg(1))
        let info = group(hash.string, clock: start)
        let fixture = try fixture(accepting: info)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        #expect(fixture.engine.groupPhotosTheRowsName() == [hash], "decided, not held, not refused")
        fixture.engine.blobExchange.refusePhoto(hash)
        #expect(fixture.engine.groupPhotosTheRowsName().isEmpty)
        hold(jpeg(1), in: fixture)
        #expect(fixture.engine.groupPhotosTheRowsName() == [hash])
    }

    // MARK: Collisions

    /// A blocked person's row advertising the hash an accepted group decides: the group's want is never withdrawn, so it is
    /// neither cancelled nor asked again at each re-arm.
    @Test func aBlockedPersonsPhotoNeverWithdrawsAGroupsWant() throws {
        let hash = BlobHash(of: jpeg(1))
        let info = group(hash.string, clock: start)
        let fixture = try fixture(accepting: info)
        fixture.link(bob, capabilities: Capabilities.local.union(.blobHave))
        fixture.deliver(try dave.profile(version: 5, publishedAt: start + 5, avatarHash: hash.string), from: dave)
        fixture.engine.block(dave.nodeId)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        #expect(fixture.engine.blobExchange.isWanted(hash))
        for _ in 0..<3 {
            fixture.engine.rewantMissingBlobs(sparing: [])
        }
        #expect(fixture.engine.blobExchange.isWanted(hash))
        #expect(fixture.transport.written(.blobCancel).isEmpty)
        #expect(!fixture.log.all.contains { $0.contains("want withdrawn (someone blocked)") })
    }

    /// A store unit that fails shows nothing, and the next re-arm reads the row again.
    @Test func aShowWhoseUnitFailsShowsNothingUntilTheNextReArm() throws {
        let directory = scratchDirectory("group-photo-show-fails")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try StoreKind.memory.storesRefusingConversationReads(blobs: directory, failures: ReportedFailures().record)
        let photo = jpeg(1)
        let info = group(BlobHash(of: photo).string, clock: start)
        let fixture = try fixture(accepting: info, stores: stores)
        fixture.deliver(try update(info, from: bob, "gu-1", at: start), from: bob)
        refusing.failsReads = true
        fixture.engine.receiveFile(file(photo, from: bob))
        refusing.failsReads = false
        #expect(shown(fixture, info) == nil && fixture.stores.blobs.contains(BlobHash(of: photo)))
        fixture.engine.rewantMissingBlobs(sparing: [])
        #expect(shown(fixture, info) == BlobHash(of: photo))
    }

    /// A group accepted only through a poster we later blocked is a request again for its photo: a newer photo is neither
    /// wanted nor shown, though its blocked poster still counts for what the rows name.
    @Test func aGroupAcceptedOnlyThroughABlockedPosterNeitherFetchesNorShows() throws {
        let (first, second) = (BlobHash(of: jpeg(1)), jpeg(2))
        let fixture = try fixture(accepting: nil)
        fixture.befriend(bob)
        let info = group(nil)
        fixture.deliver(try bob.groupMessage("Hi", in: info, to: [alice, carol], id: frameIdOf("gm-bob"), sentAt: start), from: bob)
        fixture.deliver(try update(group(first.string, clock: start + 1), from: carol, "gu-1", at: start + 1), from: carol)
        #expect(fixture.engine.blobExchange.isWanted(first), "accepted through Bob's post")
        fixture.engine.block(bob.nodeId)
        let hash = BlobHash(of: second)
        fixture.deliver(try update(group(hash.string, clock: start + 2), from: carol, "gu-2", at: start + 2), from: carol)
        fixture.engine.rewantMissingBlobs(sparing: [])
        #expect(!fixture.engine.blobExchange.isWanted(hash))
        hold(second, in: fixture)
        fixture.engine.rewantMissingBlobs(sparing: [])
        fixture.engine.receiveFile(file(second, from: carol))
        #expect(shown(fixture, info) == nil)
        #expect(fixture.engine.blobsTheRowsName().contains(hash), "a block never sweeps a thread's photos")
    }

    /// Two engines: Bob decides Alice's photo without its bytes and picks the same photo himself. His re-pick shows it,
    /// puts nothing on the air, and moves nothing at Alice's; later roster frames either way leave both deciding and showing it.
    @Test func aRepickOfADecidedPhotoWithoutItsBytesSendsNothing() throws {
        let lab = EngineLab([EngineFixture(alice, seed: 11), EngineFixture(bob, seed: 12)])
        lab.link(0, 1)
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        let made = try #require(lab[0].engine.createGroup(with: [bob.nodeId, carol.nodeId]))
        let set = try #require(lab[0].engine.setGroupPhoto(made.id, jpeg: jpeg(1)))
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        let hash = BlobHash(of: jpeg(1))
        let decided = try #require(lab[1].stores.groups.group(made.id))
        #expect(decided.photoHash == hash.string && decided.photoShownHash == nil && !lab[1].stores.blobs.contains(hash))
        lab[1].stores.conversations.accept(made.id)
        let written = lab[1].transport.written.count
        let repicked = try #require(lab[1].engine.setGroupPhoto(made.id, jpeg: jpeg(1)))
        #expect(lab[1].transport.written.count == written, "nothing on the air")
        #expect(repicked.photoShownHash == hash && repicked.photoUpdatedAt == set.photoUpdatedAt)
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        #expect(lab[0].stores.groups.group(made.id) == set)
        lab.advance(1000)
        #expect(lab[1].engine.renameGroup(made.id, to: "Bob's") != nil)
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        lab.advance(1000)
        #expect(lab[0].engine.renameGroup(made.id, to: "Alice's") != nil)
        lab.advance(Router.Configuration().jitterWindowMilliseconds + 1)
        for node in [0, 1] {
            let row = try #require(lab[node].stores.groups.group(made.id))
            #expect(row.photoHash == hash.string && row.photoShownHash == hash && row.photoUpdatedAt == set.photoUpdatedAt)
        }
    }
}
