import Foundation
import KnitControl
import KnitCrypto
import KnitMesh
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

/// The control surface on its own: what the app's bridge relies on beyond what `PeerNodeTests` covers through the
/// peer, namely changing the node through another front, `stop` and `start`, and the event lines.
@Suite(.timeLimit(.minutes(1))) struct MeshControlTests {
    @Test func readyNamesTheNodeAndItsDetails() throws {
        let rig = ControlRig()
        let ready = try rig.object(rig.control.ready)
        #expect(ready["event"] as? String == "ready")
        #expect(ready["nodeId"] as? String == rig.keys.nodeId.string)
        #expect(ready["host"] as? String == "test")
    }

    @Test func changesGoThroughTheActionsGiven() async throws {
        let actions = RecordingActions(me: fixtureNodeId(1))
        let rig = ControlRig(actions: actions)
        let peer = fixtureNodeId(4)
        let room = try await rig.send(#"{"cmd":"room","text":"hi"}"#)
        #expect(room["id"] as? String == "room-hi")
        let direct = try await rig.send(#"{"cmd":"dm","to":"\#(peer)","text":"psst"}"#)
        #expect(direct["id"] as? String == "dm-psst")
        #expect(direct["pendingKey"] as? Bool == false)
        _ = try await rig.send(#"{"cmd":"accept","conv":"\#(peer)"}"#)
        _ = try await rig.send(#"{"cmd":"name","name":"Near"}"#)
        _ = try await rig.send(#"{"cmd":"avatar","jpeg":"AQID"}"#)
        _ = try await rig.send(#"{"cmd":"avatar","clear":true}"#)
        _ = try await rig.send(#"{"cmd":"stop"}"#)
        _ = try await rig.send(#"{"cmd":"start"}"#)
        #expect(
            actions.calls == [
                "room hi", "dm \(peer) psst", "accept \(peer)", "profile Near  false", "avatar 3 bytes", "avatar cleared", "stop", "start",
            ],
            "the actions heard every change, in order"
        )
        #expect(rig.stores.messages.messages(in: Conversations.nearby).isEmpty, "the mesh itself posted nothing")
    }

    @Test func whatTheActionsRefuseIsRefused() async throws {
        let rig = ControlRig(actions: RecordingActions(me: fixtureNodeId(1), refuses: true))
        let room = try await rig.send(#"{"cmd":"room","text":"hi"}"#)
        #expect(room["ok"] as? Bool == false)
        let direct = try await rig.send(#"{"cmd":"dm","to":"\#(fixtureNodeId(4))","text":"psst"}"#)
        #expect(direct["ok"] as? Bool == false)
        let lines = [
            #"{"cmd":"group-create","members":[]}"#,
            #"{"cmd":"group-send","conv":"g-1","text":"hi"}"#,
            #"{"cmd":"group-rename","conv":"g-1","name":"x"}"#,
            #"{"cmd":"group-leave","conv":"g-1"}"#,
        ]
        for line in lines {
            let reply = try await rig.send(line)
            #expect(reply["ok"] as? Bool == false, "\(line)")
            #expect((reply["error"] as? String)?.isEmpty == false)
        }
    }

    @Test func groupCommandsGoThroughTheActionsGiven() async throws {
        let actions = RecordingActions(me: fixtureNodeId(1))
        let rig = ControlRig(actions: actions)
        let peer = fixtureNodeId(4)
        let made = try await rig.send(#"{"cmd":"group-create","members":["\#(peer)"]}"#)
        #expect(made["id"] as? String == "g-1" && made["reply"] as? String == "group-create")
        let sent = try await rig.send(#"{"cmd":"group-send","conv":"g-1","text":"hi"}"#)
        #expect(sent["id"] as? String == "group-hi" && sent["pendingKey"] as? Bool == false)
        let renamed = try await rig.send(#"{"cmd":"group-rename","conv":"g-1","name":"Pair"}"#)
        #expect(renamed["name"] as? String == "Pair")
        let left = try await rig.send(#"{"cmd":"group-leave","conv":"g-1"}"#)
        #expect(left["conv"] as? String == "g-1")
        #expect(actions.calls == ["group-create \(peer)", "group-send g-1 hi", "group-rename g-1 Pair", "group-leave g-1"])
    }

    @Test func groupsListsEveryGroupHeldAndStatusCountsThem() async throws {
        let rig = ControlRig()
        let me = rig.keys.nodeId.string
        rig.stores.groups.save(GroupRecord(id: "g-2", name: "Two", createdBy: me, createdAt: 1, roster: [GroupMember(nodeId: me)]))
        rig.stores.groups.save(GroupRecord(id: "g-1", createdBy: me, createdAt: 1, hasLeft: true, roster: [GroupMember(nodeId: me)]))
        let listed = try #require(try await rig.send(#"{"cmd":"groups"}"#)["groups"] as? [[String: Any]])
        #expect(listed.map { $0["id"] as? String } == ["g-1", "g-2"])
        #expect(listed.map { $0["left"] as? Bool } == [true, false])
        #expect(try await rig.send(#"{"cmd":"status"}"#)["groups"] as? Int == 2)
    }

    @Test func stopAndStartSayWhetherTheMeshRuns() async throws {
        let rig = ControlRig()
        let started = try await rig.send(#"{"cmd":"start"}"#)
        #expect(started["running"] as? Bool == true)
        #expect(try await rig.send(#"{"cmd":"status"}"#)["running"] as? Bool == true)
        let stopped = try await rig.send(#"{"cmd":"stop","tag":"s"}"#)
        #expect(stopped["reply"] as? String == "stop")
        #expect(stopped["running"] as? Bool == false)
        #expect(stopped["tag"] as? String == "s")
    }

    @Test func quitIsAnsweredAndMarked() async throws {
        let rig = ControlRig()
        let reply = await rig.control.handle(#"{"cmd":"quit"}"#)
        #expect(reply.quits)
        #expect(try rig.object(reply.line)["reply"] as? String == "quit")
        #expect(await rig.control.handle(#"{"cmd":"status"}"#).quits == false)
    }

    /// The spool plane's key (ADR 2026-11.adrq, P4b1): handles and counts, and no relay address, token or scope id.
    @Test func statusCarriesTheSpoolPlane() async throws {
        let rig = ControlRig()
        let status = try await rig.send(#"{"cmd":"status"}"#)
        let spool = try #require(status["spool"] as? [String: Any])
        #expect(spool["paused"] is Bool)
        #expect(spool["scopes"] as? Int == 0)
        #expect((spool["relays"] as? [Any])?.isEmpty == true, "a mesh made with no socket factory carries no relay")
        let counts = try #require(spool["counts"] as? [String: Any])
        #expect(counts["unreadableTables"] as? Int == 0 && counts["delivered"] as? Int == 0)
        let line = try #require(String(data: try JSONSerialization.data(withJSONObject: spool), encoding: .utf8))
        #expect(!line.contains("://") && !line.contains("k="), "no address in the key")
    }

    @Test func statusCarriesTheDetails() async throws {
        let rig = ControlRig()
        let status = try await rig.send(#"{"cmd":"status"}"#)
        #expect(status["host"] as? String == "test")
        #expect(status["nodeId"] as? String == rig.keys.nodeId.string)
        #expect(status["memoryKb"] == nil, "a host that samples nothing adds nothing")
        #expect(status["seeking"] as? Bool == false, "a peer at the front never seeks")
        #expect(status["seekWakes"] as? Int == 0)
        #expect(status["seekSpells"] as? Int == 0)
        #expect(status["groupCustodyRefused"] as? Int == 0, "Android's name for custody's group gate refusals")
        #expect(status["custodyOversizeRefused"] as? Int == 0, "Android's name for custody's byte cap refusals")
        #expect(status["profileOversizeRefused"] as? Int == 0, "Android's name for the profile cap's refusals, door and custody")
        // Post-quantum's pins and refusals, one name each on both phones, and this port's door and churn refusals (the
        // `pqxdh` contract, §10).
        for key in [
            "pqRoots", "pqDowngradeRefused", "pqReRootsSent", "pqRosterResetsDeclined", "pqKeysPinned", "pqPinRefused", "pqKeysDoorRefused",
            "pqKeysChurnRefused",
            "pqKeysChecked", "pqKeysVersionRefused",
            "pqKeysAsked", "pqKeysServed",
            "pqKeysAnswersSkipped", "pqKeysWantsRefused",
        ] {
            #expect(status[key] as? Int == 0, "\(key)")
        }
        // The paced answers' four, under the keys Android's `metricsJson` reports (the `custody-carry-policy` contract, §8).
        for key in ["custodyRoundsCut", "custodyAnswersCutShort", "custodyNotKept", "custodyReoffersHeld"] {
            #expect(status[key] as? Int == 0, "\(key)")
        }
        // The link proof's three, one name each on both phones (the `link-hello-proof` contract, §9).
        #expect(status["linksProven"] as? Int == 0)
        #expect(status["linkProofFailed"] as? Int == 0)
        #expect(status["linkClaimRefused"] as? Int == 0)
        // The seal's three, one name each on both phones (the `link-seal` contract, §9).
        #expect(status["linksSealed"] as? Int == 0)
        #expect(status["linkSealFailed"] as? Int == 0)
        #expect(status["linkSealRefused"] as? Int == 0)
        // The bits the harness reads to know the build reads tags, and the presence keys' counts (ADR 2026-11.sv5t).
        #expect(status["capabilities"] as? String == "1c015f")
        let keys = try #require(status["presenceKeys"] as? [String: Any])
        #expect(keys["stored"] as? Int == 0)
        #expect(keys["replaced"] as? Int == 0)
        #expect(keys["leavers"] as? Int == 0)
        // Our own keys' counts (ADR 2026-11.prsp): none minted by a mesh that sends none, and never a key.
        #expect(keys["sent"] as? Int == 0 && keys["rotations"] as? Int == 0 && keys["marksDurable"] as? Int == 0)
        #expect(keys["ownGeneration"] is NSNull || keys["ownGeneration"] == nil)
        #expect(keys["key"] == nil)
    }

    @Test func statusSaysWhenTheLinksSeek() async throws {
        // A radio that cannot seek, like this one, still has the link manager's word for it.
        let rig = ControlRig()
        await rig.mesh.start()
        await rig.mesh.setInBackground(true)
        let status = try await rig.send(#"{"cmd":"status"}"#)
        #expect(status["seeking"] as? Bool == true, "in the background with no link")
        #expect(status["seekSpells"] as? Int == 1)
    }

    @Test func statusReadsTheSampleEachTime() async throws {
        let reads = Lock(0)
        let rig = ControlRig {
            let count = reads.withLock { reads in
                reads += 1
                return reads
            }
            // A sampled field never replaces one the mesh reports.
            return ["memoryKb": .int(Int64(count * 100)), "links": .int(99)]
        }
        #expect(try await rig.send(#"{"cmd":"status"}"#)["memoryKb"] as? Int == 100)
        let again = try await rig.send(#"{"cmd":"status"}"#)
        #expect(again["memoryKb"] as? Int == 200)
        #expect(again["links"] as? Int == 0)
        #expect(try rig.object(rig.control.ready)["memoryKb"] == nil, "ready carries the details alone")
    }

    /// A sampled field the host also passes as a detail is the sampled one: it is read now, and the detail at start.
    @Test func aSampleReplacesADetailOfTheSameName() async throws {
        let rig = ControlRig { ["host": "sampled"] }
        #expect(try await rig.send(#"{"cmd":"status"}"#)["host"] as? String == "sampled")
        #expect(try rig.object(rig.control.ready)["host"] as? String == "test")
    }

    @Test func peersComeInNodeIdOrder() async throws {
        let rig = ControlRig()
        let ids = [fixtureNodeId(9), fixtureNodeId(8)]
        for id in ids {
            rig.stores.peers.upsert(PeerRecord(nodeId: id, name: "", status: "", publicKey: "", updatedAt: 1))
        }
        let peers = try #require(try await rig.send(#"{"cmd":"peers"}"#)["peers"] as? [[String: Any]])
        #expect(peers.compactMap { $0["peer"] as? String } == ids.sorted().map(\.string))
    }

    @Test func peersNameThePrekeyPinnedForThemOrNull() async throws {
        // An interop run reads it to see a peer's prekey taken in (ADR 2026-10.5sk9).
        let rig = ControlRig()
        let pinned = fixtureNodeId(8)
        let bare = fixtureNodeId(9)
        let prekey = PrekeyInfo(id: 3, pub: fixtureBytes(32, seed: 1), sig: fixtureBytes(64, seed: 2))
        rig.stores.peers.upsert(PeerRecord(nodeId: pinned, name: "", status: "", publicKey: "", updatedAt: 1, prekey: prekey))
        rig.stores.peers.upsert(PeerRecord(nodeId: bare, name: "", status: "", publicKey: "", updatedAt: 1))
        let peers = try #require(try await rig.send(#"{"cmd":"peers"}"#)["peers"] as? [[String: Any]])
        #expect(peers.first { $0["peer"] as? String == pinned.string }?["prekeyId"] as? Int == 3)
        #expect(peers.first { $0["peer"] as? String == bare.string }?["prekeyId"] is NSNull)
    }

    @Test func linkEventsNameOnlyThePeersThatChanged() async throws {
        let rig = ControlRig()
        let first = Neighbor(nodeId: fixtureNodeId(4))
        let second = Neighbor(nodeId: fixtureNodeId(5))
        let up = try await rig.report(.neighborsChanged([first]))
        #expect(up.map { $0["peer"] as? String } == [first.nodeId.string])
        #expect(up.first?["up"] as? Bool == true)
        let changed = try await rig.report(.neighborsChanged([second]))
        #expect(changed.map { $0["peer"] as? String } == [second.nodeId.string, first.nodeId.string])
        #expect(changed.map { $0["up"] as? Bool } == [true, false])
        #expect(try await rig.report(.neighborsChanged([second])).isEmpty, "nothing changed")
    }

    @Test func everyOtherEventIsALine() async throws {
        let rig = ControlRig()
        let record = MessageRecord(
            id: "m1", senderId: fixtureNodeId(4), recipientId: nil, conversationId: Conversations.nearby, body: "hi", sentAt: 5
        )
        let message = try #require(try await rig.report(.received(record, isRequest: false)).first)
        #expect(message["event"] as? String == "message")
        #expect(message["body"] as? String == "hi")
        #expect(message["request"] as? Bool == false)
        #expect(try await rig.report(.delivered(messageId: "m1")).first?["event"] as? String == "delivered")
        #expect(try await rig.report(.sent(messageId: "m1")).first?["event"] as? String == "sent")
        #expect(try await rig.report(.radioChanged(.off)).first?["state"] as? String == "off")
        #expect(try await rig.report(.peerUpdated(fixtureNodeId(4))).isEmpty, "a peer never pinned has no profile to show")
        let hash = BlobHash(of: Array("a photo".utf8))
        let arrived = try #require(try await rig.report(.attachmentArrived(hash)).first)
        #expect(arrived["event"] as? String == "attachment" && arrived["hash"] as? String == hash.string)
        let trimmed = try #require(try await rig.report(.trimmed(conversations: ["nearby", "g-1"])).first)
        #expect(trimmed["event"] as? String == "trimmed" && trimmed["convs"] as? [String] == ["nearby", "g-1"])
    }

    @Test func aGroupChangeNamesTheGroupAsHeld() async throws {
        let rig = ControlRig()
        let member = fixtureNodeId(4).string
        let group = GroupRecord(
            id: "g-1",
            name: "Hikers",
            createdBy: member,
            createdAt: 1,
            roster: [GroupMember(nodeId: member), GroupMember(nodeId: "gone", departed: true, leftAt: 2)]
        )
        rig.stores.groups.save(group)
        let line = try #require(try await rig.report(.groupChanged("g-1")).first)
        #expect(line["event"] as? String == "group")
        #expect(line["name"] as? String == "Hikers")
        #expect(line["members"] as? [String] == [member])
        #expect(line["departed"] as? [String] == ["gone"])
        #expect(line["left"] as? Bool == false)
        #expect(try await rig.report(.groupChanged("g-unknown")).isEmpty, "a group not held has nothing to show")
    }
}

/// A control surface over a real ``Mesh`` on a radio that goes nowhere.
struct ControlRig {
    let keys: IdentityKeys
    let stores = MeshStores.inMemory()
    let mesh: Mesh
    let control: MeshControl

    init(
        actions: (any ControlActions)? = nil,
        sample: (@Sendable () -> [String: JSONValue])? = nil,
        configuration: MeshConfiguration = MeshConfiguration(),
        readsFiles: Bool = true
    ) {
        guard let made = IdentityKeys(signingSeed: fixtureBytes(32, seed: 1), agreementScalar: fixtureBytes(32, seed: 101)) else {
            fatalError("fixed seeds make valid keys")
        }
        keys = made
        let clock = StillClock()
        mesh = Mesh(
            identity: made,
            deviceTag: nil,
            stores: stores,
            radio: QuietRadio(),
            clock: clock,
            random: SystemRandomNumberGenerator(),
            configuration: configuration,
            log: SilentLog()
        )
        control = MeshControl(
            bundle: made.bundle,
            mesh: mesh,
            actions: actions,
            stores: stores,
            clock: clock,
            details: ["host": "test"],
            sample: sample,
            readsFiles: readsFiles
        )
    }

    func object(_ line: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    func send(_ line: String) async throws -> [String: Any] {
        try object(await control.handle(line).line)
    }

    func report(_ event: MeshEvent) async throws -> [[String: Any]] {
        try await control.report(event).map(object)
    }
}

/// Clocks that stand still; a sleeper waits until it is cancelled.
private final class StillClock: MeshClock {
    func wallMilliseconds() -> Int64 {
        1_790_300_000_000
    }

    func monotonicMilliseconds() -> Int64 {
        1000
    }

    func sleep(untilMonotonic _: Int64) async throws {
        try await Task.sleep(for: .seconds(3600))
    }
}

/// A radio that goes nowhere and reports nothing.
private final class QuietRadio: Radio {
    let advertisesServiceData = true
    let dialsGattPeers = false
    let servesDoorbell = false
    let events = AsyncStream<RadioEvent> { _ in
        // Nothing to report.
    }

    func start() {
        // Nothing to power.
    }

    func stop() {
        // Nothing to power down.
    }

    func advertise(_: AdvertPayload) {
        // Nobody listens.
    }

    func dial(_: RadioAddress, psm _: UInt16) -> ChannelID {
        ChannelID(1)
    }

    func writeKeyShare(_: [UInt8], sealer _: LinkSealer?, to _: ChannelID) {
        // Nothing reads it.
    }

    func seal(_: ChannelID, with _: LinkSealer) {
        // Nothing reads it.
    }

    func write(_: [UInt8], to _: ChannelID) {
        // Nowhere to write.
    }

    func close(_: ChannelID) {
        // Nothing open.
    }
}
