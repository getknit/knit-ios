import Foundation
import KnitControl
import KnitMesh
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// The plane each message's first evidence came by over the control lines (knit-next ADR 2026-10.e42d; ADR 2026-11.adrq,
/// G4): `via`, the `DeliveryPlane` code, in `messages` and in a `message` event, the oracle a relay trial reads. A code,
/// and nothing about the relay.
@Suite(.timeLimit(.minutes(1))) struct MeshControlPlaneTests {
    private func record(_ id: String, from sender: NodeId, via plane: DeliveryPlane) -> MessageRecord {
        MessageRecord(
            id: id,
            senderId: sender,
            recipientId: nil,
            conversationId: Conversations.nearby,
            body: id,
            sentAt: 5,
            arrivedAt: 6,
            receivedVia: plane
        )
    }

    @Test func messagesSayEachPlanesCode() async throws {
        let rig = ControlRig()
        let sender = fixtureNodeId(4)
        rig.stores.messages.insertIfAbsent(record("relayed", from: sender, via: .internet))
        rig.stores.messages.insertIfAbsent(record("radio", from: sender, via: .bluetooth))
        rig.stores.messages.insertIfAbsent(record("unknown", from: sender, via: .unknown))
        let thread = try await rig.send(#"{"cmd":"messages","conv":"nearby"}"#)
        let messages = try #require(thread["messages"] as? [[String: Any]])
        let codes = Dictionary(
            uniqueKeysWithValues: messages.compactMap { line in
                (line["id"] as? String).map { ($0, line["via"] as? Int) }
            })
        #expect(codes == ["relayed": 2, "radio": 3, "unknown": 0])
    }

    @Test func aMessageEventSaysItsPlane() async throws {
        let rig = ControlRig()
        let line = try #require(
            try await rig.report(.received(record("m1", from: fixtureNodeId(4), via: .internet), isRequest: false)).first)
        #expect(line["via"] as? Int == 2)
    }
}
