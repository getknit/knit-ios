import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The reset's ask after adopting a v4 init over our own pending classical reset (the `pqxdh` contract, §8, revisions 10 and
/// 37): sent again under the adopted root toward a peer in the keep set alone. A peer outside it is not locked, so it never
/// refused the reset unread, and sealing on a never-sealed responder row would confirm it with no act of the user (#377).
extension PostQuantumEraLabTests {
    @Test(arguments: [true, false]) func adoptingOverOurOwnClassicalResetAsksAgainOnlyAKeptPeer(kept: Bool) throws {
        let lab = try pair(aliceKeeps: false, bobKeeps: false, aliceAccepts: kept, bobAccepts: true)
        try send(lab, 1, 0, "bob's opener")
        // Alice's classical reset, held: it never reaches bob.
        lab.hold(from: 0, to: 1)
        guard case .sent = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's classical reset goes")
            return
        }
        lab.carry()
        let pending = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(pending.weAreInitiator && !pending.confirmed && !pending.pq.postQuantum, "her classical reset is pending")
        // Bob, ready toward alice now, seals a v4 init on his next DM, and alice adopts it by the kind rule.
        try pin(lab, 1, of: 0)
        try send(lab, 1, 0, "on bob's v4 root")
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true, "alice adopted bob's v4 init")
        let asked = lab[0].log.all.contains { $0.contains("mesh asked \(bob.nodeId) again for its re-seal") }
        #expect(asked == kept, kept ? "a kept peer is asked again" : "a stranger is not")
    }
}
