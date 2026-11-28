import Foundation
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The re-arm never names a blocked sender as the holder of a photo we want (knit-next `9f11ce754`'s blocked half, and
/// its ADR 2026-11.qu98's 2026-11-14 amendment). A DM thread accepted before its peer was blocked stays accepted, so
/// their earlier row still fetches the photo, and it named them the author asked first. Ported from `RequestHoldTest`'s
/// `aBlockedSendersRowReleasesTheFetchAndIsNeverAskedFirst` and `MeshManagerTest`'s
/// `aTapNeverNamesABlockedSenderWhoseEarlierRowNamesTheSameFile`, the blocked half (there is no tap here).
@Suite struct MeshEngineBlockedHolderTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let dave = TestPeer(seed: 4)

    @Test func aContactsLaterRowIsNamedOverABlockedSendersEarlierOne() throws {
        let fixture = EngineFixture(alice)
        try fixture.pin(bob)
        try fixture.pin(dave)
        fixture.befriend(bob, dave)
        let photo = try SealedPhoto(Array("a picture both sent".utf8))
        let sent = EngineFixture.start - 3000
        fixture.deliver(
            try dave.directMessage("", to: alice, id: frameIdOf("dm-dave"), sentAt: sent - 1000, content: photo.content), from: dave)
        fixture.deliver(try bob.directMessage("", to: alice, id: frameIdOf("dm-bob"), sentAt: sent, content: photo.content), from: bob)
        let control = EngineFixture(alice, stores: fixture.stores)
        #expect(control.engine.blobExchange.wants[photo.hash]?.author == dave.nodeId, "unblocked, the earlier row names its sender")

        fixture.engine.block(dave.nodeId)
        let restarted = EngineFixture(alice, stores: fixture.stores)
        let want = try #require(restarted.engine.blobExchange.wants[photo.hash], "their row still fetches it")
        #expect(want.author == bob.nodeId, "the contact is named, never the blocked sender")
        #expect(want.until == sent + PullThroughGate.windowMilliseconds, "the deadline still folds every row taken")

        // Both in reach when the round runs, the blocked sender's link-up opening it: the blind ask goes to the contact.
        restarted.transport.clear()
        let toDave = Neighbor(nodeId: dave.nodeId, capabilities: .local)
        restarted.transport.neighbors += [Neighbor(nodeId: bob.nodeId, capabilities: .local), toDave]
        restarted.engine.linkUp(toDave)
        #expect(restarted.transport.written(.blobRequest).map(\.to) == [bob.nodeId], "one ask, of the contact")
    }

    @Test func aBlockedSendersRowAloneNamesNobodyAndTheWantStands() throws {
        let fixture = EngineFixture(alice)
        try fixture.pin(dave)
        fixture.befriend(dave)
        let photo = try SealedPhoto(Array("a picture sent before the block".utf8))
        fixture.deliver(
            try dave.directMessage("", to: alice, id: frameIdOf("dm-dave"), sentAt: EngineFixture.start, content: photo.content), from: dave
        )
        fixture.engine.block(dave.nodeId)

        let restarted = EngineFixture(alice, stores: fixture.stores)
        let want = try #require(restarted.engine.blobExchange.wants[photo.hash], "an accepted thread's photo is still fetched")
        #expect(want.author == nil, "with no holder named")
        restarted.advance(60_000)
        #expect(restarted.engine.blobExchange.isWanted(photo.hash), "and the re-offer keeps it")
        #expect(restarted.engine.blobExchange.wants[photo.hash]?.author == nil)
        let toBob = Neighbor(nodeId: bob.nodeId, capabilities: .local)
        restarted.transport.neighbors += [toBob]
        restarted.engine.linkUp(toBob)
        #expect(!restarted.transport.written(.blobRequest).isEmpty, "a link-up still asks for it: the want never strands")
    }
}
