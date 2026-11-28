import KnitStore
import KnitWire
import Testing

@testable import KnitAppCore

/// The "via Internet" mark (ADR 2026-11.adrq, G4): our own ✓✓ says Internet only once the receipt that flipped it came by
/// a relay, and someone else's message says it arrived over one only by its own row's plane. Both name the last hop alone.
@MainActor
@Suite struct DeliveryPlaneMarkTests {
    private func ours(delivered: Bool, via: DeliveryPlane) -> MessageRecord {
        MessageRecord(
            id: "mine-\(delivered)-\(via)",
            senderId: AppRig.me.nodeId,
            recipientId: AppRig.priya.nodeId,
            conversationId: AppRig.priya.nodeId.string,
            body: "Hello",
            sentAt: 1000,
            delivered: delivered,
            receivedVia: via
        )
    }

    @Test func ourTickSaysInternetOnlyOnceTheReceiptCameByARelay() {
        #expect(DeliveryStatus(ours(delivered: true, via: .internet)) == .deliveredOverInternet)
        #expect(DeliveryStatus(ours(delivered: true, via: .bluetooth)) == .delivered)
        #expect(DeliveryStatus(ours(delivered: true, via: .unknown)) == .delivered)
        #expect(DeliveryStatus(ours(delivered: false, via: .internet)) == .sent, "our row's plane means nothing before its receipt")
        #expect(DeliveryStatus.deliveredOverInternet.label == Copy.Delivery.deliveredOverInternet)
        let delivered = [DeliveryStatus.delivered, .deliveredOverInternet].map(\.isDelivered)
        let undelivered = [DeliveryStatus.sent, .waitingForKey, .waitingForMembersKeys].map(\.isDelivered)
        #expect(delivered == [true, true])
        #expect(undelivered == [false, false, false])
    }

    @Test func aMessageThatCameByARelaySaysSoAndOneByRadioDoesNot() async {
        let rig = AppRig()
        await rig.pin(AppRig.priya, name: "Priya")
        await rig.receive("Over the relay", from: AppRig.priya.nodeId, to: rig.me, sentAt: 1, via: .internet)
        await rig.receive("Over the radio", from: AppRig.priya.nodeId, to: rig.me, sentAt: 2, via: .bluetooth)
        await rig.receive("From our custody", from: AppRig.priya.nodeId, to: rig.me, sentAt: 3, via: .unknown)
        let state = ChatModel(conversationId: AppRig.priya.nodeId.string, session: rig.session).state
        #expect(state.messages.map(\.arrivedOverInternet) == [true, false, false])
        #expect(state.messages.map(\.status) == [nil, nil, nil], "someone else's message carries no tick")
    }

    @Test func ourOwnMessageNeverSaysItArrived() async {
        let rig = AppRig()
        await rig.pin(AppRig.priya, name: "Priya")
        await rig.receive("Ours, back by a relay", from: rig.me, to: AppRig.priya.nodeId, sentAt: 1, via: .internet)
        let state = ChatModel(conversationId: AppRig.priya.nodeId.string, session: rig.session).state
        #expect(state.messages.map(\.arrivedOverInternet) == [false], "on our own row the plane is the receipt's")
    }
}
