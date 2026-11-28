import Foundation
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The plane a message's first evidence came by, through the engine (knit-next ADR 2026-10.e42d; ADR 2026-11.adrq, G4): a
/// frame's route becomes a plane in one place (``RatchetInbound/Route/plane``), a delivered row records its route's plane
/// at its first write, and the receipt that flips our tick records the plane of the frame that carried it, a sealed ✓✓'s
/// or a DM's inline acks, the first evidence winning. Alice is an Android phone with the ratchet (``AndroidPeer``); a pulled
/// copy reaches the iPhone through the spool's door (``MeshEngine/receiveFromSpool(_:relay:)``), a radio copy off a link.
@Suite struct DeliveryPlaneEngineTests {
    private let me: TestPeer
    private let alice: TestPeer
    /// A carrier that hands a frame over by radio.
    private let carol = TestPeer(seed: 3)
    private let relay = SpoolRelayHandle(number: 1)
    private var now: Int64 { EngineFixture.start }
    private var sweep: Int64 { MeshConfiguration().sweepMilliseconds }

    init() {
        let pair = [TestPeer(seed: 1), TestPeer(seed: 2)].sorted { $0.nodeId < $1.nodeId }
        me = pair[0]
        alice = pair[1]
    }

    /// The iPhone, Alice's Android phone, and our prekey, which she seals to.
    private struct Rig {
        let iphone: EngineFixture
        let android: AndroidPeer
        let prekey: PeerPrekey
    }

    /// The iPhone with the switch on over `stores`, and Alice pinned.
    private func rig(stores: MeshStores = .inMemory()) throws -> Rig {
        let iphone = try EngineFixture.ratcheting(me, stores: stores)
        let android = try AndroidPeer(alice)
        try iphone.pin(android)
        return Rig(iphone: iphone, android: android, prekey: try iphone.ourPrekey())
    }

    /// `frame` pulled from the relay into `iphone`.
    @discardableResult
    private func pulled(_ frame: TestFrame, into iphone: EngineFixture) throws -> ScopeHeal.Settlement {
        let candidate = try SpoolCandidates.candidate(frame, for: me, with: alice, now: iphone.clock.wallMilliseconds())
        return iphone.engine.receiveFromSpool(candidate, relay: relay)
    }

    /// One of our DMs to Alice, its tick not yet flipped.
    private func ourDM(_ iphone: EngineFixture, _ text: String = "hi") throws -> String {
        let id = try #require(iphone.engine.sendDirectMessage(text, to: alice.nodeId)).id
        _ = iphone.engine.drainEvents()
        #expect(iphone.stores.messages.message(id)?.delivered == false)
        return id
    }

    /// Alice's sealed ✓✓ for `ours`, under the frame id `tag` names.
    private func sealedTick(_ android: AndroidPeer, for ours: String, _ tag: String, prekey: PeerPrekey) throws -> TestFrame {
        let receipt = MessageContent(body: "", ctl: MessageContent.Control.receipt, ack: ours)
        return try android.dm(receipt, to: me, prekey: prekey, id: frameIdOf(tag), sentAt: now)
    }

    /// Alice's plain DM carrying `ours`'s tick inline, under the frame id `tag` names.
    private func inlineAck(_ android: AndroidPeer, for ours: String, _ tag: String, prekey: PeerPrekey) throws -> TestFrame {
        try android.dm(MessageContent(body: "got it", acks: [ours]), to: me, prekey: prekey, id: frameIdOf(tag), sentAt: now)
    }

    private func plane(_ id: String, in iphone: EngineFixture) -> DeliveryPlane? {
        iphone.stores.messages.message(id)?.receivedVia
    }

    @Test func eachSourceIsOnePlane() {
        // `planeOf`, `InboundPipeline.kt:800-811`: a spool's source is the Internet; a link names its radio; our own custody,
        // which Kotlin never replays from, keeps no plane.
        #expect(RatchetInbound.Route(source: .spool, signed: true, origin: .firstVerdict, wire: nil).plane == .internet)
        #expect(RatchetInbound.Route(hop: carol.nodeId, signed: true, origin: .firstVerdict).plane == .bluetooth)
        #expect(RatchetInbound.Route(hop: nil, signed: true, origin: .startReplay).plane == .unknown)
        #expect(RatchetInbound.Route(hop: nil, signed: true, origin: .firstVerdict).plane == .unknown)
    }

    // MARK: Someone else's DM

    @Test func aDmPulledFromTheSpoolIsStoredAsInternet() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let frame = try android.dm("over the relay", to: me, prekey: prekey, id: frameIdOf("pulled"), sentAt: now)
        #expect(try pulled(frame, into: iphone) == .delivered(keptLive: true))
        #expect(iphone.stores.messages.message(frameIdOf("pulled"))?.body == "over the relay")
        #expect(plane(frameIdOf("pulled"), in: iphone) == .internet)
        let announced = receivedRecords(in: iphone.engine.drainEvents())
        #expect(announced.map(\.receivedVia) == [.internet], "the row announced carries it")
    }

    @Test func aDmOffALinkIsStoredAsBluetooth() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        iphone.deliver(try android.dm("by radio", to: me, prekey: prekey, id: frameIdOf("radio"), sentAt: now), from: android)
        #expect(plane(frameIdOf("radio"), in: iphone) == .bluetooth)
    }

    @Test func aRadioCopyAfterTheSpoolsRewritesNothing() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let frame = try android.dm("both ways", to: me, prekey: prekey, id: frameIdOf("both"), sentAt: now)
        try pulled(frame, into: iphone)
        iphone.deliverPastRouter(frame, from: carol)
        #expect(plane(frameIdOf("both"), in: iphone) == .internet)
    }

    @Test func aSpoolCopyAfterTheRadiosRewritesNothing() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let frame = try android.dm("both ways", to: me, prekey: prekey, id: frameIdOf("both"), sentAt: now)
        iphone.deliver(frame, from: android)
        iphone.clock.advance(SeenSetWindow.milliseconds)
        try pulled(frame, into: iphone)
        #expect(plane(frameIdOf("both"), in: iphone) == .bluetooth)
    }

    // MARK: Our DM's tick

    @Test func aSealedTickPulledFromTheSpoolMarksOurDmInternet() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let ours = try ourDM(iphone)
        try pulled(try sealedTick(android, for: ours, "tick", prekey: prekey), into: iphone)
        let row = try #require(iphone.stores.messages.message(ours))
        #expect(row.delivered && row.receivedVia == .internet)
        #expect(deliveredIds(in: iphone.engine.drainEvents()) == [ours])
    }

    @Test func aSealedTickOffALinkMarksOurDmBluetooth() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let ours = try ourDM(iphone)
        iphone.deliver(try sealedTick(android, for: ours, "tick", prekey: prekey), from: android)
        #expect(iphone.stores.messages.message(ours)?.delivered == true)
        #expect(plane(ours, in: iphone) == .bluetooth)
    }

    @Test func inlineAcksInsideASpoolDmMarkOurDmInternet() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let ours = try ourDM(iphone)
        try pulled(try inlineAck(android, for: ours, "reply", prekey: prekey), into: iphone)
        #expect(iphone.stores.messages.message(ours)?.delivered == true)
        #expect(plane(ours, in: iphone) == .internet)
        #expect(plane(frameIdOf("reply"), in: iphone) == .internet, "and the DM that carried them")
    }

    @Test func aSpoolTickThenAnInlineAckOnARadioDmKeepsInternet() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let ours = try ourDM(iphone)
        try pulled(try sealedTick(android, for: ours, "tick", prekey: prekey), into: iphone)
        _ = iphone.engine.drainEvents()
        iphone.deliver(try inlineAck(android, for: ours, "reply", prekey: prekey), from: android)
        #expect(iphone.stores.messages.message(frameIdOf("reply")) != nil, "the radio DM delivered")
        #expect(plane(ours, in: iphone) == .internet, "the first evidence stands")
        #expect(deliveredIds(in: iphone.engine.drainEvents()).isEmpty, "and the tick flipped once")
    }

    @Test func anInlineAckOnARadioDmThenASpoolTickKeepsBluetooth() throws {
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let ours = try ourDM(iphone)
        iphone.deliver(try inlineAck(android, for: ours, "reply", prekey: prekey), from: android)
        #expect(plane(ours, in: iphone) == .bluetooth)
        _ = iphone.engine.drainEvents()
        #expect(try pulled(try sealedTick(android, for: ours, "tick", prekey: prekey), into: iphone) == .delivered(keptLive: true))
        #expect(plane(ours, in: iphone) == .bluetooth, "the first evidence stands")
        #expect(deliveredIds(in: iphone.engine.drainEvents()).isEmpty, "and the tick flipped once")
    }

    @Test func aCleartextReceiptOffALinkMarksOurDmBluetooth() throws {
        // A v1 DM's cleartext receipt (`handleReceipt`), which never rides a spool scope.
        let iphone = EngineFixture(me)
        try iphone.pin(alice)
        let ours = try #require(iphone.engine.sendDirectMessage("hi", to: alice.nodeId)).id
        iphone.deliver(try alice.receipt(for: ours, id: frameIdOf("receipt")), from: alice)
        #expect(iphone.stores.messages.message(ours)?.delivered == true)
        #expect(plane(ours, in: iphone) == .bluetooth)
    }

    // MARK: A unit that fails

    @Test(arguments: StoreKind.allCases)
    func aSpoolDmWhoseUnitFailsStaysInternetAtTheSweep(kind: StoreKind) throws {
        let directory = scratchDirectory("plane-sweep")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try kind.storesRefusingRows(blobs: directory, failures: ReportedFailures().record)
        let rig = try rig(stores: stores)
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let frame = try android.dm("kept", to: me, prekey: prekey, id: frameIdOf("kept"), sentAt: now)
        refusing.refusesRows = true
        try pulled(frame, into: iphone)
        refusing.refusesRows = false
        #expect(iphone.engine.dropped[.storeRefused] == 1)
        #expect(iphone.stores.messages.message(frameIdOf("kept")) == nil)

        iphone.advance(sweep)
        #expect(iphone.stores.messages.message(frameIdOf("kept"))?.body == "kept", "the sweep opened the copy kept")
        #expect(plane(frameIdOf("kept"), in: iphone) == .internet, "along the spool's route it was kept with")
    }

    @Test(arguments: StoreKind.allCases)
    func aRadioCopyThatCommitsBeforeTheSweepRecordsBluetoothAndTheSweepNothing(kind: StoreKind) throws {
        let directory = scratchDirectory("plane-radio-first")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try kind.storesRefusingRows(blobs: directory, failures: ReportedFailures().record)
        let rig = try rig(stores: stores)
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let frame = try android.dm("kept", to: me, prekey: prekey, id: frameIdOf("kept"), sentAt: now)
        refusing.refusesRows = true
        try pulled(frame, into: iphone)
        refusing.refusesRows = false
        _ = iphone.engine.drainEvents()

        // Through the guard the failure armed: her signed copy, off a link.
        iphone.deliver(frame, from: carol)
        #expect(plane(frameIdOf("kept"), in: iphone) == .bluetooth)
        #expect(receivedRecords(in: iphone.engine.drainEvents()).map(\.id) == [frameIdOf("kept")])

        iphone.advance(sweep)
        #expect(plane(frameIdOf("kept"), in: iphone) == .bluetooth, "the sweep's copy flipped nothing")
        #expect(receivedRecords(in: iphone.engine.drainEvents()).isEmpty, "and delivered nothing")
    }

    @Test(arguments: StoreKind.allCases)
    func aSpoolTickWhoseUnitFailsStaysInternetAtTheSweep(kind: StoreKind) throws {
        let directory = scratchDirectory("plane-tick-sweep")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try kind.storesRefusingOpens(blobs: directory, failures: ReportedFailures().record)
        let rig = try rig(stores: stores)
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let ours = try ourDM(iphone)
        refusing.refusesWrites = true
        try pulled(try sealedTick(android, for: ours, "tick", prekey: prekey), into: iphone)
        refusing.refusesWrites = false
        #expect(iphone.stores.messages.message(ours)?.delivered == false)

        iphone.advance(sweep)
        #expect(iphone.stores.messages.message(ours)?.delivered == true)
        #expect(plane(ours, in: iphone) == .internet)
    }

    // MARK: Our own custody

    @Test func theStartsReplayOfAPulledDmRecordsUnknown() throws {
        // The port's custody keeps no plane, so a pulled DM whose first delivery is the start's replay reads unknown.
        let directory = scratchDirectory("plane-start")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stores, refusing) = try StoreKind.memory.storesRefusingRows(blobs: directory, failures: ReportedFailures().record)
        let keychain = KeptSecretStore(me.keys.storedForm)
        let first = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        let android = try AndroidPeer(alice)
        try first.pin(android)
        let frame = try android.dm("replayed", to: me, prekey: try first.ourPrekey(), id: frameIdOf("replayed"), sentAt: now)
        refusing.refusesRows = true
        try pulled(frame, into: first)
        refusing.refusesRows = false
        #expect(stores.custody.contains(frameIdOf("replayed")) && stores.messages.message(frameIdOf("replayed")) == nil)

        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + 60_000)
        #expect(stores.messages.message(frameIdOf("replayed"))?.body == "replayed", "the start's replay delivered it")
        #expect(plane(frameIdOf("replayed"), in: restarted) == .unknown)
    }

    // MARK: A group's

    @Test func aGroupMessageRecordsItsRoutesPlane() throws {
        // No call site names a plane: a group frame, once a relay can carry one, reads its route's as a DM does.
        let iphone = EngineFixture(me)
        try iphone.pin(alice)
        let group = roster([alice, me], createdBy: alice)
        let radio = try alice.groupMessage("by radio", in: group, to: [me], id: frameIdOf("gm-radio"), sentAt: now)
        iphone.deliver(radio, from: alice)
        #expect(plane(frameIdOf("gm-radio"), in: iphone) == .bluetooth)
        let relayed = try alice.groupMessage("by relay", in: group, to: [me], id: frameIdOf("gm-relay"), sentAt: now + 1)
        iphone.engine.handleChat(
            relayed.envelope, route: RatchetInbound.Route(source: .spool, signed: true, origin: .firstVerdict, wire: relayed.wire))
        #expect(plane(frameIdOf("gm-relay"), in: iphone) == .internet)
        let replayed = try alice.groupMessage("out of custody", in: group, to: [me], id: frameIdOf("gm-custody"), sentAt: now + 2)
        let carried = CarriedFrame(envelope: replayed.envelope, sig: replayed.wire.sig, signed: replayed.wire.signed)
        iphone.engine.handleChat(replayed.envelope, route: RatchetInbound.Route(carried: carried, origin: .startReplay))
        #expect(plane(frameIdOf("gm-custody"), in: iphone) == .unknown)
    }

    @Test func aGroupRatchetMessageRecordsItsRoutesPlane() throws {
        // The group form's arm (`handleGroupRatchet` → `groupArrival` → `storeDelivered`): a row's first plane is permanent, so
        // a group frame a relay serves reads Internet once group scopes deliver, never a plane its arm fixed.
        let rig = try rig()
        let (iphone, android, prekey) = (rig.iphone, rig.android, rig.prekey)
        let group = iphone.holdGroup(with: [alice])
        let author = GroupFormAuthor(android, in: group.id)
        iphone.deliver(try author.seedDm(to: me, prekey: prekey, id: frameIdOf("seed"), sentAt: now), from: android)
        #expect(iphone.recvChains(group.id, from: alice).count == 1, "her seed adopted")

        let radio = try author.frame(group, id: frameIdOf("gr-radio"), body: "by radio", sentAt: now + 1)
        iphone.deliver(radio, from: alice)
        #expect(iphone.stores.messages.message(frameIdOf("gr-radio"))?.body == "by radio")
        #expect(plane(frameIdOf("gr-radio"), in: iphone) == .bluetooth)

        let relayed = try author.frame(group, id: frameIdOf("gr-relay"), body: "by relay", sentAt: now + 2)
        iphone.engine.handleChat(
            relayed.envelope, route: RatchetInbound.Route(source: .spool, signed: true, origin: .firstVerdict, wire: relayed.wire))
        #expect(iphone.stores.messages.message(frameIdOf("gr-relay"))?.body == "by relay")
        #expect(plane(frameIdOf("gr-relay"), in: iphone) == .internet)

        let replayed = try author.frame(group, id: frameIdOf("gr-custody"), body: "out of custody", sentAt: now + 3)
        let carried = CarriedFrame(envelope: replayed.envelope, sig: replayed.wire.sig, signed: replayed.wire.signed)
        iphone.engine.handleChat(replayed.envelope, route: RatchetInbound.Route(carried: carried, origin: .startReplay))
        #expect(iphone.stores.messages.message(frameIdOf("gr-custody"))?.body == "out of custody")
        #expect(plane(frameIdOf("gr-custody"), in: iphone) == .unknown)
    }
}
