import KnitMesh
import KnitStore
import KnitWire
import Testing

@testable import KnitAppCore

/// What a background refresh waits on before it ends (ADR 2026-11.adrq, G3a): the session has handled every event the mesh
/// published, so a DM the window brought has its notification posted before iOS may suspend Knit.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionHandOnTests {
    @Test func aDMTheMeshPublishedIsNotifiedOnceTheSessionHasHandedItOn() async {
        let rig = AppRig()
        await rig.pin(AppRig.sam, name: "Sam")
        rig.stores.conversations.accept(AppRig.sam.nodeId.string)
        let listening = Task { await rig.session.listen() }
        let record = MessageRecord(
            id: "sam-relay-1",
            senderId: AppRig.sam.nodeId,
            recipientId: rig.me,
            conversationId: Conversations.id(sender: AppRig.sam.nodeId, recipient: rig.me, me: rig.me),
            body: "Came over a relay",
            sentAt: 1000,
            arrivedAt: 1000,
            moderation: .clear,
            receivedVia: .internet
        )
        rig.stores.messages.save(record)
        rig.mesh.emit(.received(record, isRequest: false))
        #expect(await rig.session.handedOn(within: 30_000))
        #expect(rig.notifier.posted.map(\.body) == ["Came over a relay"])
        listening.cancel()
    }

    /// A session that has not handled what the mesh published by the deadline says so, and the refresh logs it.
    @Test func anEventLeftUnhandledAtTheDeadlineIsReported() async {
        let rig = AppRig()
        rig.mesh.emit(.delivered(messageId: "unheard"))
        #expect(await !rig.session.handedOn(within: 50))
    }

    @Test func nothingPublishedReturnsAtOnce() async {
        let rig = AppRig()
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await rig.session.handedOn(within: 30_000))
        #expect(clock.now - start < .seconds(5))
    }
}
