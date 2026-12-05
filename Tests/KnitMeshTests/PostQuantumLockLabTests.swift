import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The downgrade lock and the re-root across engines of this port (the `pqxdh` contract, §8 and §9; phase 3b): a locked
/// peer's classical init refused, counted and answered with a v4 reset that heals the pair, a pinned stranger's opened as
/// before, a v1 DM refused, no v1 and no classical init to a locked peer, and the at-once and next-seal re-roots.
@Suite struct PostQuantumLockLabTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private static let day: Int64 = 86_400_000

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

    /// The flagged inits node `from` wrote to node `to` with no row behind them, each id once however often custody served it:
    /// its resets and re-roots, with their versions.
    private func resets(_ lab: EngineLab, from: Int, to: Int) throws -> [Int] {
        var seen = Set<String>()
        return try lab[from].transport.written(.chat).compactMap { written -> Int? in
            guard written.envelope.recipientId == lab[to].me.nodeId.string, lab[from].stores.messages.message(written.envelope.id) == nil,
                seen.insert(written.envelope.id).inserted,
                let enc = try ChatContent(decoding: written.envelope.payload).enc, let header = enc.ratchet,
                header.initial != nil, header.flags & RatchetHeader.resetFlag != 0
            else {
                return nil
            }
            return enc.version
        }
    }

    /// Alice (0) has pinned Bob's (1) `pqkeys`, Bob has not pinned hers: his copy was lost on the way. Alice accepted Bob when
    /// `accepted`, so she holds him locked.
    private func asymmetric(accepted: Bool) throws -> EngineLab {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 12),
        ])
        if accepted {
            lab[0].stores.conversations.accept(bob.nodeId.string)
        }
        lab.link(0, 1, holding: [(from: 0, to: 1)])
        lab.release(from: 0, to: 1) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.type != .pqkeys } else { true } }
        }
        #expect(lab[0].postQuantum(of: bob)?.kem != nil && lab[1].postQuantum(of: alice)?.kem == nil)
        return lab
    }

    @Test func aLockedPeersClassicalInitIsRefusedCountedAndHealedByOneV4Reset() throws {
        let lab = try asymmetric(accepted: true)
        let id = try send(lab, 1, 0, "hello from an old session")
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1)
        #expect(try resets(lab, from: 0, to: 1) == [EncEnvelope.Version.pqInit], "one v4 reset, at a threshold of one")
        // Bob adopted it over his own classical init and sealed his DM again under it, under its own id.
        #expect(lab.thread(0, with: 1).contains { $0.hasPrefix(id) }, "the refused DM came back")
        try send(lab, 0, 1, "and back")
        lab.expectConverged(0, 1, atLeast: 2, "after the lock's reset")
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1, "counted once")
    }

    @Test func aPinnedStrangersClassicalInitOpensWithNoCount() throws {
        let lab = try asymmetric(accepted: false)
        try send(lab, 1, 0, "hello, stranger")
        #expect(lab.thread(0, with: 1).count == 1)
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 0)
        #expect(try resets(lab, from: 0, to: 1).isEmpty)
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == false)
    }

    @Test func aV1DirectMessageFromALockedPeerIsRefusedAndResetOnlyWhenSignedSinceThePin() throws {
        let lab = try asymmetric(accepted: true)
        let pinnedAt = try #require(lab[0].postQuantum(of: bob)?.pinnedAt)
        let skew = WireProtocol.maxFutureSkewMilliseconds
        let old = try bob.directMessage("before the pin", to: alice, id: frameIdOf("v1-old"), sentAt: pinnedAt - skew - 1)
        lab[0].deliver(old, from: bob)
        #expect(lab[0].engine.dropped[.ratchetDowngradeRefused] == 1 && lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1)
        #expect(lab[0].stores.messages.message(frameIdOf("v1-old")) == nil)
        #expect(try resets(lab, from: 0, to: 1).isEmpty, "the peer's past: no reset")
        let fresh = try bob.directMessage("since the pin", to: alice, id: frameIdOf("v1-new"), sentAt: pinnedAt - skew)
        lab[0].deliver(fresh, from: bob)
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 2)
        #expect(try resets(lab, from: 0, to: 1) == [EncEnvelope.Version.pqInit])
    }

    @Test func noV1AndNoClassicalInitToALockedPeerTheDMWaitsForThePin() throws {
        let fixture = try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11)
        let android = try AndroidPeer(bob)
        try fixture.pin(android)
        fixture.stores.conversations.accept(bob.nodeId.string)
        let start = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.pqKeys(version: start, id: frameIdOf("pqkeys-1"), sentAt: start), from: bob)
        #expect(fixture.postQuantum(of: bob)?.kem != nil)
        // Its prekey ages past 28 days: bob is locked and this phone is not ready toward him.
        fixture.advance(29 * Self.day)
        fixture.transport.clear()
        let record = try #require(fixture.engine.sendDirectMessage("waits", to: bob.nodeId))
        #expect(fixture.transport.written(.chat).isEmpty, "neither v1 nor a classical init")
        #expect(fixture.stores.messages.message(record.id)?.pendingKey == true)
        let now = fixture.clock.wallMilliseconds()
        fixture.deliver(try bob.pqKeys(version: now, id: frameIdOf("pqkeys-2"), sentAt: now, kemId: 2, kemSeed: 2), from: bob)
        let sent = try #require(fixture.transport.written(.chat).first { $0.envelope.id == record.id })
        #expect(try ChatContent(decoding: sent.envelope.payload).enc?.version == EncEnvelope.Version.pqInit, "the pin flushed it, v4")
        #expect(fixture.stores.messages.message(record.id)?.pendingKey == false)
    }

    // MARK: The re-root

    /// Alice (0) and Bob (1) on a classical session made with post-quantum off, then both launched with it on, over the same
    /// stores and keychains, `idle` later; linked again with each having accepted the other when `accepted`.
    private func relaunched(idle: Int64, accepted: Bool) throws -> EngineLab {
        let keychains = [KeptSecretStore(alice.keys.storedForm), KeptSecretStore(bob.keys.storedForm)]
        let stores = [MeshStores.inMemory(), MeshStores.inMemory()]
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        let peers = [alice, bob]
        var fixtures: [EngineFixture] = []
        for index in 0..<2 {
            fixtures.append(
                try engine(peers[index], keychain: keychains[index], stores: stores[index], configuration: off, seed: 11 + UInt64(index)))
        }
        let lab = EngineLab(fixtures)
        lab.link(0, 1)
        try send(lab, 1, 0, "classical hello")
        if accepted {
            try send(lab, 0, 1, "classical answer")
        }
        lab.advance(idle)
        for index in 0..<2 {
            let wall = lab[index].clock.wallMilliseconds()
            lab.replace(
                index,
                with: try engine(peers[index], keychain: keychains[index], stores: stores[index], wall: wall, seed: 21 + UInt64(index)))
        }
        lab.link(0, 1)
        return lab
    }

    private var smaller: Int { alice.nodeId < bob.nodeId ? 0 : 1 }

    @Test func anActiveAcceptedSessionReRootsAtOnceFromTheSmallerId() throws {
        let lab = try relaunched(idle: 600_000, accepted: true)
        let (small, large) = (smaller, 1 - smaller)
        #expect(lab[small].engine.postQuantumCounts.pqReRootsSent == 1 && lab[large].engine.postQuantumCounts.pqReRootsSent == 0)
        let sent = try resets(lab, from: small, to: large)
        #expect(sent == [EncEnvelope.Version.pqInit])
        try send(lab, large, small, "on the new root")
        try send(lab, small, large, "and back")
        lab.expectConverged(0, 1, atLeast: 4, "after the re-root")
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
        #expect(lab[1].engine.ratchet.session(of: alice.nodeId)?.pq.postQuantum == true)
    }

    @Test func aStrangerIsNotReRootedBeforeAcceptAndIsAfter() throws {
        // Only bob wrote: alice never accepted him. Whichever id is smaller, nobody re-roots at once yet.
        let lab = try relaunched(idle: 600_000, accepted: false)
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 0 && lab[1].engine.postQuantumCounts.pqReRootsSent == 0)
        guard smaller == 0 else {
            return
        }
        lab[0].engine.accept(bob.nodeId.string)
        lab.carry()
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 1, "entering the keep set re-roots")
    }

    @Test func aDormantSessionReRootsOnlyAtTheNextUserDM() throws {
        let lab = try relaunched(idle: 8 * Self.day, accepted: true)
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 0 && lab[1].engine.postQuantumCounts.pqReRootsSent == 0)
        let large = 1 - smaller
        let id = try send(lab, large, 1 - large, "after a long while")
        #expect(lab[large].engine.postQuantumCounts.pqReRootsSent == 1)
        let order = lab[large].transport.written(.chat).map(\.envelope.id)
        let dm = try #require(order.firstIndex(of: id))
        #expect(try resets(lab, from: large, to: 1 - large) == [EncEnvelope.Version.pqInit])
        #expect(order.prefix(dm).contains { lab[large].stores.messages.message($0) == nil }, "the re-root went first")
        try send(lab, 1 - large, large, "read it")
        lab.expectConverged(0, 1, atLeast: 3, "a dormant session")
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
    }
}
