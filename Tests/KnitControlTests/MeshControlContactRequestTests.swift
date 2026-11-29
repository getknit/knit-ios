import Foundation
import KnitMesh
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// A contact request over the control lines (ADR 2026-11.a25p): the event names its requester alone.
@Suite(.timeLimit(.minutes(1))) struct MeshControlContactRequestTests {
    @Test func aContactRequestIsReportedByItsRequester() async throws {
        let rig = ControlRig()
        let requester = fixtureNodeId(9)
        let line = try #require(try await rig.report(.contactRequested(requester)).first)
        #expect(line["event"] as? String == "contactRequest" && line["from"] as? String == requester.string)
        #expect(line.count == 2, "nothing more than who")
    }
}
