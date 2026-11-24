import Foundation
import KnitCrypto
import KnitMesh
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// A group's photo over the control lines (ADR 2026-11.ra3t): `group-photo` sets it through the node's actions, the
/// bridge reads no file a client names, and a group's lines carry the photo it decided on and the one it shows.
@Suite(.timeLimit(.minutes(1))) struct MeshControlGroupPhotoTests {
    @Test func aGroupPhotoGoesThroughTheActionsGiven() async throws {
        let actions = RecordingActions(me: fixtureNodeId(1))
        let rig = ControlRig(actions: actions)
        let set = try await rig.send(#"{"cmd":"group-photo","conv":"g-1","jpeg":"AQID"}"#)
        #expect(set["reply"] as? String == "group-photo" && set["id"] as? String == "g-1")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("group-photo-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await rig.send(#"{"cmd":"group-photo","conv":"g-1","path":"\#(file.path)"}"#)
        #expect(actions.calls == ["group-photo g-1 3", "group-photo g-1 4"])
        let missing = try await rig.send(#"{"cmd":"group-photo","conv":"g-1","path":"/nonexistent/knit.jpg"}"#)
        #expect(missing["ok"] as? Bool == false)
        #expect(actions.calls.count == 2, "a file that cannot be read sets nothing")
    }

    @Test func aRefusedGroupPhotoSaysSo() async throws {
        let rig = ControlRig(actions: RecordingActions(me: fixtureNodeId(1), refuses: true))
        let reply = try await rig.send(#"{"cmd":"group-photo","conv":"g-1","jpeg":"AQID"}"#)
        #expect(reply["ok"] as? Bool == false)
        #expect((reply["error"] as? String)?.isEmpty == false)
    }

    /// The app's bridge takes a photo as base64 only: a path would let a bridge client send any file in the sandbox to
    /// every neighbour as a photo, a profile photo as much as a group's.
    @Test func aNodeThatReadsNoFilesRefusesAPath() async throws {
        let actions = RecordingActions(me: fixtureNodeId(1))
        let rig = ControlRig(actions: actions, readsFiles: false)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-photo-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for line in [
            #"{"cmd":"group-photo","conv":"g-1","path":"\#(file.path)"}"#,
            #"{"cmd":"avatar","path":"\#(file.path)"}"#,
        ] {
            let reply = try await rig.send(line)
            #expect(reply["ok"] as? Bool == false, "\(line)")
        }
        #expect(actions.calls.isEmpty)
        #expect(try await rig.send(#"{"cmd":"group-photo","conv":"g-1","jpeg":"AQID"}"#)["id"] as? String == "g-1")
    }

    /// A group's lines name the photo it decided on and the one it shows, and print a decided value a peer wrote only when
    /// it is a blob hash.
    @Test func aGroupsLinesCarryItsPhotos() async throws {
        let rig = ControlRig()
        let me = rig.keys.nodeId.string
        let decided = BlobHash(of: Array("decided".utf8))
        let shown = BlobHash(of: Array("shown".utf8))
        rig.stores.groups.save(
            GroupRecord(
                id: "g-1", createdBy: me, createdAt: 1, photoHash: decided.string, photoShownHash: shown, roster: [GroupMember(nodeId: me)])
        )
        rig.stores.groups.save(
            GroupRecord(id: "g-2", createdBy: me, createdAt: 1, photoHash: "not a hash", roster: [GroupMember(nodeId: me)]))
        let listed = try #require(try await rig.send(#"{"cmd":"groups"}"#)["groups"] as? [[String: Any]])
        #expect(listed.map { $0["photoHash"] as? String } == [decided.string, nil])
        #expect(listed.map { $0["photoShownHash"] as? String } == [shown.string, nil])
        #expect(listed.last?["photoHash"] is NSNull)
    }
}
