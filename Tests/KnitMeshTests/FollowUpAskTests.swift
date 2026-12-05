import KnitCrypto
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The ask a refused follow-up draws, its clock and its floor (the `pqxdh` contract, §8, revision 25, Q3 to Q5): "newer"
/// on whichever clock `establishedAt` is on, once per init ephemeral, and once per peer per 6 h.
@Suite struct FollowUpAskTests {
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

    private func initial(at: Int64) -> RatchetInit {
        RatchetInit(eph: [UInt8](repeating: 7, count: 32), pkid: 1, at: at)
    }

    /// As the root's responder, `establishedAt` is the peer's own stamp: its next stamp is compared as it is, skewed either
    /// way, since both are on the peer's clock.
    @Test func asResponderThePeersStampsCompareAsTheyAre() {
        let responder = session(weAreInitiator: false)
        #expect(MeshEngine.followUpIsNewer(initial(at: Self.established + 1), than: responder))
        #expect(!MeshEngine.followUpIsNewer(initial(at: Self.established), than: responder))
        #expect(!MeshEngine.followUpIsNewer(initial(at: Self.established - Self.skew + 1), than: responder), "no skew bound")
    }

    /// As its initiator, `establishedAt` is our clock: a peer clock behind ours by less than the skew bound still reads as
    /// newer, and one further behind does not; a peer clock ahead always does.
    @Test func asInitiatorThePeersStampGetsTheSkewBound() {
        let initiator = session(weAreInitiator: true)
        #expect(MeshEngine.followUpIsNewer(initial(at: Self.established - Self.skew + 1), than: initiator), "peer behind, in bound")
        #expect(!MeshEngine.followUpIsNewer(initial(at: Self.established - Self.skew), than: initiator), "peer too far behind")
        #expect(MeshEngine.followUpIsNewer(initial(at: Self.established + 4 * 3_600_000), than: initiator), "peer ahead")
        #expect(MeshEngine.followUpIsNewer(initial(at: .max), than: initiator), "an overflow reads as newer")
    }

    @Test func oncePerEphemeralAndOncePerPeerPerSixHours() {
        var asks = FollowUpAsks()
        let peer = fixtureNodeId(1)
        let (one, two) = ([UInt8](repeating: 1, count: 32), [UInt8](repeating: 2, count: 32))
        #expect(asks.mayAsk(peer, eph: one, now: 0))
        asks.asked(peer, eph: one, now: 0)
        #expect(!asks.mayAsk(peer, eph: two, now: FollowUpAsks.floorMilliseconds - 1), "the peer's six hours")
        #expect(asks.mayAsk(peer, eph: two, now: FollowUpAsks.floorMilliseconds))
        #expect(!asks.mayAsk(peer, eph: one, now: 10 * FollowUpAsks.floorMilliseconds), "an ephemeral once")
        #expect(asks.mayAsk(fixtureNodeId(2), eph: one, now: 1), "per peer")
    }
}
