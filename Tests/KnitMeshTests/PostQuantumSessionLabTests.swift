import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Two engines of this port on a post-quantum DM session (the `pqxdh` contract, §6 to §8 and §10; phase 3a): a v4 init
/// established and confirmed, with `pqRoots` counted once on each side and v2 and v3 after the confirm; a side whose
/// post-quantum is off, which keeps v3 both ways and drops a v4 frame while carrying it; the gate turning on at a launch;
/// crossing inits of both kinds; and a missed KEM rotation.
@Suite struct PostQuantumSessionLabTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)

    /// An engine for `peer` over `keychain`, post-quantum on unless `configuration` says otherwise.
    private func engine(
        _ peer: TestPeer, keychain: KeptSecretStore, stores: MeshStores = .inMemory(), configuration: MeshConfiguration = .postQuantumOn,
        seed: UInt64
    ) throws -> EngineFixture {
        try EngineFixture.postQuantum(peer, stores: stores, keychain: keychain, configuration: configuration, seed: seed)
    }

    /// Alice (0) and Bob (1), linked, each having accepted the other, so each is in the other's keep set.
    private func acquainted(
        alice aliceConfiguration: MeshConfiguration = .postQuantumOn,
        bob bobConfiguration: MeshConfiguration = .postQuantumOn
    ) throws -> EngineLab {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: aliceConfiguration, seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), configuration: bobConfiguration, seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1)
        return lab
    }

    /// Node `from` sends `text` to node `to`, and answers its id.
    @discardableResult
    private func send(_ lab: EngineLab, _ from: Int, _ to: Int, _ text: String) throws -> String {
        let record = try #require(lab[from].engine.sendDirectMessage(text, to: lab[to].me.nodeId))
        lab.carry()
        return record.id
    }

    /// The envelope versions and signed sizes of node `from`'s chats to node `to`, in the order written.
    private func chats(_ lab: EngineLab, from: Int, to: Int) throws -> [(version: Int, size: Int)] {
        try lab[from].transport.written(.chat).filter { $0.envelope.recipientId == lab[to].me.nodeId.string }.compactMap { written in
            try ChatContent(decoding: written.envelope.payload).enc.map { (version: $0.version, size: written.wire.signed.count) }
        }
    }

    /// The post-quantum half of node `index`'s session with node `peer`.
    private func pq(_ lab: EngineLab, _ index: Int, with peer: Int) -> RatchetEngine.PqSession? {
        lab[index].engine.ratchet.session(of: lab[peer].me.nodeId)?.pq
    }

    @Test func aV4PairEstablishesConfirmsAndCountsOneRootOnEachSide() throws {
        let lab = try acquainted()
        #expect(lab[0].postQuantum(of: bob)?.kem != nil && lab[1].postQuantum(of: alice)?.kem != nil, "each pinned the other")
        try send(lab, 0, 1, "hello")
        try send(lab, 1, 0, "hi")
        try send(lab, 0, 1, "again")
        lab.expectConverged(0, 1, atLeast: 3, "a v4 pair")
        let fromAlice = try chats(lab, from: 0, to: 1)
        let fromBob = try chats(lab, from: 1, to: 0)
        #expect(fromAlice.first?.version == EncEnvelope.Version.pqInit, "the first frame carries the post-quantum init")
        #expect(fromBob.allSatisfy { $0.version != EncEnvelope.Version.pqInit }, "the responder never seals v4")
        let afterConfirm = try #require(fromAlice.last)
        #expect(afterConfirm.version == EncEnvelope.Version.compactRatchet, "after the confirm, v3 exactly as before")
        // The sizes before and after the confirm: the init's KEM half, 1,568 bytes of `kct` and its framing, rides only
        // until the answer (the contract, §11).
        let first = try #require(fromAlice.first)
        #expect(first.size > afterConfirm.size + PostQuantumCrypto.kemCiphertextByteCount)
        #expect(
            first.size < afterConfirm.size + PostQuantumCrypto.kemCiphertextByteCount + 200,
            "v4: \(first.size) B, v3: \(afterConfirm.size) B")
        for (index, peer) in [(0, 1), (1, 0)] {
            #expect(lab[index].engine.postQuantumCounts.pqRoots == 1, "node \(index) counts one root")
            #expect(
                pq(lab, index, with: peer) == RatchetEngine.PqSession(postQuantum: true), "node \(index): post-quantum, no init pending")
        }
    }

    /// Off by its switch, or with the switch on, the default since the flip, on an iPhone below iOS 26, whose gate is shut.
    @Test(arguments: [false, true])
    func aSideWhosePostQuantumIsOffKeepsV3BothWaysAndDropsAV4WhileCarryingIt(switchOnGateShut: Bool) throws {
        let shut = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable)
        let off = switchOnGateShut ? shut : MeshConfiguration(ratchet: true, postQuantum: false)
        let lab = try acquainted(bob: off)
        #expect(lab[1].engine.postQuantum == .off && lab[0].postQuantum(of: bob)?.kem == nil, "bob publishes nothing")
        try send(lab, 0, 1, "hello")
        try send(lab, 1, 0, "hi")
        try send(lab, 0, 1, "again")
        lab.expectConverged(0, 1, atLeast: 3, "a classical pair")
        let versions = try (chats(lab, from: 0, to: 1) + chats(lab, from: 1, to: 0)).map(\.version)
        #expect(versions.allSatisfy { $0 == EncEnvelope.Version.compactRatchet }, "\(versions)")
        #expect(lab[0].engine.postQuantumCounts.pqRoots == 0 && lab[1].engine.postQuantumCounts.pqRoots == 0)

        // A v4 frame to bob, signed by alice: dropped locally, kept in custody and relayed, as every shipped build does.
        let pq = PqInit(kpkid: 1, kct: [UInt8](repeating: 9, count: 1568))
        let initial = RatchetInit(eph: [UInt8](repeating: 1, count: 32), pkid: 1, at: EngineFixture.start, pq: pq)
        let header = RatchetHeader(se: 1, ek: [UInt8](repeating: 5, count: 32), pe: 0, n: 0, initial: initial)
        let v4 = EncEnvelope(
            version: EncEnvelope.Version.pqInit, nonce: [], ct: [UInt8](repeating: 2, count: 40), keys: [], ratchet: header)
        let id = frameIdOf("v4-to-an-off-build")
        let envelope = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: alice.nodeId.string,
            sentAt: lab[1].clock.wallMilliseconds(),
            recipientId: bob.nodeId.string,
            payload: ChatContent(enc: v4).encoded
        )
        let dropped = lab[1].engine.dropped[.cannotOpen] ?? 0
        lab[1].link(carol)
        lab[1].transport.clear()
        lab[1].deliver(try alice.signed(envelope), from: alice)
        lab[1].advance(1000)
        #expect(lab[1].engine.dropped[.cannotOpen] == dropped + 1)
        #expect(lab[1].stores.custody.contains(id), "carried")
        #expect(lab[1].transport.written(.chat).contains { $0.envelope.id == id && $0.to == carol.nodeId }, "relayed on")
    }

    /// A reset toward a peer alice still holds `CAP_PQ` for, but who is back on a build with post-quantum off, numbers past
    /// her held epochs (the `pqxdh` contract, §9, revision 22, F1), and bob opens and adopts it: a classical init with
    /// `se > 1` on a responder holding an older session. The stale bit is the session layer's read, set here directly, since
    /// bob's off build publishes none.
    @Test func aResetPastEpochOneToAPeerBackOnAClassicalBuildOpensAndTheConversationGoesOn() throws {
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        let lab = try acquainted(bob: off)
        try send(lab, 0, 1, "hello")
        try send(lab, 1, 0, "hi")
        try send(lab, 0, 1, "again")
        lab.expectConverged(0, 1, atLeast: 3, "a classical pair")
        let held = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        lab[0].engine.ratchet.pqPeer = { $0 == bob.nodeId }
        lab.advance(120_000)
        let attempt = lab[0].engine.sendSessionReset(to: bob.nodeId, now: lab[0].clock.wallMilliseconds(), cause: .onDemand)
        guard case .sent(let reset, reRooted: true) = attempt else {
            Issue.record("the reset re-roots: \(attempt)")
            return
        }
        #expect(reset.ratchet?.initial != nil && reset.ratchet?.initial?.pq == nil, "a classical init")
        #expect((reset.ratchet?.se ?? 0) > held.sendEpoch, "numbered past alice's held epochs, never 1")
        lab.carry()
        let adopted = try #require(lab[1].engine.ratchet.session(of: alice.nodeId))
        #expect(adopted.root == lab[0].engine.ratchet.session(of: bob.nodeId)?.root, "bob adopted the reset")
        try send(lab, 1, 0, "after the reset")
        try send(lab, 0, 1, "and back")
        lab.expectConverged(0, 1, atLeast: 5, "after a reset past epoch 1")
    }

    @Test func theGateTurningOnAtALaunchPublishesAndNewSessionsAreV4() throws {
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let bobStores = MeshStores.inMemory()
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: bobKeys, stores: bobStores, configuration: off, seed: 12),
            try engine(carol, keychain: KeptSecretStore(carol.keys.storedForm), seed: 13),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1)
        try send(lab, 0, 1, "classical")
        try send(lab, 1, 0, "classical back")
        #expect(pq(lab, 0, with: 1)?.postQuantum == false)

        // Bob launches with the switch on: the ring mints a KEM prekey, and the start publishes it.
        lab.replace(1, with: try engine(bob, keychain: bobKeys, stores: bobStores, seed: 14))
        #expect(lab[1].engine.postQuantum == .on)
        lab[1].stores.conversations.accept(carol.nodeId.string)
        lab[2].stores.conversations.accept(bob.nodeId.string)
        // The pending frame floods at the first link-up, carol's.
        lab.link(1, 2)
        lab.link(0, 1)
        #expect(lab[2].postQuantum(of: bob)?.kem?.id == 1, "carol pinned bob's pqkeys")

        // The session alice already holds stays classical, whatever she has pinned since: its re-root is phase 3b's.
        try send(lab, 0, 1, "still classical")
        #expect(try chats(lab, from: 0, to: 1).last?.version == EncEnvelope.Version.compactRatchet)
        #expect(pq(lab, 0, with: 1)?.postQuantum == false)
        // A new session is post-quantum.
        try send(lab, 2, 1, "new")
        try send(lab, 1, 2, "new back")
        #expect(try chats(lab, from: 2, to: 1).first?.version == EncEnvelope.Version.pqInit)
        lab.expectConverged(1, 2, atLeast: 2, "carol and bob")
        #expect(pq(lab, 2, with: 1)?.postQuantum == true && pq(lab, 1, with: 2)?.postQuantum == true)
        #expect(lab[1].engine.postQuantumCounts.pqRoots == 1 && lab[2].engine.postQuantumCounts.pqRoots == 1)
    }

    /// Both send a first DM while apart. Node `ready` holds the other's KEM prekey and the other does not hold its own, so the
    /// inits cross as one v4 and one classical, whatever the ids: the post-quantum one wins on both ends (contract §8).
    @Test(arguments: [0, 1])
    func aPostQuantumInitBeatsACrossingClassicalOneWhateverTheIds(ready: Int) throws {
        let lab = try unpinnedOneWay(ready: ready)
        let other = 1 - ready
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        try send(lab, ready, other, "post-quantum opens")
        try send(lab, other, ready, "classical opens")
        #expect(try chats(lab, from: ready, to: other).first?.version == EncEnvelope.Version.pqInit)
        #expect(try chats(lab, from: other, to: ready).first?.version != EncEnvelope.Version.pqInit)
        lab.release(from: 0, to: 1)
        lab.release(from: 1, to: 0)
        try send(lab, 0, 1, "again")
        try send(lab, 1, 0, "and again")
        lab.expectConverged(0, 1, atLeast: 4, "the crossing")
        #expect(pq(lab, 0, with: 1)?.postQuantum == true && pq(lab, 1, with: 0)?.postQuantum == true, "on the post-quantum root")
        #expect(lab[ready].engine.ratchet.session(of: lab[other].me.nodeId)?.weAreInitiator == true, "the post-quantum init won")
    }

    @Test(arguments: [false, true])
    func twoCrossingPostQuantumInitsSettleOnOneRoot(aliceFirst: Bool) throws {
        let lab = try acquainted()
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        try send(lab, 0, 1, "alice opens")
        try send(lab, 1, 0, "bob opens")
        for (from, to) in aliceFirst ? [(0, 1), (1, 0)] : [(1, 0), (0, 1)] {
            lab.release(from: from, to: to)
        }
        try send(lab, 0, 1, "again")
        try send(lab, 1, 0, "and again")
        lab.expectConverged(0, 1, atLeast: 4, "two v4 inits")
        let smaller = alice.nodeId < bob.nodeId ? 0 : 1
        #expect(lab[smaller].engine.ratchet.session(of: lab[1 - smaller].me.nodeId)?.weAreInitiator == true, "the smaller id won")
        #expect(pq(lab, 0, with: 1)?.postQuantum == true && pq(lab, 1, with: 0)?.postQuantum == true)
    }

    @Test func twoCrossingClassicalInitsRaceAsBefore() throws {
        let off = MeshConfiguration(ratchet: true, postQuantum: false)
        let lab = try acquainted(alice: off, bob: off)
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        try send(lab, 0, 1, "alice opens")
        try send(lab, 1, 0, "bob opens")
        lab.release(from: 0, to: 1)
        lab.release(from: 1, to: 0)
        try send(lab, 0, 1, "again")
        try send(lab, 1, 0, "and again")
        lab.expectConverged(0, 1, atLeast: 4, "two classical inits")
        #expect(pq(lab, 0, with: 1)?.postQuantum == false && pq(lab, 1, with: 0)?.postQuantum == false)
    }

    /// A missed rotation: alice still holds bob's first KEM prekey after bob rotated to a second, and her v4 init on
    /// `kpkid` 1 still opens, since bob keeps the last five (the contract, §3 and §11).
    @Test func anInitOnTheKemPrekeyBobRotatedAwayFromStillOpens() throws {
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: bobKeys, seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab.link(0, 1)
        #expect(lab[0].postQuantum(of: bob)?.kem?.id == 1)
        // A reinstall rotates bob's prekeys: a second KEM prekey, the first still kept. Its new pqkeys never reaches alice.
        lab.replace(1, with: try engine(bob, keychain: bobKeys, seed: 13))
        #expect(lab[1].engine.prekeyRing?.newestKemPrekey?.id == 2 && lab[1].engine.prekeyRing?.kemPrekey(id: 1) != nil)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 1, to: 0)])
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.type != .pqkeys } else { true } }
        }
        #expect(lab[0].postQuantum(of: bob)?.kem?.id == 1, "alice missed the rotation")
        try send(lab, 0, 1, "on the old key")
        let init4 = try #require(try lab[0].transport.written(.chat).last.flatMap { try ChatContent(decoding: $0.envelope.payload).enc })
        #expect(init4.version == EncEnvelope.Version.pqInit && init4.ratchet?.initial?.pq?.kpkid == 1)
        #expect(lab.thread(1, with: 0).contains { $0.hasSuffix("on the old key") })
        try send(lab, 1, 0, "read it")
        lab.expectConverged(0, 1, atLeast: 2, "after a missed rotation")
    }

    /// Alice (0) and Bob (1), linked and accepted, where only node `ready` holds the other's KEM prekey: the other's copy of
    /// node `ready`'s `pqkeys` frame was lost on the way.
    private func unpinnedOneWay(ready: Int) throws -> EngineLab {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        let other = 1 - ready
        lab.link(0, 1, holding: [(from: ready, to: other)])
        lab.release(from: ready, to: other) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.type != .pqkeys } else { true } }
        }
        #expect(lab[ready].postQuantum(of: lab[other].me)?.kem != nil && lab[other].postQuantum(of: lab[ready].me)?.kem == nil)
        return lab
    }
}
