import KnitMesh
import KnitStore
import KnitSync
import KnitWire
import Testing

@testable import KnitAppCore

/// Sending a location from a thread's composer (ADR 2026-11.6rgb, P3), after knit-next's `ChatViewModelTest` send cases:
/// the body's layout, a location alone, the cut that keeps the token, the wait for a first reading, and a staged location
/// that belongs to its thread.
@MainActor
@Suite struct ChatLocationSendingTests {
    private let sam = AppRig.sam
    private let priya = AppRig.priya
    private static let token = "geo:37.421998,-122.084000;u=12"

    /// A rig that sends locations, with the disclosure read.
    private func rig(_ location: LocationRig) -> AppRig {
        AppRig(location: location.sharing, preferences: location.preferences)
    }

    /// Stages a reading good to `accuracy` metres in `model`'s composer, and waits for it.
    private func stage(_ model: ChatModel, _ location: LocationRig, accuracy: Double = 12) async throws {
        let composer = try #require(model.location)
        let before = location.source.subscriptions
        await composer.start()
        await eventually { location.source.subscriptions > before }
        location.source.push(LocationRig.reading(accuracy: accuracy))
        await eventually { composer.staged?.fix != nil }
    }

    @Test func sendPutsTheWordsFirstAndTheTokenOnItsOwnLineAndClearsTheTile() async throws {
        let location = LocationRig()
        let rig = rig(location)
        let model = ChatModel(conversationId: sam.nodeId.string, session: rig.session)
        try await stage(model, location)
        model.draft = "  See you at the gate  "
        #expect(await model.send())
        #expect(rig.mesh.calls.direct == ["\(sam.nodeId): See you at the gate\n" + Self.token])
        #expect(model.location?.staged == nil, "the position went with the message")
        #expect(model.draft.isEmpty)
        await eventually { location.source.listeners == 0 && location.window.open == 0 }
    }

    @Test func aLocationAloneIsAMessageAndALongDraftStillKeepsItsToken() async throws {
        let location = LocationRig()
        let rig = rig(location)
        let model = ChatModel(conversationId: Conversations.nearby, session: rig.session)
        try await stage(model, location)
        #expect(model.canSend && !model.offersPhoto, "a location alone is something to send")
        #expect(await model.send())
        try await stage(model, location)
        model.draft = String(repeating: "a", count: TextLimits.message)
        #expect(await model.send())
        let posts = rig.mesh.calls.room
        #expect(posts.first == Self.token)
        let long = try #require(posts.last)
        #expect(long.utf16.count <= TextLimits.message, "the receiver clamps at the limit, so the token must fit under it")
        #expect(long.hasSuffix("\n" + Self.token))
    }

    /// A group carries it too, sealed like every other message there.
    @Test func aGroupCarriesIt() async throws {
        let location = LocationRig()
        let rig = rig(location)
        let group = await rig.group([sam, priya], createdBy: sam)
        let model = ChatModel(conversationId: group.id, session: rig.session)
        try await stage(model, location)
        model.draft = "here"
        #expect(await model.send())
        #expect(rig.mesh.calls.groups.last == "send \(group.id): here\n" + Self.token)
    }

    /// Send before a first reading sends nothing and says so, and the draft and the tile stay.
    @Test func sendingBeforeAReadingLandsKeepsTheDraftAndTheTile() async throws {
        let location = LocationRig()
        let rig = rig(location)
        let model = ChatModel(conversationId: sam.nodeId.string, session: rig.session)
        let composer = try #require(model.location)
        await composer.start()
        model.draft = "on my way"
        #expect(!(await model.send()))
        #expect(composer.notReady)
        #expect(rig.mesh.calls.direct.isEmpty)
        #expect(model.draft == "on my way")
        #expect(composer.staged?.status == .acquiring)
        composer.clear()
    }

    /// A location staged in a DM stays there: Nearby, opened next, holds none and sends its words alone.
    @Test func aStagedLocationBelongsToItsThread() async throws {
        let location = LocationRig()
        let rig = rig(location)
        let direct = ChatModel(conversationId: sam.nodeId.string, session: rig.session)
        try await stage(direct, location)
        direct.disappear()
        let room = ChatModel(conversationId: Conversations.nearby, session: rig.session)
        #expect(room.location?.staged == nil)
        room.draft = "hello all"
        #expect(await room.send())
        #expect(rig.mesh.calls.room == ["hello all"])
        #expect(direct.location?.staged?.fix != nil, "the DM keeps its own")
    }

    /// The ⋯ menu offers it only in a build that sends locations, and only while none is staged.
    @Test func theMenuOffersItOnlyInABuildThatSendsLocations() async throws {
        let without = ChatModel(conversationId: Conversations.nearby, session: AppRig().session)
        #expect(without.location == nil && !without.offersLocation)
        let location = LocationRig()
        let model = ChatModel(conversationId: Conversations.nearby, session: rig(location).session)
        #expect(model.offersLocation)
        try await stage(model, location)
        #expect(!model.offersLocation)
        model.location?.clear()
    }

    /// The disclosure is read once per install, not once per thread.
    @Test func theDisclosureIsAskedOnce() async {
        let location = LocationRig(consented: false)
        let rig = rig(location)
        let first = ChatModel(conversationId: sam.nodeId.string, session: rig.session)
        await first.attachLocation()
        #expect(first.location?.asksConsent == true)
        await first.location?.acceptConsent()
        first.location?.clear()
        let group = await rig.group([sam, priya], createdBy: sam)
        let second = ChatModel(conversationId: group.id, session: rig.session)
        await second.attachLocation()
        #expect(second.location?.asksConsent == false)
        #expect(second.location?.staged?.status == .acquiring)
        second.location?.clear()
    }

    /// A yes given in a DM never stands for Nearby, whose post reaches everyone in range unencrypted: its own disclosure
    /// opens there. A yes given in Nearby covers DMs and groups.
    @Test func nearbyAsksForItsOwnConsent() async {
        let location = LocationRig(consented: false)
        let rig = rig(location)
        let direct = ChatModel(conversationId: sam.nodeId.string, session: rig.session)
        await direct.attachLocation()
        await direct.location?.acceptConsent()
        direct.location?.clear()
        let room = ChatModel(conversationId: Conversations.nearby, session: rig.session)
        await room.attachLocation()
        #expect(room.location?.asksConsent == true, "a DM's yes does not stand for Nearby")
        await room.location?.acceptConsent()
        #expect(location.preferences.locationRoomConsented)
        room.location?.clear()
        location.preferences.locationConsented = false
        let other = ChatModel(conversationId: priya.nodeId.string, session: rig.session)
        await other.attachLocation()
        #expect(other.location?.asksConsent == false, "Nearby's yes covers a DM")
        other.location?.clear()
    }

    /// Knit leaving the screen freezes a location still being found, and coming back opens a fresh window.
    @Test func leavingKnitFreezesAndReturningLooksAgain() async throws {
        let location = LocationRig()
        let model = ChatModel(conversationId: sam.nodeId.string, session: rig(location).session)
        try await stage(model, location, accuracy: 40)
        model.leave()
        await eventually { location.source.listeners == 0 }
        #expect(model.location?.staged?.status == .ready)
        await model.returned()
        await eventually { location.source.listeners == 1 }
        model.location?.clear()
    }

    /// `-demoLocation` hands the composer a fixed point in place of the phone's: no test sends the lab's position.
    @Test func demoLocationIsALaunchOption() {
        #expect(LaunchOptions(arguments: ["Knit", "-seedDemo", "-demoLocation"]).demoLocation)
        #expect(!LaunchOptions(arguments: ["Knit", "-seedDemo"]).demoLocation)
    }

    /// A whole stage and send notes the composer's states and never a coordinate.
    @Test func aStageAndSendLogsNoCoordinate() async throws {
        let location = LocationRig()
        let rig = rig(location)
        let model = ChatModel(conversationId: sam.nodeId.string, session: rig.session)
        try await stage(model, location, accuracy: 3)
        await eventually { model.location?.staged?.status == .ready }
        #expect(await model.send())
        let lines = location.lines.withLock(\.self).joined(separator: "\n")
        #expect(!lines.isEmpty)
        for digits in ["37", "421998", "122", "084"] {
            #expect(!lines.contains(digits), "\(lines)")
        }
    }
}
