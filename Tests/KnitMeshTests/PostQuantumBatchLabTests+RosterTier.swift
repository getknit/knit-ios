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

    /// The pool's ranking (revision 39): the roster tier is exactly what the keep set keeps beyond the direct contacts, an
    /// accepted group's members; a member of a group never accepted is in the pool, linked or a stranger.
    @Test func onlyAnAcceptedGroupsMemberRanksInTheRosterTier() throws {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11)
        let (coMember, unaccepted, linked, contact) = (TestPeer(seed: 700), TestPeer(seed: 701), TestPeer(seed: 702), TestPeer(seed: 703))
        let accepted = try #require(fixture.engine.createGroup(with: [coMember.nodeId]))
        fixture.stores.conversations.accept(accepted.id)
        let roster = [unaccepted, linked].map { GroupMember(nodeId: $0.nodeId.string) }
        fixture.stores.groups.save(GroupRecord(id: "g-unaccepted", createdBy: unaccepted.nodeId.string, createdAt: 1, roster: roster))
        fixture.link(linked)
        fixture.stores.conversations.accept(contact.nodeId.string)
        let ranks = fixture.stores.transactor.atomically { () -> [PqKeysPool.Rank]? in
            let rank = fixture.engine.pqKeysRanking()
            return [coMember, unaccepted, linked, contact].map { rank($0.nodeId) }
        }
        guard case .committed(let read) = ranks else {
            Issue.record("the ranking's unit commits")
            return
        }
        #expect(read == [.roster, .stranger, .known, .keep])
    }

    /// A stranger's groups, never accepted, flood minted identities whose frames we keep: they are strangers in the pool and
    /// go there, and an accepted co-member's frame, kept first, stays, so we stay ready toward it.
    @Test func mintedIdentitiesInGroupsNeverAcceptedNeverEvictAnAcceptedCoMember() throws {
        let fixture = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11)
        let coMember = TestPeer(seed: 700)
        let accepted = try #require(fixture.engine.createGroup(with: [coMember.nodeId]))
        fixture.stores.conversations.accept(accepted.id)
        let minted = (0..<300).map { index -> NodeId in
            let bytes = [0xEE, UInt8(index >> 8), UInt8(index & 0xFF)] + [UInt8](repeating: 1, count: NodeId.byteCount - 3)
            return NodeId(bytes: bytes) ?? coMember.nodeId
        }
        for start in stride(from: 0, to: minted.count, by: 30) {
            let roster = minted[start..<start + 30].map { GroupMember(nodeId: $0.string) }
            fixture.stores.groups.save(GroupRecord(id: "flood-\(start)", createdBy: minted[start].string, createdAt: 1, roster: roster))
        }
        for (index, sender) in ([coMember.nodeId] + minted).enumerated() {
            let filler = WireEnvelope(relay: false, sig: fixtureBytes(64, seed: index), signed: fixtureBytes(9000, seed: index + 100))
            #expect(fixture.stores.peers.keepPqKeysFrame(filler, of: sender, version: 1, storedAt: Int64(index + 1)))
        }
        let trigger = TestPeer(seed: 704)
        try fixture.pin(AndroidPeer(trigger))
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try trigger.pqKeys(version: now, id: frameIdOf("over"), sentAt: now), from: trigger)
        let held = Set(fixture.stores.peers.pqKeysFrameEntries().map(\.nodeId))
        #expect(held.contains(coMember.nodeId), "the accepted co-member's frame stays")
        #expect(held.intersection(minted).count * 9064 <= PqKeysPool.poolCapBytes, "the flood went down to the pool's cap")
    }
}
