import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Both sides of a group's photo over link pipes (ADR 2026-11.ra3t; knit-next ADR 2026-09.nxcq): a member sets it, each
/// member who accepts the group decides it, pulls it one hop at a time and shows it once the bytes are here, and every
/// link carries one copy.
@Suite struct LinkPipeGroupPhotoTests {
    /// A JPEG's bytes, as far as anyone looks: its start marker and `tag`.
    private func jpeg(_ tag: UInt8) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xE0, tag] + (0..<40_000).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 11 ^ Int(tag)) }
    }

    /// Each of `nodes` knows each other one: their DM threads accepted, so a group they post in is accepted too.
    private func befriend(_ nodes: [PipeNode]) {
        for node in nodes {
            for other in nodes where other !== node {
                node.stores.conversations.accept(other.nodeId.string)
            }
        }
    }

    /// Alice sets a photo; Bob, linked to her, pulls it from her, and Carol, linked to Bob alone, pulls it from Bob. Each
    /// shows it once the bytes land, each link carries it once, and Bob, still pulling a newer photo, keeps advertising the
    /// newer one and never switches Alice back.
    @Test func aSetPhotoIsPulledHopByHopAndShownOncePerLink() throws {
        let lab = PipeLab()
        let alice = lab.node(1)
        let bob = lab.node(2)
        let carol = lab.node(3)
        befriend([alice, bob, carol])
        let first = lab.link(alice, bob)
        let second = lab.link(bob, carol)
        #expect(
            lab.run {
                [bob, carol].allSatisfy { $0.stores.peers.peer(alice.nodeId) != nil } && alice.stores.peers.peer(carol.nodeId) != nil
            })
        let group = try #require(alice.engine.createGroup(with: [bob.nodeId, carol.nodeId]))
        #expect(alice.engine.sendGroupMessage("Hi", to: group.id) != nil)
        #expect(lab.run { [bob, carol].allSatisfy { $0.stores.messages.messages(in: group.id).contains { $0.kind == .message } } })

        let hash = BlobHash(of: jpeg(1))
        _ = try #require(alice.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(lab.run { [bob, carol].allSatisfy { $0.stores.groups.group(group.id)?.photoShownHash == hash } })
        #expect(first.serves.count { $0.hash == hash } == 1 && second.serves.count { $0.hash == hash } == 1, "one copy per link")
        #expect(lab.serves(of: hash).count == 2)
        #expect(lab.serves(of: hash).allSatisfy { $0.from != carol.nodeId })

        // A newer photo: Alice shows it at once; Bob decides it, and whatever his frames say meanwhile, Alice keeps it.
        let newer = BlobHash(of: jpeg(2))
        lab.clock.advance(1000)
        _ = try #require(alice.engine.setGroupPhoto(group.id, jpeg: jpeg(2)))
        lab.pump()
        #expect(bob.stores.groups.group(group.id)?.photoHash == newer.string)
        #expect(bob.engine.sendGroupMessage("Still pulling", to: group.id) != nil)
        #expect(lab.run { [bob, carol].allSatisfy { $0.stores.groups.group(group.id)?.photoShownHash == newer } })
        for node in [alice, bob, carol] {
            let row = try #require(node.stores.groups.group(group.id))
            #expect(row.photoHash == newer.string && row.photoShownHash == newer, "converged on the newer photo")
            #expect(!node.stores.blobs.contains(hash), "the old photo goes where nothing names it")
        }
        #expect(lab.serves(of: newer).count == 2)
    }

    /// Three members who hold the photo re-assert it to a member who lacks it: one copy crosses, on one link.
    @Test func threeHoldersReassertingAPhotoSendOneCopy() throws {
        let lab = PipeLab()
        let alice = lab.node(1)
        let bob = lab.node(2)
        let carol = lab.node(3)
        let dave = lab.node(4)
        befriend([alice, bob, carol, dave])
        lab.link(bob, carol)
        lab.link(bob, dave)
        #expect(lab.run { [carol, dave].allSatisfy { $0.stores.peers.peer(bob.nodeId) != nil } })
        let group = try #require(bob.engine.createGroup(with: [alice.nodeId, carol.nodeId, dave.nodeId]))
        #expect(bob.engine.sendGroupMessage("Hi", to: group.id) != nil)
        let hash = BlobHash(of: jpeg(1))
        _ = try #require(bob.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(lab.run { [carol, dave].allSatisfy { $0.stores.groups.group(group.id)?.photoShownHash == hash } })
        let before = lab.serves(of: hash).count

        lab.link(alice, bob)
        lab.link(carol, alice)
        lab.link(dave, alice)
        for (index, node) in [bob, carol, dave].enumerated() {
            #expect(node.engine.sendGroupMessage("Again \(index)", to: group.id) != nil)
        }
        #expect(lab.run { alice.stores.groups.group(group.id)?.photoShownHash == hash })
        lab.run(limit: 150_000) { false }
        let toAlice = lab.serves(of: hash).dropFirst(before).filter { $0.to == alice.nodeId }
        #expect(toAlice.count == 1, "one copy to the asker, whichever holder served it")
    }

    /// Alice and Bob are contacts, and Alice sets a photo in a group nobody has posted in. Bob counts her deciding frame and
    /// pulls the photo once, but shows nothing, since no post of his rows accepts the group yet. Once Alice posts, the next
    /// re-offer shows it from the bytes he holds, with no second copy.
    @Test func aPhotoPulledBeforeAnyPostShowsOnceAPostAcceptsTheGroup() throws {
        let lab = PipeLab()
        let alice = lab.node(1)
        let bob = lab.node(2)
        befriend([alice, bob])
        let pipe = lab.link(alice, bob)
        #expect(lab.run { bob.stores.peers.peer(alice.nodeId) != nil && alice.stores.peers.peer(bob.nodeId) != nil })
        let group = try #require(alice.engine.createGroup(with: [bob.nodeId]))
        let hash = BlobHash(of: jpeg(1))
        _ = try #require(alice.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(lab.run { bob.stores.blobs.contains(hash) })
        lab.pump()
        #expect(bob.stores.groups.group(group.id)?.photoShownHash == nil, "no post accepts the group yet")
        #expect(pipe.serves.count { $0.hash == hash } == 1)
        #expect(alice.engine.sendGroupMessage("Hi", to: group.id) != nil)
        #expect(lab.run(limit: 70_000) { bob.stores.groups.group(group.id)?.photoShownHash == hash })
        #expect(lab.serves(of: hash).count == 1, "shown from the bytes Bob holds")
    }

    /// The same photo swept from Bob before any post: a frame re-asserting it, as a rename or a start's replay is, fetches
    /// nothing again, since only the frame that moved the decision counts its sender. Alice's post then accepts the group,
    /// and the re-arm fetches it once more and shows it.
    @Test func aReassertionFetchesNothingForAGroupNoPostAccepts() throws {
        let lab = PipeLab()
        let alice = lab.node(1)
        let bob = lab.node(2)
        let carol = lab.node(3)
        befriend([alice, bob])
        lab.link(alice, bob)
        let stranger = lab.link(carol, bob)
        #expect(lab.run { bob.stores.peers.peer(alice.nodeId) != nil && alice.stores.peers.peer(bob.nodeId) != nil })
        let group = try #require(alice.engine.createGroup(with: [bob.nodeId]))
        let hash = BlobHash(of: jpeg(1))
        _ = try #require(alice.engine.setGroupPhoto(group.id, jpeg: jpeg(1)))
        #expect(lab.run { bob.stores.blobs.contains(hash) })
        lab.pump()
        bob.engine.sweepUnnamedBlobs(storedBefore: nil)
        #expect(!bob.stores.blobs.contains(hash), "named by nothing, as the start's sweep finds it")
        lab.clock.advance(1000)
        #expect(alice.engine.renameGroup(group.id, to: "Hikers") != nil)
        lab.run(limit: 150_000) { false }
        #expect(lab.serves(of: hash).count == 1, "a re-assertion fetches nothing")
        #expect(!bob.engine.blobExchange.isWanted(hash))
        #expect(alice.engine.sendGroupMessage("Hi", to: group.id) != nil)
        #expect(lab.run(limit: 70_000) { bob.stores.groups.group(group.id)?.photoShownHash == hash })
        #expect(lab.serves(of: hash).count == 2, "once more, once a post accepts the group")
        #expect(stranger.serves.isEmpty, "the stranger's link carries no copy")
    }
}
