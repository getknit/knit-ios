import KnitCrypto
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The gate of the reset a classical remnant makes owed, its clock and its floor (the `pqxdh` contract, §8, revisions 25 and
/// 28): "newer" on whichever clock `establishedAt` is on, once per init ephemeral, and once per peer per 6 h.
@Suite struct RemnantResetGateTests {
    private static let established: Int64 = 1_700_000_000_000
    private static let skew = WireProtocol.maxFutureSkewMilliseconds

    private func session(weAreInitiator: Bool) -> RatchetEngine.SessionState {
        RatchetEngine.SessionState(
            peerId: fixtureNodeId(1),
            confirmed: true,
            weAreInitiator: weAreInitiator,
            root: [1],
            establishedAt: Self.established,
            pq: RatchetEngine.PqSession(postQuantum: true)
        )
    }

    /// As the root's responder, `establishedAt` is the peer's own stamp: its next stamp is compared as it is, skewed either
    /// way, since both are on the peer's clock.
    @Test func asResponderThePeersStampsCompareAsTheyAre() {
        let responder = session(weAreInitiator: false)
        #expect(MeshEngine.remnantIsNewer(Self.established + 1, than: responder))
        #expect(!MeshEngine.remnantIsNewer(Self.established, than: responder))
        #expect(!MeshEngine.remnantIsNewer(Self.established - Self.skew + 1, than: responder), "no skew bound")
    }

    /// As its initiator, `establishedAt` is our clock: a peer clock behind ours by less than the skew bound still reads as
    /// newer, and one further behind does not; a peer clock ahead always does.
    @Test func asInitiatorThePeersStampGetsTheSkewBound() {
        let initiator = session(weAreInitiator: true)
        #expect(MeshEngine.remnantIsNewer(Self.established - Self.skew + 1, than: initiator), "peer behind, in bound")
        #expect(!MeshEngine.remnantIsNewer(Self.established - Self.skew, than: initiator), "peer too far behind")
        #expect(MeshEngine.remnantIsNewer(Self.established + 4 * 3_600_000, than: initiator), "peer ahead")
        #expect(MeshEngine.remnantIsNewer(.max, than: initiator), "an overflow reads as newer")
    }

    @Test func oncePerEphemeralAndOncePerPeerPerSixHours() {
        var asks = RemnantResets()
        let peer = fixtureNodeId(1)
        let (one, two) = ([UInt8](repeating: 1, count: 32), [UInt8](repeating: 2, count: 32))
        #expect(asks.mayRaise(peer, eph: one, now: 0))
        asks.raised(peer, eph: one, now: 0)
        #expect(!asks.mayRaise(peer, eph: two, now: RemnantResets.floorMilliseconds - 1), "the peer's six hours")
        #expect(asks.mayRaise(peer, eph: two, now: RemnantResets.floorMilliseconds))
        #expect(!asks.mayRaise(peer, eph: one, now: 10 * RemnantResets.floorMilliseconds), "an ephemeral once")
        #expect(asks.mayRaise(fixtureNodeId(2), eph: one, now: 1), "per peer")
    }
}
