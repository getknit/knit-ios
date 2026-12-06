import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Revision 39 of the `pqxdh` contract on one engine: an accepted contact rosters 40 identities it minted across 6 groups,
/// each publishing `pqkeys`. The roster-only frames stay under their tier's cap and under the churn limit, ranked apart
/// from the contact, whose frame is never evicted.
extension PostQuantumBatchLabTests {
    @Test func aContactsRosterOfMintedIdentitiesStaysInItsOwnTier() throws {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11)
        let fork = try AndroidPeer(TestPeer(seed: 500))
        let roster = try (0..<40).map { try AndroidPeer(TestPeer(seed: 600 + $0)) }
        let start = fixture.clock.wallMilliseconds()
        for android in [fork] + roster {
            try fixture.pin(android)
        }
        fixture.stores.conversations.accept(fork.nodeId.string)
        for group in 0..<6 {
            let members = roster.enumerated().filter { $0.offset % 6 == group }.map(\.element.nodeId)
            let created = try #require(fixture.engine.createGroup(with: members))
            fixture.stores.conversations.accept(created.id)
        }
        // At once, the roster-only senders meet the churn limit: past its burst of 32, the rest wait.
        for (index, android) in ([fork] + roster).enumerated() {
            fixture.deliver(try android.peer.pqKeys(version: start, id: frameIdOf("pqkeys-\(index)"), sentAt: start), from: android.peer)
        }
        #expect(fixture.engine.postQuantumCounts.pqKeysChurnRefused == 41 - PqKeysChurn.burst, "roster-only peers stay under it")
        #expect(fixture.postQuantum(of: fork.peer)?.isPinned == true, "the contact's frame went through")
        let entries = fixture.stores.peers.pqKeysFrameEntries()
        let rosterBytes = entries.filter { $0.nodeId != fork.nodeId }.reduce(0) { $0 + $1.byteCount }
        #expect(rosterBytes <= PqKeysPool.rosterCapBytes, "the roster-only frames fit their tier")
        #expect(entries.contains { $0.nodeId == fork.nodeId }, "and the contact's frame is kept")
    }
}
