import KnitWire
import Testing

@testable import KnitMesh

/// The pace of the at-once re-roots (the `pqxdh` contract, §9, revisions 1 and 7): 4 in flight, 30 an hour, a slot freed on
/// its answer, any other root move, or 15 minutes; the iOS 26 burst over 40 accepted active sessions.
@Suite struct PqRootPacerTests {
    private static func peer(_ index: Int) -> NodeId {
        let letters = Array("abcdefghijklmnopqrstuvwxyz234567")
        guard let id = NodeId(String(letters[index / 32]) + String(letters[index % 32]) + String(repeating: "a", count: NodeId.length - 2))
        else {
            preconditionFailure("a base32 id")
        }
        return id
    }

    @Test func theBurstOverFortySessionsGoesFourAtATimeAndThirtyAnHour() {
        var pacer = PqRootPacer()
        let peers = (0..<40).map(Self.peer)
        var started: [NodeId] = []
        var now: Int64 = 1000
        // Each round, every session that waits asks; each answer comes before the next round.
        for _ in 0..<20 {
            for peer in peers where !started.contains(peer) && pacer.tryStart(peer, now: now) {
                pacer.started(peer, rootTag: 1)
                started.append(peer)
            }
            #expect(pacer.inFlightCount <= PqRootPacer.maxInFlight)
            pacer.settle(now: now) { _, _ in false }
            now += 60_000
        }
        #expect(started.count == PqRootPacer.maxPerHour, "\\(started.count) in the first twenty minutes and the hour's cap")
        now += PqRootPacer.hourMilliseconds
        for peer in peers where !started.contains(peer) && pacer.tryStart(peer, now: now) {
            started.append(peer)
        }
        #expect(started.count == 34, "four more once the hour turns")
    }

    @Test func aSlotFreesOnItsAnswerOrAfterFifteenMinutes() {
        var pacer = PqRootPacer()
        let peers = (0..<5).map(Self.peer)
        for peer in peers.prefix(4) {
            let start1 = pacer.tryStart(peer, now: 0)
            #expect(start1)
        }
        let start2 = pacer.tryStart(peers[4], now: 0)
        #expect(!start2, "four in flight")
        let start3 = pacer.tryStart(peers[0], now: 0)
        #expect(!start3, "one each")
        pacer.settle(now: 1) { peer, _ in peer != peers[0] }
        let start4 = pacer.tryStart(peers[4], now: 1)
        #expect(start4, "the answered one's slot freed")
        let start5 = pacer.tryStart(peers[0], now: 2)
        #expect(!start5)
        let start6 = pacer.tryStart(peers[0], now: PqRootPacer.slotMilliseconds)
        #expect(start6, "a slot frees after fifteen minutes")
        pacer.cancel(peers[0])
        #expect(pacer.inFlightCount == 1, "the three started at 0 expired with it; the one started at 1 waits")
    }
}
