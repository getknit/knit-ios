import KnitCrypto
import KnitMesh
import KnitStore
import KnitWire
import Testing

@testable import KnitAppCore

/// Someone who added us, by link or by scan, waits in Requests to be added back (ADR 2026-11.a25p): one row per sender,
/// Add, Block or Dismiss, a coalesced notification, and no photo until Add.
@MainActor
struct AddedYouTests {
    private static let photo = BlobHash(of: [1, 2, 3])

    @Test func someoneWhoAddedUsWaitsAsARowWithNoMessage() async throws {
        let rig = AppRig()
        await rig.addedUs(AppRig.stranger, at: 5000)
        let row = try #require(RequestsModel(session: rig.session).rows.first)
        #expect(row.id == AppRig.stranger.nodeId.string)
        #expect(row.addedUs)
        #expect(!row.hasThread)
        #expect(row.preview == nil)
        #expect(row.lastMessageAt == 5000)
        #expect(rig.session.threads().requests.count == 1)
    }

    @Test func aStrangersThreadWhoAlsoAddedUsIsOneRowThatSaysSo() async throws {
        let rig = AppRig()
        await rig.receive("Hi", from: AppRig.stranger.nodeId, to: rig.me)
        await rig.addedUs(AppRig.stranger)
        let rows = RequestsModel(session: rig.session).rows
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.addedUs)
        #expect(row.hasThread)
        #expect(row.preview == "Hi")
    }

    @Test func anAddIsCountedInTheOneRequestsNotification() async throws {
        let rig = AppRig()
        await rig.receive("Hi", from: AppRig.sam.nodeId, to: rig.me)
        await rig.addedUs(AppRig.stranger)
        let posted = try #require(rig.notifier.posted.last)
        #expect(posted.id == NotificationPolicy.requestsThread)
        #expect(posted.conversationId == nil)
        #expect(posted.body == Copy.Notifications.requestBody(2))
        #expect(!posted.title.contains("Stranger") && !posted.body.contains(AppRig.stranger.nodeId.string))
    }

    @Test func anAddThatNoLongerWaitsPostsNothing() async {
        let rig = AppRig()
        rig.stores.conversations.accept(AppRig.stranger.nodeId.string)
        await rig.addedUs(AppRig.stranger)
        #expect(rig.notifier.posted.isEmpty)
        #expect(RequestsModel(session: rig.session).rows.isEmpty)
    }

    @Test func addingThemBackAcceptsAndTakesTheNotificationBack() async {
        let rig = AppRig()
        await rig.addedUs(AppRig.stranger)
        let model = RequestsModel(session: rig.session)
        await model.accept(AppRig.stranger.nodeId.string)
        #expect(model.rows.isEmpty)
        #expect(rig.mesh.calls.accepted == [AppRig.stranger.nodeId.string])
        #expect(rig.notifier.withdrawn.contains(NotificationPolicy.requestsThread))
    }

    @Test func dismissingLeavesNoRowAndBlocksNoOne() async {
        let rig = AppRig()
        await rig.addedUs(AppRig.stranger)
        let model = RequestsModel(session: rig.session)
        await model.dismiss(AppRig.stranger.nodeId.string)
        #expect(model.rows.isEmpty)
        #expect(rig.mesh.contactCalls == ["dismissed \(AppRig.stranger.nodeId)"])
        #expect(rig.mesh.calls.blocked.isEmpty)
        #expect(rig.notifier.withdrawn.contains(NotificationPolicy.requestsThread))
    }

    @Test func deletingTheirThreadDismissesTheAddToo() async {
        let rig = AppRig()
        await rig.receive("Hi", from: AppRig.stranger.nodeId, to: rig.me)
        await rig.addedUs(AppRig.stranger)
        let model = RequestsModel(session: rig.session)
        await model.delete(AppRig.stranger.nodeId.string)
        #expect(rig.mesh.contactCalls == ["dismissed \(AppRig.stranger.nodeId)"])
        #expect(model.rows.isEmpty)
    }

    @Test func blockingTakesTheAddAway() async {
        let rig = AppRig()
        await rig.addedUs(AppRig.stranger)
        let model = RequestsModel(session: rig.session)
        await model.block(AppRig.stranger.nodeId.string)
        #expect(model.rows.isEmpty)
    }

    @Test func aBlockedPersonsStandingAddShowsNothing() async {
        let rig = AppRig()
        rig.stores.blocks.block(AppRig.stranger.nodeId, deviceTag: nil)
        await rig.addedUs(AppRig.stranger)
        #expect(RequestsModel(session: rig.session).rows.isEmpty)
        #expect(rig.notifier.posted.isEmpty)
    }

    @Test func aRequestNeverShowsTheStrangersPhoto() async throws {
        let rig = AppRig()
        var record = AppRig.stranger.record(name: "Kit")
        record.avatarHash = Self.photo
        rig.stores.peers.upsert(record)
        await rig.receive("Hi", from: AppRig.stranger.nodeId, to: rig.me)
        await rig.addedUs(AppRig.stranger)
        let row = try #require(RequestsModel(session: rig.session).rows.first)
        #expect(row.face.photo == nil)
        let chat = ChatModel(conversationId: AppRig.stranger.nodeId.string, session: rig.session)
        #expect(chat.state.face.photo == nil)
        await chat.accept()
        #expect(chat.state.face.photo == Self.photo, "Accept shows the photo they chose")
    }

    @Test func anEmptyChatWithSomeoneWhoAddedUsAsksToAddThemBack() async {
        let rig = AppRig()
        await rig.pin(AppRig.stranger, name: "Kit")
        await rig.addedUs(AppRig.stranger)
        let model = ChatModel(conversationId: AppRig.stranger.nodeId.string, session: rig.session)
        #expect(model.state.isRequest)
        #expect(model.state.addedUs)
        #expect(model.state.requestTitle == Copy.Chat.addedYouTitle(rig.session.directory.label(for: AppRig.stranger.nodeId).text))
        #expect(model.state.requestBody == Copy.Chat.addedYouBody)
        await model.accept()
        #expect(!model.state.isRequest)
    }

    @Test func twoAddsWaitNewestFirstThenByNodeId() async {
        let rig = AppRig()
        await rig.addedUs(AppRig.stranger, at: 3000)
        await rig.addedUs(AppRig.priya, at: 4000)
        await rig.addedUs(AppRig.sam, at: 4000)
        let ids = RequestsModel(session: rig.session).rows.map(\.id)
        let tied = [AppRig.priya.nodeId.string, AppRig.sam.nodeId.string].sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        #expect(ids == tied + [AppRig.stranger.nodeId.string])
    }

    @Test func aRequestWithNothingToDateItSortsLast() {
        #expect(ThreadTable.Request(id: "x", head: nil, group: nil).lastActivity == 0)
    }

    @Test func theDemoMeshPassesTheRequestCallsThrough() async {
        let rig = AppRig()
        let mesh = DemoMesh(rig.mesh, linked: [])
        await mesh.verifyFromScan(AppRig.sam.nodeId)
        await mesh.dismissContactRequest(AppRig.stranger.nodeId)
        #expect(rig.mesh.contactCalls == ["verified by scan \(AppRig.sam.nodeId)", "dismissed \(AppRig.stranger.nodeId)"])
    }

    @Test func aStrangersMessageWithNoAddStillAsksToAccept() async {
        let rig = AppRig()
        await rig.receive("Hi", from: AppRig.stranger.nodeId, to: rig.me)
        let model = ChatModel(conversationId: AppRig.stranger.nodeId.string, session: rig.session)
        #expect(model.state.isRequest)
        #expect(!model.state.addedUs)
        #expect(model.state.requestBody == Copy.Chat.requestBody)
    }
}
