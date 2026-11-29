import KnitMesh
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

extension MeshTests {
    /// The actor's two contact-request calls reach the engine (ADR 2026-11.a25p): the profile's scan verifies, and a
    /// dismissal removes the request and remembers its init.
    @Test func theProfilesScanAndADismissalGoThroughTheMesh() async throws {
        let rig = rig()
        await rig.mesh.start()
        await linkBob(rig)
        let profile = try bob.profile(publishedAt: EngineFixture.start)
        await rig.mesh.process(.received(channel, LinkRig.admittedRecord(profile)))
        await rig.mesh.verifyFromScan(bob.nodeId)
        #expect(rig.stores.peers.verifiedNodeIds() == [bob.nodeId])

        let eph = [UInt8](repeating: 4, count: 32)
        rig.stores.contactRequests.record(ContactRequest(peer: bob.nodeId, firstSeenAt: EngineFixture.start, initEph: eph))
        await rig.mesh.dismissContactRequest(bob.nodeId)
        #expect(rig.stores.contactRequests.request(of: bob.nodeId) == nil)
        #expect(rig.stores.contactRequests.isDismissed(bob.nodeId, initEph: eph))
    }
}
