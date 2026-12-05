import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The downgrade lock's profile half and the keep set (the `pqxdh` contract, §5 and §8, revisions 1, 4 and 10; ADR
/// 2026-12.w2fp): once a peer in the keep set has its ML-DSA key pinned, no profile, contact card or failed read clears its
/// ratchet bits or its prekey; a pinned stranger's profile still clears them, until the stranger is accepted; the sticky
/// `CAP_PQ` is recorded in every mode; and a session alone never puts a stranger in the keep set.
@Suite struct MeshEnginePqLockTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let pqBits = Capabilities.local.union(.pq).rawValue

    /// Alice, post-quantum on, holding `peer`'s profile with its prekey, the ratchet's bits and `CAP_PQ`, and its `pqkeys`,
    /// and with `peer` accepted, so in her keep set, unless `accepted` says not.
    private func locked(_ peer: TestPeer, stores: MeshStores = .inMemory(), accepted: Bool = true) throws -> EngineFixture {
        let alices = try EngineFixture.postQuantum(alice, stores: stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        if accepted {
            alices.stores.conversations.accept(peer.nodeId.string)
        }
        let now = alices.clock.wallMilliseconds()
        let profile = try peer.profile(version: now, publishedAt: now, capabilities: pqBits, prekey: try peer.prekey(id: 1), pqv: now)
        alices.deliver(profile, from: peer)
        alices.deliver(try peer.pqKeys(version: now, id: frameIdOf("pq-\(peer.nodeId)"), sentAt: now), from: peer)
        #expect(alices.postQuantum(of: peer)?.isPinned == true)
        return alices
    }

    @Test func noLaterProfileClearsALockedPeersRatchetBitsOrPrekey() throws {
        let alices = try locked(bob)
        let now = alices.clock.wallMilliseconds()
        // Carol, never locked, is the control: the same profile clears hers, as FSR §2.1 has it.
        alices.deliver(
            try carol.profile(version: now, publishedAt: now, capabilities: pqBits, prekey: try carol.prekey(id: 1)), from: carol)
        for peer in [bob, carol] {
            alices.deliver(try peer.profile(version: now + 10, publishedAt: now + 10, capabilities: 0xF), from: peer)
        }
        let bobs = try #require(alices.stores.peers.peer(bob.nodeId))
        #expect(Capabilities(rawValue: bobs.capabilities ?? 0).isSuperset(of: .ratchetSuite) && bobs.prekey?.id == 1)
        #expect(!Capabilities(rawValue: bobs.capabilities ?? 0).contains(.pq), "the row follows the profile")
        #expect(alices.postQuantum(of: bob)?.capable == true, "the sticky bit stays where it is kept")
        let carols = try #require(alices.stores.peers.peer(carol.nodeId))
        #expect(carols.capabilities == 0xF && carols.prekey == nil)
        // A verified new prekey still moves.
        alices.deliver(
            try bob.profile(version: now + 20, publishedAt: now + 20, capabilities: 0xF, prekey: try bob.prekey(id: 2)), from: bob)
        #expect(alices.stores.peers.peer(bob.nodeId)?.prekey?.id == 2)
    }

    /// A pinned stranger is not locked (revision 10): its profile without the bits or a prekey clears them, as FSR §2.1 has
    /// it. Once the user accepts it, it is locked, and a later such profile clears nothing; `CAP_PQ` stays sticky throughout.
    @Test func aPinnedStrangerIsLockedOnlyOnceAccepted() throws {
        let alices = try locked(bob, accepted: false)
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.profile(version: now + 10, publishedAt: now + 10, capabilities: 0xF), from: bob)
        let cleared = try #require(alices.stores.peers.peer(bob.nodeId))
        #expect(cleared.capabilities == 0xF && cleared.prekey == nil, "a stranger's profile clears its pins")
        #expect(alices.postQuantum(of: bob)?.isPinned == true && alices.postQuantum(of: bob)?.capable == true)
        alices.deliver(
            try bob.profile(version: now + 20, publishedAt: now + 20, capabilities: pqBits, prekey: try bob.prekey(id: 2)), from: bob)
        alices.stores.conversations.accept(bob.nodeId.string)
        alices.deliver(try bob.profile(version: now + 30, publishedAt: now + 30, capabilities: 0xF), from: bob)
        let kept = try #require(alices.stores.peers.peer(bob.nodeId))
        #expect(Capabilities(rawValue: kept.capabilities ?? 0).isSuperset(of: .ratchetSuite) && kept.prekey?.id == 2, "now locked")
    }

    /// A profile whose row or lock cannot be read writes nothing: no fresh row over a lock it could not see.
    @Test func aProfileWhoseReadFailsWritesNothing() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try locked(bob, stores: stores)
        let before = try #require(stores.peers.peer(bob.nodeId))
        let now = alices.clock.wallMilliseconds()
        for failing in [\RefusingPeerStore.failsPeerReads, \.failsPostQuantumReads] {
            peers[keyPath: failing] = true
            alices.deliver(try bob.profile(name: "Changed", version: now + 10, publishedAt: now + 10, capabilities: 0xF), from: bob)
            peers[keyPath: failing] = false
            #expect(stores.peers.peer(bob.nodeId) == before)
        }
        #expect(alices.log.all.contains { $0.contains("its sender's row could not be read") })
    }

    /// A contact card whose read of the row failed builds a fresh row, and the store's guard keeps the lock under it.
    @Test func aContactCardOntoALockedRowKeepsTheLock() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let alices = try locked(bob, stores: stores)
        peers.failsPeerReads = true
        let card = ContactCard.Card(nodeId: bob.nodeId, bundle: bob.keys.bundle.encoded, name: "Bob", spools: [], issuedAt: 0)
        _ = alices.engine.addContact(card, from: .link, unblock: false)
        peers.failsPeerReads = false
        let row = try #require(stores.peers.peer(bob.nodeId))
        #expect(Capabilities(rawValue: row.capabilities ?? 0).isSuperset(of: .ratchetSuite) && row.prekey?.id == 1)
        #expect(alices.postQuantum(of: bob)?.isPinned == true)
    }

    /// The keep set is acceptance alone (revision 4): 33 strangers who each opened a session and carry `CAP_PQ` with a `pqv`
    /// just ahead of our clock are pinned from the flood, and get no keep-set status, no key request and a place in the
    /// stranger pool only, which keeps to its cap.
    @Test func sessionsAloneBuyNoKeepSetStatus() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        alices.link(carol)
        let prekey = try alices.ourPrekey()
        let now = alices.clock.wallMilliseconds()
        let sybils = try (100..<133).map { try AndroidPeer(TestPeer(seed: $0)) }
        alices.transport.clear()
        for (index, sybil) in sybils.enumerated() {
            let capabilities = AndroidPeer.capabilities | Capabilities.pq.rawValue
            let profile = try sybil.peer.profile(publishedAt: now, capabilities: capabilities, prekey: sybil.prekey.info, pqv: now + 60_000)
            alices.deliver(profile, from: sybil.peer)
            alices.deliver(try sybil.dm("hello", to: alice, prekey: prekey, id: frameIdOf("hello-\(index)"), sentAt: now), from: sybil)
            alices.deliver(try sybil.peer.pqKeys(version: now, id: frameIdOf("sybil-\(index)"), sentAt: now), from: sybil)
            // Each kept after the one before, so the pool's order is the flood's, and past the churn bucket's refill.
            alices.clock.advance(PqKeysChurn.refillMilliseconds)
        }
        alices.advance(1000)
        #expect(alices.engine.postQuantumCounts.pqKeysPinned == sybils.count, "a stranger's keys pin from the flood")
        #expect(alices.stores.contactRequests.requests().count <= 32)
        for sybil in sybils {
            // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
            let unit = alices.stores.transactor.atomically { () -> Bool? in alices.engine.inPqKeepSet(sybil.nodeId, blocked: []) }
            #expect(unit == .committed(false))
        }
        #expect(alices.transport.written(.keyRequest).isEmpty)
        let entries = alices.stores.peers.pqKeysFrameEntries()
        #expect(entries.count < sybils.count && entries.reduce(0) { $0 + $1.byteCount } <= PqKeysPool.poolCapBytes)
        #expect(!entries.contains { $0.nodeId == sybils[0].nodeId }, "the oldest stranger's frame went first")
    }

    /// Every reset this build seals stamps both floors' stamps, on the row and in memory (the crypto design pass's B1).
    @Test func aResetStampsTheUndecryptableFloorBesideTheReplacementFloor() throws {
        let fixture = try EngineFixture.ratcheting(alice)
        let android = try AndroidPeer(bob)
        try fixture.pin(android)
        guard case .sent = fixture.engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("our reset goes")
            return
        }
        let session = try #require(fixture.ratchetRecords(of: bob).session)
        #expect(session.lastResetSentAt > 0 && session.lastUnreadableResetAt == session.lastResetSentAt)
        let stamped = fixture.engine.ratchet.lastResetSentAt[bob.nodeId]
        #expect(stamped == session.lastResetSentAt && fixture.engine.ratchet.lastUnreadableResetAt[bob.nodeId] == stamped)
    }
}
