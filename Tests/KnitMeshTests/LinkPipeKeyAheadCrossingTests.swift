import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A key sent ahead of a custody backlog costs its sender nothing on the way back (knit-next `07aadfe06`, #356, its ADR
/// 2026-09.6nmy amended 2026-11-23): the key is a `relay = false` copy of a profile from the sender's pin store, which its
/// custody may lack, so the carrier it reached must still serve its own custody copy of the same signed bytes back. Ported
/// from `KeyExchangeLabTest.aKeySentAheadDoesNotCostItsSenderTheCustodyCopyOfThatProfile`, on two engines and link
/// managers joined by a ``LinkPipe``.
@Suite struct LinkPipeKeyAheadCrossingTests {
    /// Hands `frame` to `node` as from `neighbor`, a phone that is not on any pipe.
    private static func receive(_ frame: TestFrame, at node: PipeNode, from neighbor: TestPeer) {
        node.apply([.frame(InboundFrame(wire: frame.wire, envelope: frame.envelope, from: neighbor.nodeId))])
    }

    @Test func aKeySentAheadDoesNotCostItsSenderTheCustodyCopyOfThatProfile() throws {
        let lab = PipeLab()
        let wall = lab.clock.wallMilliseconds()
        let sender = lab.node(1)
        let carrier = lab.node(2)
        let author = TestPeer(seed: 30)
        let elsewhere = TestPeer(seed: 32)
        // The sender pins the author and carries her post, but its custody has lost her profile: only its pin store holds
        // it, as on a phone whose custody dropped the row or was restored without it.
        let profile = try author.profile(publishedAt: wall - 1000, relay: false)
        Self.receive(profile, at: sender, from: elsewhere)
        let post = try author.roomPost("carried", id: frameIdOf("post-carried"), sentAt: wall)
        Self.receive(post, at: sender, from: elsewhere)
        #expect(lab.run(limit: 1000) { sender.engine.footprint.pendingRelays == 0 }, "its flood, to nobody, goes before the link")
        sender.stores.custody.remove(profile.envelope.id)
        #expect(!sender.stores.custody.contains(profile.envelope.id))
        #expect(sender.engine.keyExchange.serveKey(author.nodeId) != nil, "the pin store still holds the key")
        // Past the routers' window: the sender's router takes the profile as new when it comes back, as a restored one would.
        lab.clock.advance(SeenSet.defaultWindowMilliseconds + 1000)

        let pipe = lab.link(carrier, sender)
        // The sender's round serves the post with its author's key ahead of it, point to point, and the carrier keeps both.
        let handed = lab.run(limit: 5000) {
            carrier.stores.custody.contains(post.envelope.id) && carrier.stores.custody.contains(profile.envelope.id)
        }
        #expect(handed, "the carrier holds the post and the key sent ahead of it")
        let key = try #require(pipe.frames.first { $0.from == sender.nodeId && $0.id == profile.envelope.id }, "a key crossed")
        #expect(key.type == .profile)
        // The sender's next digest lacks the profile, and the carrier's round answering it serves its custody copy back,
        // well inside the crossings window the key would otherwise have held it for.
        let served = lab.run(limit: 180_000) { sender.stores.custody.contains(profile.envelope.id) }
        #expect(served, "the sender is short of the profile the carrier carries")
        #expect(pipe.frames.contains { $0.from == carrier.nodeId && $0.id == profile.envelope.id }, "the carrier served it back")
    }
}
