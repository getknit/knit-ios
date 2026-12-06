import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Phase 3b's review batch on engines of this port (the `pqxdh` contract, §8 to §10, revisions 15 and 16): the kind loss's
/// re-seal of the whole unacked day, an unreadable lock leaving the frame for the replay, the at-once burst through the
/// engine, and the roster's shared reset budget.
@Suite struct PostQuantumBatchLabTests {
    let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private static let minute: Int64 = 60_000

    private func engine(
        _ peer: TestPeer, keychain: KeptSecretStore, stores: MeshStores = .inMemory(), configuration: MeshConfiguration = .postQuantumOn,
        wall: Int64 = EngineFixture.start, seed: UInt64
    ) throws -> EngineFixture {
        try EngineFixture.ratcheting(peer, stores: stores, keychain: keychain, wall: wall, configuration: configuration, seed: seed)
    }

    @discardableResult
    private func send(_ lab: EngineLab, _ from: Int, _ to: Int, _ text: String) throws -> String {
        let record = try #require(lab[from].engine.sendDirectMessage(text, to: lab[to].me.nodeId))
        lab.carry()
        return record.id
    }

    private func resetLines(_ fixture: EngineFixture) -> Int {
        fixture.log.all.filter { $0.contains("ratchet reset to") }.count
    }

    // MARK: The kind loss's re-seal

    /// Alice's DM waits for bob's key, and is flushed later under her classical init, so its `sentAt` predates that init.
    /// Bob, who holds her locked, reads it read-only beside his own pending v4 init (F4); his init beats hers by kind, and
    /// her re-seal of the whole unacked day brings the DM again: once in bob's thread, its id signed twice.
    @Test func aDMFlushedUnderTheAbandonedInitIsSealedAgainOnce() throws {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 12),
        ])
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 1, to: 0)])
        #expect(lab[1].postQuantum(of: alice)?.kem != nil, "bob holds alice locked")
        let record = try #require(lab[0].engine.sendDirectMessage("waited for a key", to: bob.nodeId))
        #expect(lab[0].stores.messages.message(record.id)?.pendingKey == true)
        try send(lab, 1, 0, "bob's v4 opener")
        lab.advance(Self.minute)
        // Bob's profile reaches alice, his pqkeys never: she flushes the DM under a classical init.
        lab[0].deliver(try lab[1].ownProfileFrame(), from: bob)
        lab.carry()
        // Bob, his own v4 init pending, reads her classical frame read-only and counts nothing (§8, revision 25, F4).
        #expect(lab[1].engine.postQuantumCounts.pqDowngradeRefused == 0, "read as a follow-up, never counted")
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.type != .pqkeys } else { true } }
        }
        lab.look(2)
        #expect(lab.thread(1, with: 0).filter { $0.hasPrefix(record.id) }.count == 1, "delivered once")
        let signatures = Set(lab[0].transport.written(.chat).filter { $0.envelope.id == record.id }.map(\.wire.sig))
        #expect(signatures.count == 2, "the flush and one re-seal")
    }

    // MARK: An unreadable lock

    /// A classical init whose sender's lock cannot be read is refused uncounted (brief 1) and left for the replay, its id
    /// reopened: once the lock reads again, the replay opens it.
    @Test func anUnreadableLockLeavesTheInitForTheReplay() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let fixture = try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), stores: stores, seed: 11)
        let android = try AndroidPeer(bob)
        try fixture.pin(android)
        peers.answersUnreadableLocks = true
        let now = fixture.clock.wallMilliseconds()
        let frame = try android.dm(
            "while the lock is unreadable", to: alice, prekey: try fixture.ourPrekey(), id: frameIdOf("unreadable"), sentAt: now)
        fixture.deliver(frame, from: android)
        #expect(fixture.engine.dropped[.ratchetDowngradeRefused] == 1)
        #expect(fixture.engine.postQuantumCounts.pqDowngradeRefused == 0, "an unreadable lock refuses without counting")
        #expect(fixture.stores.messages.message(frameIdOf("unreadable")) == nil)
        #expect(fixture.log.all.contains { $0.contains("left for the replay: its sender's lock could not be read") })
        peers.answersUnreadableLocks = false
        fixture.engine.replayFailedRatchetOpens()
        #expect(fixture.stores.messages.message(frameIdOf("unreadable"))?.body == "while the lock is unreadable")
    }

    /// The same for a v1 DM addressed to us.
    @Test func anUnreadableLockLeavesTheV1DirectMessageForTheReplay() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let fixture = try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), stores: stores, seed: 11)
        let android = try AndroidPeer(bob)
        try fixture.pin(android)
        peers.answersUnreadableLocks = true
        let frame = try bob.directMessage(
            "v1, unreadable lock", to: alice, id: frameIdOf("v1-unreadable"), sentAt: fixture.clock.wallMilliseconds())
        fixture.deliver(frame, from: bob)
        #expect(fixture.engine.dropped[.storeRefused] == 1 && fixture.stores.messages.message(frameIdOf("v1-unreadable")) == nil)
        peers.answersUnreadableLocks = false
        fixture.engine.replayFailedRatchetOpens()
        #expect(fixture.stores.messages.message(frameIdOf("v1-unreadable"))?.body == "v1, unreadable lock")
    }

    // MARK: The burst through the engine

    /// Our id first, and `count` peers with a classical session each, accepted and active, all of them relaunched with
    /// post-quantum on six minutes later, past the responder's skew wait; nothing linked yet.
    private func burst(_ count: Int) throws -> EngineLab {
        let peers = (1...(count + 25)).map { TestPeer(seed: $0) }.sorted { $0.nodeId < $1.nodeId }
        let all = Array(peers.prefix(count + 1))
        let keychains = all.map { KeptSecretStore($0.keys.storedForm) }
        let stores = all.map { _ in MeshStores.inMemory() }
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        var fixtures: [EngineFixture] = []
        for (index, peer) in all.enumerated() {
            fixtures.append(
                try engine(peer, keychain: keychains[index], stores: stores[index], configuration: off, seed: 100 + UInt64(index)))
        }
        let lab = EngineLab(fixtures)
        for index in 1...count {
            lab.link(0, index)
            try send(lab, index, 0, "hello")
            try send(lab, 0, index, "hi")
            lab.unlink(0, index)
        }
        lab.advance(6 * Self.minute)
        for (index, peer) in all.enumerated() {
            let wall = lab[index].clock.wallMilliseconds()
            lab.replace(
                index, with: try engine(peer, keychain: keychains[index], stores: stores[index], wall: wall, seed: 200 + UInt64(index)))
        }
        return lab
    }

    /// Four at-once re-roots wait unanswered; the fifth goes once their slots free, 15 minutes on, at the heal.
    @Test func theFifthAtOnceReRootGoesOnceASlotFrees() throws {
        let lab = try burst(5)
        for index in 1...5 {
            lab.link(0, index, holding: [(from: 0, to: index)])
        }
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 4)
        lab.advance(PqRootPacer.slotMilliseconds + Self.minute)
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 5, "the fifth went at the heal")
    }

    /// Answered at once, each slot frees at the next pin, and the hour's cap stops the 31st.
    @Test func noMoreThanThirtyAtOnceReRootsGoInAnHour() throws {
        let lab = try burst(31)
        for index in 1...31 {
            lab.link(0, index)
        }
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == PqRootPacer.maxPerHour)
    }

    // MARK: The roster's budget

    /// One accepted contact and forty identities known only from the rosters of six groups, each pinned and so locked, each
    /// sending a classical init with no session: the contact is reset at once, the roster's peers at most four in the hour,
    /// the rest declined and counted (the `pqxdh` contract, §8, revision 16).
    @Test func rosterOnlyPeersShareFourResetsAnHourAndAContactIsResetAtOnce() throws {
        let fixture = try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11)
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
        // In the keep set first. A roster-only peer stays under the churn limit (revision 39), so they come at its refill.
        for (index, android) in ([fork] + roster).enumerated() {
            fixture.clock.advance(PqKeysChurn.refillMilliseconds)
            fixture.deliver(try android.peer.pqKeys(version: start, id: frameIdOf("pqkeys-\(index)"), sentAt: start), from: android.peer)
        }
        #expect(roster.allSatisfy { fixture.postQuantum(of: $0.peer)?.isPinned == true })
        let prekey = try fixture.ourPrekey()
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try fork.dm("from the fork", to: alice, prekey: prekey, id: frameIdOf("fork"), sentAt: now), from: fork)
        #expect(resetLines(fixture) == 1, "the direct contact is reset at once")
        for (index, android) in roster.enumerated() {
            fixture.deliver(
                try android.dm("from the roster", to: alice, prekey: prekey, id: frameIdOf("roster-\(index)"), sentAt: now), from: android)
        }
        #expect(resetLines(fixture) == 1 + PqRosterResetBudget.perHour, "at most four toward the roster in the hour")
        #expect(fixture.engine.postQuantumCounts.pqRosterResetsDeclined == 40 - PqRosterResetBudget.perHour)
        #expect(fixture.engine.postQuantumCounts.pqDowngradeRefused == 41)
    }

    /// A re-root over our own pending classical init re-seals our whole unacked day to the peer (the `pqxdh` contract, §9,
    /// revision 18): the opener sealed under that init is signed once more and lands once.
    @Test func aReRootOverOurPendingClassicalInitReSealsTheDay() throws {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        let dropPq: ([EngineLab.Carried]) -> [EngineLab.Carried] = { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.type != .pqkeys } else { true } }
        }
        lab.release(from: 0, to: 1, order: dropPq)
        lab.hold(from: 0, to: 1)
        // Bob's side stays held, so alice's classical first contact stays pending.
        let first = try #require(lab[0].engine.sendDirectMessage("under the classical init", to: bob.nodeId)).id
        lab.carry()
        lab.advance(Self.minute)
        lab[0].deliver(try lab[1].ownProfileFrame(), from: bob)
        lab[0].deliver(try lab[1].ownPqKeys(), from: bob)
        lab.carry()
        try send(lab, 0, 1, "on the new root")
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 1)
        let signatures = Set(lab[0].transport.written(.chat).filter { $0.envelope.id == first }.map(\.wire.sig))
        #expect(signatures.count == 2, "the opener, and one re-seal")
        lab.release(from: 0, to: 1)
        lab.release(from: 1, to: 0, order: dropPq)
        lab.look(2)
        #expect(lab.thread(1, with: 0).filter { $0.hasPrefix(first) }.count == 1, "delivered once")
    }
}
