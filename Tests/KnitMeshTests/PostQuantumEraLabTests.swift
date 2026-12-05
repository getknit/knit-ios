import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The lock and the re-root across their eras on two engines of this port (the `pqxdh` contract, §8 and §9, revisions 11 and
/// 13; brief 28): crossing re-roots with tails of the classical root in flight, a refused init re-served six hours on, a
/// re-root inside the peer's minute after our restart, the heuristic after a re-root, signatures per id, a flagged reset
/// counted once, an old opener read after the lock, and the at-once burst's fifth session waiting.
@Suite struct PostQuantumEraLabTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private static let minute: Int64 = 60_000
    private static let hour: Int64 = 3_600_000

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

    /// The `ratchet reset to` lines node `index` logged: its resets, never its re-roots.
    private func resetLines(_ lab: EngineLab, _ index: Int) -> Int {
        lab[index].log.all.filter { $0.contains("ratchet reset to") }.count
    }

    /// Without the `pqkeys` frames `drop` names, by sender index.
    private static func dropping(_ drop: Set<String>) -> ([EngineLab.Carried]) -> [EngineLab.Carried] {
        { items in
            items.filter { item in
                guard case .frame(let written) = item else {
                    return true
                }
                return written.envelope.type != .pqkeys || !drop.contains(written.envelope.senderId)
            }
        }
    }

    /// Alice (0) and Bob (1), post-quantum on, linked, each having pinned the other's `pqkeys` only when `aliceKeeps` and
    /// `bobKeeps` say so, and accepted the other when told. Bob's clock runs `bobAhead` ahead.
    private func pair(aliceKeeps: Bool, bobKeeps: Bool, aliceAccepts: Bool, bobAccepts: Bool, bobAhead: Int64 = 0) throws -> EngineLab {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), wall: EngineFixture.start + bobAhead, seed: 12),
        ])
        if aliceAccepts {
            lab[0].stores.conversations.accept(bob.nodeId.string)
        }
        if bobAccepts {
            lab[1].stores.conversations.accept(alice.nodeId.string)
        }
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        lab.release(from: 0, to: 1, order: Self.dropping(bobKeeps ? [] : [alice.nodeId.string]))
        lab.release(from: 1, to: 0, order: Self.dropping(aliceKeeps ? [] : [bob.nodeId.string]))
        #expect((lab[0].postQuantum(of: bob)?.kem != nil) == aliceKeeps && (lab[1].postQuantum(of: alice)?.kem != nil) == bobKeeps)
        return lab
    }

    /// Node `to` pins node `from`'s `pqkeys`, handed over directly.
    private func pin(_ lab: EngineLab, _ to: Int, of from: Int) throws {
        lab[to].deliver(try lab[from].ownPqKeys(), from: lab[from].me)
        lab.carry()
    }

    private var smaller: Int { alice.nodeId < bob.nodeId ? 0 : 1 }

    // MARK: Crossing re-roots

    /// Both re-root a classical session across each other while each has a tail sealed under it in flight (revision 11):
    /// the race overwrites the drained slot on both sides, and each re-seals its last day, so every DM lands once.
    @Test func crossingReRootsWithTailsInFlightDeliverEveryDMOnce() throws {
        let lab = try pair(aliceKeeps: false, bobKeeps: false, aliceAccepts: true, bobAccepts: true)
        try send(lab, 1, 0, "hello")
        try send(lab, 0, 1, "hi")
        // Held from here, the heal's asks for each other's pqkeys included, so nothing pins until handed over below.
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        let tails = [try send(lab, 0, 1, "alice's tail"), try send(lab, 1, 0, "bob's tail")]
        lab.advance(6 * Self.minute)
        try pin(lab, 0, of: 1)
        try pin(lab, 1, of: 0)
        let large = 1 - smaller
        try send(lab, large, smaller, "after, from the larger")
        #expect(lab[smaller].engine.postQuantumCounts.pqReRootsSent == 1 && lab[large].engine.postQuantumCounts.pqReRootsSent == 1)
        // The tails land after the re-roots, both ways: the race has already moved the drained slot past their root.
        let tailsLast: ([EngineLab.Carried]) -> [EngineLab.Carried] = { items in
            let isTail = { (item: EngineLab.Carried) in item.id.map { id in tails.contains { ExactKey($0) == ExactKey(id) } } ?? false }
            return items.filter { !isTail($0) } + items.filter(isTail)
        }
        lab.release(from: 0, to: 1, order: tailsLast)
        lab.release(from: 1, to: 0, order: tailsLast)
        try send(lab, 0, 1, "again")
        try send(lab, 1, 0, "and again")
        lab.look(3)
        lab.expectConverged(0, 1, atLeast: 7, "after crossing re-roots")
        for tail in tails {
            for index in 0..<2 {
                #expect(lab.thread(index, with: 1 - index).filter { $0.hasPrefix(tail) }.count == 1, "\(tail) once on node \(index)")
            }
        }
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
    }

    // MARK: The refusal across eras

    /// A refused classical init re-served six hours later, its sender's clock four minutes ahead so it still reads as live:
    /// our own post-quantum reset holds the session, so the peer adopts ours, and no second reset goes (revision 11, Q4).
    @Test func aRefusedInitReServedSixHoursLaterUnderSkewBuysNoSecondReset() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: true, bobAccepts: false, bobAhead: 4 * Self.minute)
        let id = try send(lab, 1, 0, "classical")
        let refused = try #require(lab[1].transport.written(.chat).first { $0.envelope.id == id })
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1 && resetLines(lab, 0) == 1)
        lab.unlink(0, 1)
        lab.advance(6 * Self.hour + Self.minute)
        lab[0].deliver(TestFrame(wire: refused.wire, envelope: refused.envelope), from: bob)
        #expect(resetLines(lab, 0) == 1, "at most one reset")
    }

    /// A flagged classical reset from a peer that locked us is refused at a threshold of one and answered with one reset; its
    /// re-served copies are counted as refusals (§10, revision 16) but buy no second reset (§8, revision 13).
    @Test func aFlaggedClassicalResetIsCountedOncePerEra() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: false, bobAccepts: true)
        try send(lab, 1, 0, "hello, stranger")
        try send(lab, 0, 1, "hi")
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 0, "a pinned stranger's init opens")
        lab[0].stores.conversations.accept(bob.nodeId.string)
        // Bob's clock alone moves on, so no heal fetches alice's pqkeys for him: his reset stays classical.
        lab[1].clock.advance(2 * Self.minute)
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's classical reset goes")
            return
        }
        lab.carry()
        let reset = try #require(lab[1].transport.written(.chat).last { lab[1].stores.messages.message($0.envelope.id) == nil })
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1 && resetLines(lab, 0) == 1, "refused at a threshold of one")
        lab[0].deliver(TestFrame(wire: reset.wire, envelope: reset.envelope), from: bob)
        lab.advance(11 * Self.minute)
        lab[0].deliver(TestFrame(wire: reset.wire, envelope: reset.envelope), from: bob)
        // The count may rise on a re-serve the router lets through (§10, revision 16); the reset never does.
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused >= 1)
        #expect(resetLines(lab, 0) == 1, "reset once")
    }

    /// The lock's reset makes bob seal his refused DM again under its own id, once, inside the router's ten minutes, which
    /// our reopened id lets through: two signatures for the id, the adoption's re-seal coalesced with the reset's ask.
    @Test func eachIdIsSignedOnceMoreAndItsReSealLandsInsideTheRoutersWindow() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: true, bobAccepts: false)
        let id = try send(lab, 1, 0, "refused, then sealed again")
        let signatures = Set(lab[1].transport.written(.chat).filter { $0.envelope.id == id }.map(\.wire.sig))
        #expect(signatures.count == 2, "the first seal and one re-seal")
        #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(id) }.count == 1, "delivered once, inside the window")
        lab.advance(12 * Self.minute)
        #expect(Set(lab[1].transport.written(.chat).filter { $0.envelope.id == id }.map(\.wire.sig)).count == 2, "acked: no second pass")
    }

    /// An opener's follow-up still in flight when its peer becomes locked and re-roots: it rides the init of the classical
    /// era the re-root drained, which is exempt from the refusal and read there. Every DM lands, and no reset goes.
    @Test func anOldOpenersFollowUpAfterTheLockAndTheReRootIsReadWithNoReset() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: false, bobAccepts: true)
        lab.hold(from: 0, to: 1)
        try send(lab, 1, 0, "opener")
        lab.hold(from: 1, to: 0)
        let tail = try send(lab, 1, 0, "follow-up on the opener's init")
        lab[0].engine.accept(bob.nodeId.string)
        lab.advance(6 * Self.minute)
        try send(lab, 0, 1, "after the lock")
        lab.release(from: 1, to: 0)
        lab.release(from: 0, to: 1)
        lab.look(3)
        #expect(lab.thread(0, with: 1).contains { $0.hasPrefix(tail) })
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 1, "the lock re-rooted the classical session")
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 0 && resetLines(lab, 0) == 0)
        lab.expectConverged(0, 1, atLeast: 3, "after the lock")
    }

    // MARK: The re-root against the floors

    /// Our reset, adopted by the peer, starts its minute; we restart, forgetting the answer floors, and our next DM re-roots
    /// inside that minute: the peer holds the re-root floored (knit-next ADR 2026-11.sfms) and adopts it once the minute is up.
    @Test func aReRootAfterARestartInsideThePeersMinuteIsHeldAndAdopted() throws {
        let aliceKeys = KeptSecretStore(alice.keys.storedForm)
        let aliceStores = MeshStores.inMemory()
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        let lab = EngineLab([
            try engine(alice, keychain: aliceKeys, stores: aliceStores, configuration: off, seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1)
        try send(lab, 1, 0, "hello")
        try send(lab, 0, 1, "hi")
        lab.advance(2 * Self.minute)
        // Alice, post-quantum off, resets: classical, and bob's minute starts as he adopts it.
        guard case .sent = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's classical reset goes")
            return
        }
        lab.carry()
        try send(lab, 1, 0, "ok")
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == false)
        lab.advance(5000)
        // Alice restarts with post-quantum on: her floors die with the process, and her next DM re-roots inside bob's minute.
        lab.replace(0, with: try engine(alice, keychain: aliceKeys, stores: aliceStores, wall: lab[0].clock.wallMilliseconds(), seed: 21))
        lab.link(0, 1)
        try pin(lab, 0, of: 1)
        #expect(lab[0].postQuantum(of: bob)?.kem != nil)
        let id = try send(lab, 0, 1, "after a restart")
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 1)
        #expect(lab[1].engine.flooredCounts.flooredResetsHeld >= 1, "held inside the peer's minute")
        lab.advance(Self.minute + 1000)
        lab.look(2)
        #expect(lab.thread(1, with: 0).contains { $0.hasPrefix(id) })
        #expect(lab[1].engine.ratchet.session(of: alice.nodeId)?.pq.postQuantum == true)
    }

    /// A re-root stamps `lastResetSentAt` alone (the `pqxdh` contract, §9): three unreadable frames after it still buy the
    /// heuristic's reset, its 6 h floor never started.
    @Test func aReRootThenThreeFailuresStillSendsTheReset() throws {
        let lab = try pair(aliceKeeps: false, bobKeeps: false, aliceAccepts: true, bobAccepts: true)
        try send(lab, 1, 0, "hello")
        try send(lab, 0, 1, "hi")
        lab.advance(6 * Self.minute)
        try pin(lab, 0, of: 1)
        try pin(lab, 1, of: 0)
        let (small, large) = (smaller, 1 - smaller)
        #expect(lab[small].engine.postQuantumCounts.pqReRootsSent == 1)
        try send(lab, large, small, "on the new root")
        lab.advance(2 * Self.minute)
        let sender = [alice, bob][large]
        let now = lab[small].clock.wallMilliseconds()
        for index in 0..<3 {
            let header = RatchetHeader(se: 7, ek: RatchetCrypto.generateKeyPair().publicKey, pe: 1, n: index)
            let (nonce, ct) = ([UInt8](repeating: 3, count: 12), [UInt8](repeating: 4, count: 40))
            let enc = EncEnvelope(version: EncEnvelope.Version.ratchet, nonce: nonce, ct: ct, keys: [], ratchet: header)
            let envelope = RelayEnvelope(
                type: .chat,
                id: frameIdOf("unreadable-\(index)"),
                senderId: sender.nodeId.string,
                sentAt: now,
                recipientId: lab[small].me.nodeId.string,
                payload: ChatContent(enc: enc).encoded
            )
            lab[small].deliver(try sender.signed(envelope), from: sender)
        }
        #expect(resetLines(lab, small) == 1, "the heuristic's reset went after the re-root")
    }

    // MARK: The burst

    /// The at-once re-roots of an update across five accepted active sessions: four go, the fifth waits for a slot.
    @Test func theFifthAtOnceReRootWaitsForASlot() throws {
        let peers = (1...30).map { TestPeer(seed: $0) }.sorted { $0.nodeId < $1.nodeId }
        let me = peers[0]
        let others = Array(peers[1...5])
        let keychains = ([me] + others).map { KeptSecretStore($0.keys.storedForm) }
        let stores = (0...5).map { _ in MeshStores.inMemory() }
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        var fixtures: [EngineFixture] = []
        for (index, peer) in ([me] + others).enumerated() {
            fixtures.append(
                try engine(peer, keychain: keychains[index], stores: stores[index], configuration: off, seed: 31 + UInt64(index)))
        }
        let lab = EngineLab(fixtures)
        for index in 1...5 {
            lab.link(0, index)
            try send(lab, index, 0, "hello")
            try send(lab, 0, index, "hi")
        }
        lab.advance(6 * Self.minute)
        for index in 0...5 {
            let peer = ([me] + others)[index]
            let wall = lab[index].clock.wallMilliseconds()
            lab.replace(
                index, with: try engine(peer, keychain: keychains[index], stores: stores[index], wall: wall, seed: 41 + UInt64(index)))
        }
        // Our side of each link held, so no re-root is answered and none frees its slot.
        for index in 1...5 {
            lab.link(0, index, holding: [(from: 0, to: index)])
        }
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == PqRootPacer.maxInFlight, "four in flight, the fifth waits")
        #expect(lab[0].engine.postQuantumState.pacer.inFlightCount <= PqRootPacer.maxInFlight)
    }
}

// MARK: The re-root over our pending reset

extension PostQuantumEraLabTests {
    /// A re-root over our own classical reset, which never reached the peer, asks what that reset asked (§9, revision 18): it
    /// carries `CTL_SESSION_RESET`, so the peer, who holds us locked, runs its reset arm and re-seals its unacked day on the
    /// new root. The peer's DM sealed on the era our reset left never reaches us as sealed (the drained root would still read
    /// it), so only that re-seal brings it: once. The reset stays held, so the peer never refuses it nor answers with a reset
    /// of its own; the larger id resets, and the classical root's responder, the smaller, waits out its skew, so no at-once
    /// re-root of its own goes inside the five minutes.
    @Test func aReRootOverOurHeldClassicalResetRunsThePeersResetArm() throws {
        let lab = try pair(aliceKeeps: false, bobKeeps: false, aliceAccepts: true, bobAccepts: true)
        let (me, peer) = (1 - smaller, smaller)
        try send(lab, me, peer, "hi")
        try send(lab, peer, me, "hello")
        try pin(lab, peer, of: me)
        #expect(lab[peer].engine.postQuantumCounts.pqReRootsSent == 0, "the classical root's responder waits out its skew")
        lab.hold(from: me, to: peer)
        lab.hold(from: peer, to: me)
        let before = lab[me].transport.written(.chat).count
        guard case .sent = lab[me].engine.sendRatchetReset(to: lab[peer].me.nodeId) else {
            Issue.record("the classical reset goes")
            return
        }
        lab.carry()
        let reset = Set(lab[me].transport.written(.chat).dropFirst(before).map(\.envelope.id))
        let pending = try #require(lab[me].engine.ratchet.session(of: lab[peer].me.nodeId))
        #expect(pending.weAreInitiator && !pending.confirmed && !pending.pq.postQuantum, "our classical reset is pending")
        let dark = try send(lab, peer, me, "sealed on the era the reset left")
        let original = try #require(lab.chats(from: peer, to: me, id: dark).first).wire.signed
        lab.advance(Self.minute + 1000)
        let roots = (lab[me].engine.postQuantumCounts.pqRoots, lab[peer].engine.postQuantumCounts.pqRoots)
        try pin(lab, me, of: peer)
        let mine = try send(lab, me, peer, "after the re-root")
        #expect(lab[me].engine.postQuantumCounts.pqReRootsSent == 1, "the DM's re-root replaced our pending reset")
        // The dark DM's first seal never reaches us; the reset never reaches the peer. Everything else does.
        settle(lab, me, peer, keeping: Self.without(original, ids: reset))
        let held = lab[me].stores.custody.frame(dark, now: lab[me].clock.wallMilliseconds())?.signed
        #expect(held != nil && held != original, "only the re-seal reached us")
        #expect(lab.thread(me, with: peer).filter { $0.hasPrefix(dark) }.count == 1, "the dark DM lands once, re-sealed")
        #expect(lab.thread(peer, with: me).filter { $0.hasPrefix(mine) }.count == 1, "our DM lands once")
        #expect(lab.seals(from: peer, to: me, id: dark) == 2, "the original and the reset arm's re-seal")
        #expect(lab[me].engine.postQuantumCounts.pqRoots > roots.0 && lab[peer].engine.postQuantumCounts.pqRoots > roots.1)
        #expect(lab[me].engine.ratchet.session(of: lab[peer].me.nodeId)?.pq.postQuantum == true)
        #expect(lab[peer].engine.ratchet.session(of: lab[me].me.nodeId)?.pq.postQuantum == true)
        #expect(lab.sessionsAgree(me, peer), "\(lab.describe(me, peer))")
        #expect(resetLines(lab, peer) == 0, "the peer never answered with a reset of its own")
    }

    /// Without the frame signed as `signed` and the frames `ids` name.
    private static func without(_ signed: [UInt8], ids: Set<String>) -> ([EngineLab.Carried]) -> [EngineLab.Carried] {
        { items in
            items.filter { item in
                guard case .frame(let written) = item else {
                    return true
                }
                return written.wire.signed != signed && !ids.contains(written.envelope.id)
            }
        }
    }

    /// Four custody looks with both directions between `first` and `second` held, released each time through `keep`, so
    /// nothing `keep` leaves out crosses, a back-fill included.
    private func settle(
        _ lab: EngineLab, _ first: Int, _ second: Int, keeping keep: @escaping ([EngineLab.Carried]) -> [EngineLab.Carried]
    ) {
        for round in 0...4 {
            lab.release(from: first, to: second, order: keep)
            lab.release(from: second, to: first, order: keep)
            guard round < 4 else {
                return
            }
            lab.hold(from: first, to: second)
            lab.hold(from: second, to: first)
            lab.look(1)
        }
    }
}
