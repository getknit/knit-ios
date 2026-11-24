import Foundation
import KnitCrypto
import KnitMesh
import KnitStore
import KnitWire
import Testing

@testable import KnitAppCore

/// A group's photo on the app's screens (ADR 2026-11.ra3t): a face draws the photo the group shows, never the one it
/// decided on; Requests never draws one; Group info sets one through the cropper, checked whatever the content filter
/// says; and the thread's line names who changed it.
@MainActor
@Suite struct GroupPhotoScreenTests {
    private static let picked = Data("a picked photo".utf8)
    private static let shown = BlobHash(of: Array("the group's photo".utf8))
    private static let decided = BlobHash(of: Array("a newer photo, still on its way".utf8))
    private let sam = AppRig.sam
    private let stranger = AppRig.stranger

    /// A group Sam made with us, which we accepted.
    private func acceptedGroup(_ rig: AppRig) async -> GroupRecord {
        await rig.pin(sam, name: "Sam", verified: true)
        let group = await rig.group([sam, AppRig.priya], createdBy: sam)
        await rig.session.accept(group.id)
        return group
    }

    /// Writes the group's photos as the engine would, and tells the session.
    private func photos(of group: GroupRecord, decided: BlobHash?, shown: BlobHash?, in rig: AppRig) async {
        var row = group
        row.photoHash = decided?.string
        row.photoShownHash = shown
        rig.stores.groups.save(row)
        await rig.session.handle(.groupChanged(group.id))
    }

    /// The face reads the shown photo, which follows the decided one only once its bytes are here (knit-next ADR
    /// 2026-09.nxcq): a photo decided but not shown leaves the members' faces, or the photo shown before.
    @Test func theFaceDrawsTheShownPhotoNeverTheDecidedOne() async {
        let rig = AppRig()
        let group = await acceptedGroup(rig)
        await photos(of: group, decided: Self.decided, shown: nil, in: rig)
        let model = GroupInfoModel(groupId: group.id, session: rig.session)
        #expect(model.state.face.photo == nil && model.state.face.members.count == 2)
        #expect(ChatListModel(session: rig.session).state.rows.first { $0.id == group.id }?.face.photo == nil)

        await photos(of: group, decided: Self.decided, shown: Self.shown, in: rig)
        #expect(model.state.face.photo == Self.shown)
        #expect(ChatListModel(session: rig.session).state.rows.first { $0.id == group.id }?.face.photo == Self.shown)
        #expect(ChatModel(conversationId: group.id, session: rig.session).state.face.photo == Self.shown)
    }

    /// A stranger chose a request's photo, so Requests draws the members whatever the row says.
    @Test func requestsNeverDrawAGroupsPhoto() async throws {
        let rig = AppRig()
        let group = await rig.group([stranger, sam], createdBy: stranger)
        await photos(of: group, decided: Self.shown, shown: Self.shown, in: rig)
        let row = try #require(RequestsModel(session: rig.session).rows.first { $0.id == group.id })
        #expect(row.face.photo == nil && row.face.kind == .group)
        #expect(rig.session.directory.face(of: try #require(rig.session.threads().group(group.id))).photo == Self.shown)
    }

    /// Set group photo is offered for a group we accepted, as the engine sets one for no other (ADR 2026-11.ra3t).
    @Test func setPhotoIsOfferedOnlyForAnAcceptedGroup() async {
        let rig = AppRig()
        let request = await rig.group([stranger, sam], createdBy: stranger)
        #expect(!GroupInfoModel(groupId: request.id, session: rig.session).state.canSetPhoto)
        let group = await acceptedGroup(rig)
        #expect(GroupInfoModel(groupId: group.id, session: rig.session).state.canSetPhoto)
    }

    /// The pick goes through the cropper and out at once, the photo the codec makes of it, and the group shows it.
    @Test func groupInfoSetsTheCroppedPhoto() async throws {
        let rig = AppRig()
        let group = await acceptedGroup(rig)
        let model = GroupInfoModel(groupId: group.id, session: rig.session, codec: FakeCodec())
        await model.choosePhoto(Self.picked)
        let source = try #require(model.cropSource)
        #expect(model.isCropping)
        #expect(await model.cropPhoto(AvatarFraming(sourceWidth: source.pixelWidth, sourceHeight: source.pixelHeight)))
        #expect(!model.isCropping && !model.photoRefused)
        let photo = try #require(model.state.face.photo)
        #expect(rig.stores.blobs.contains(photo), "the photo the codec made is kept")
        #expect(rig.stores.groups.group(group.id)?.photoHash == photo.string)
    }

    /// Cancel closes the cropper with nothing set, and a crop the codec cannot make says so.
    @Test func aCancelledOrFailedCropSetsNothing() async throws {
        let rig = AppRig()
        let group = await acceptedGroup(rig)
        var codec = FakeCodec()
        codec.crops = false
        let model = GroupInfoModel(groupId: group.id, session: rig.session, codec: codec)
        await model.choosePhoto(Self.picked)
        model.cancelCrop()
        #expect(!model.isCropping)
        await model.choosePhoto(Self.picked)
        let source = try #require(model.cropSource)
        #expect(!(await model.cropPhoto(AvatarFraming(sourceWidth: source.pixelWidth, sourceHeight: source.pixelHeight))))
        #expect(model.photoFailed && !model.isCropping)
        #expect(rig.stores.groups.group(group.id)?.photoHash == nil)
    }

    /// A pick the codec cannot read says so, and nothing goes out.
    @Test func anUnreadablePickSaysSoAndSendsNothing() async {
        let rig = AppRig()
        let group = await acceptedGroup(rig)
        let model = GroupInfoModel(groupId: group.id, session: rig.session)
        await model.choosePhoto(Self.picked)
        #expect(model.photoFailed && !model.isCropping)
        await model.choosePhoto(nil)
        #expect(model.photoFailed)
        #expect(!(await model.cropPhoto(AvatarFraming(sourceWidth: 1, sourceHeight: 1))), "no pick to crop")
        #expect(rig.stores.groups.group(group.id)?.photoHash == nil)
    }

    /// Every member sees a group's photo, and so does every phone that carries the group, so an explicit one is refused
    /// whatever the toggle says, before anything is stored or sent (knit-next ADR 2026-10.9rh6).
    @Test(arguments: [false, true])
    func anExplicitGroupPhotoIsRefusedAndNothingIsSent(filters: Bool) async throws {
        let rig = AppRig()
        let group = await acceptedGroup(rig)
        // What the crop makes of the pick, read from a model that checks nothing and sets nothing.
        let unchecked = GroupInfoModel(groupId: "g-none", session: rig.session, codec: FakeCodec())
        await unchecked.choosePhoto(Self.picked)
        let source = try #require(unchecked.cropSource)
        let framing = AvatarFraming(sourceWidth: source.pixelWidth, sourceHeight: source.pixelHeight)
        let cropped = try #require(FakeCodec().profilePhoto(from: source, crop: framing.crop))

        rig.session.filtersContent = filters
        let screening = PhotoScreening(classifier: FakeClassifier([cropped: FakeClassifier.explicit]), session: rig.session)
        let model = GroupInfoModel(groupId: group.id, session: rig.session, codec: FakeCodec(), screening: screening)
        await model.choosePhoto(Self.picked)
        #expect(!(await model.cropPhoto(framing)))
        #expect(model.photoRefused && !model.isCropping)
        #expect(rig.stores.groups.group(group.id)?.photoHash == nil, "nothing was set")
        #expect(model.state.face.photo == nil)
        await model.choosePhoto(Self.picked)
        #expect(!model.photoRefused, "the note goes with the next pick")
    }

    /// The thread's line credits the member the engine names: someone else, or us.
    @Test func thePhotoLineNamesWhoChangedIt() async {
        let rig = AppRig()
        let group = await acceptedGroup(rig)
        let directory = rig.session.directory
        let theirs = StatusNotices.groupPhotoChanged(group.id, by: sam.nodeId, to: Self.shown, at: 900)
        #expect(GroupNaming.notice(theirs, in: group, me: rig.me, directory: directory) == Copy.Groups.photoChanged(by: "Sam"))
        let ours = StatusNotices.groupPhotoChanged(group.id, by: rig.me, to: Self.shown, at: 900)
        #expect(GroupNaming.notice(ours, in: group, me: rig.me, directory: directory) == Copy.Groups.photoChanged(by: Copy.Common.you))
        rig.stores.messages.save(theirs)
        await rig.session.handle(.groupChanged(group.id))
        let lines = ChatModel(conversationId: group.id, session: rig.session).state.messages.compactMap(\.notice)
        #expect(lines.last == Copy.Groups.photoChanged(by: "Sam"))
    }
}
