import KnitMesh
import KnitWire
import Testing

/// Only a frame the far end relayed counts as crossed on the way in (knit-next `07aadfe06`, #356): a point-to-point one,
/// such as a key sent ahead from its sender's pin store, need not have passed its router, so our own copy of the same
/// signed bytes must still go to it. Ported from `LinkCrossingsTest.onlyARelayedFrameCountsOnTheWayIn` and
/// `LinkInboundTest.aPointToPointFrameHandedOverMarksNoCrossing`, on the link manager that marks the crossing.
@Suite struct LinkInboundCrossingTests {
    private let low = LinkRig.low
    private let high = LinkRig.high
    private let channel = ChannelID(100)

    /// A profile of `low`'s, its signed bytes fixed, under the signature `sig`: the key is the signature's first bytes.
    private static func profile(relay: Bool, sig: UInt8) -> WireEnvelope {
        let envelope = RelayEnvelope(type: .profile, id: "profile-a", senderId: LinkRig.low.string, payload: [])
        return WireEnvelope(relay: relay, sig: Array(repeating: sig, count: 64), signed: envelope.encoded)
    }

    /// The copy of `wire` our custody or router would write: the same signature and signed bytes, relayed.
    private static func ourCopy(of wire: WireEnvelope) -> WireEnvelope {
        WireEnvelope(relay: true, sig: wire.sig, signed: wire.signed)
    }

    @Test func onlyARelayedFrameCountsOnTheWayIn() throws {
        let rig = LinkRig(local: high)
        _ = rig.accept(low, on: channel)
        let served = Self.profile(relay: false, sig: 0x51)
        let relayed = Self.profile(relay: true, sig: 0x52)
        let servedKey = try #require(FrameKey.ofSigned(served))
        let relayedKey = try #require(FrameKey.ofSigned(relayed))
        #expect(rig.handle(.received(channel, LinkRig.frameRecord(served))).count == 1, "the engine still gets it")
        #expect(rig.handle(.received(channel, LinkRig.frameRecord(relayed))).count == 1)
        #expect(!rig.links.hasCrossed(servedKey, to: low), "a key sent ahead counted as crossed")
        #expect(rig.links.hasCrossed(relayedKey, to: low), "a relayed frame never counted as crossed")
        #expect(rig.links.crossingCount == 1, "an unmarked frame takes no slot in the inbound memo (ADR 2026-10.f5zs, rule 2)")
    }

    @Test func aPointToPointFrameHandedOverMarksNoCrossing() {
        let rig = LinkRig(local: high)
        _ = rig.accept(low, on: channel)
        let served = Self.profile(relay: false, sig: 0x51)
        let relayed = Self.profile(relay: true, sig: 0x52)
        _ = rig.handle(.received(channel, LinkRig.frameRecord(served)))
        _ = rig.handle(.received(channel, LinkRig.frameRecord(relayed)))
        let before = rig.radio.frames(on: channel)
        // Our custody's copy of each: the one the link handed us point to point goes back, the relayed one does not.
        rig.links.send(Self.ourCopy(of: served), to: low)
        rig.links.send(Self.ourCopy(of: relayed), to: low)
        rig.links.send(Self.ourCopy(of: served), to: nil)
        let written = Array(rig.radio.frames(on: channel).dropFirst(before.count))
        #expect(written == [Self.ourCopy(of: served)], "written once, the echo skipped")
    }
}
