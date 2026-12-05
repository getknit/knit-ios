import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our `pqkeys` frame kept live in DM scopes over ``FakeSpool`` (the `pqxdh` contract, §5, "The spool", revisions 3 and
/// 5; ADR 2026-12.w2fp, phase 2b): pushed only where the peer carries `CAP_PQ`, one blob per scope per re-wrap period
/// across a restart, rounds that compare without a LIST, a pulled frame pinned and never bridged, and a spool that never
/// lists it costing one re-push a period.
@Suite struct SpoolPqKeysLabTests {
    static let alice = SpoolEngineLabTests.alice
    static let bob = SpoolEngineLabTests.bob
    static let carol = SpoolEngineLabTests.carol
    static let minute: Int64 = 60_000
    static let hour: Int64 = 3_600_000
    static let shut = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable)

    /// Alice (0) and Bob (1) with post-quantum on unless `bobOn` says otherwise, ratcheting, linked by radio until a DM
    /// each way confirmed their session, then apart; Carol (2), with post-quantum on, when asked for, never linked.
    static func greeted(
        bobOn: Bool = true, withCarol: Bool = false, spool: FakeSpool? = nil, aliceStores: MeshStores = .inMemory(),
        aliceKeychain: KeptSecretStore = KeptSecretStore(alice.keys.storedForm)
    ) throws -> SpoolLab {
        var fixtures = [
            try EngineFixture.ratcheting(alice, stores: aliceStores, keychain: aliceKeychain, configuration: .postQuantumOn, seed: 11),
            try EngineFixture.ratcheting(bob, configuration: bobOn ? .postQuantumOn : shut, seed: 12),
        ]
        if withCarol {
            fixtures.append(try EngineFixture.ratcheting(carol, configuration: .postQuantumOn, seed: 13))
        }
        let lab = SpoolLab(fixtures, spool: spool)
        lab.radio.link(0, 1)
        try SpoolEngineLabTests.send(lab, 0, 1, "hello")
        try SpoolEngineLabTests.send(lab, 1, 0, "hi")
        lab.advance(minute)
        try SpoolEngineLabTests.send(lab, 0, 1, "again")
        try SpoolEngineLabTests.send(lab, 1, 0, "and again")
        lab.advance(minute)
        #expect(lab.radio.sessionsAgree(0, 1), "the session confirmed over radio")
        lab.radio.unlink(0, 1)
        return lab
    }

    /// The ids of the `pqkeys` blobs `sender` has in `scope` on the spool.
    static func wrappers(_ lab: SpoolLab, _ scope: SpoolScope, from sender: TestPeer) -> Set<String> {
        Set(lab.opened(scope).filter { $0.envelope.type == .pqkeys && $0.envelope.senderId == sender.nodeId.string }.map(\.envelope.id))
    }

    /// The `pqkeys` frames node `index` pushed into `scope`, by frame id, in order.
    static func pqPushes(_ lab: SpoolLab, _ index: Int, _ scope: SpoolScope) -> [String] {
        lab.sent[index].compactMap { record in
            guard case .push(let push) = record, push.scope == scope.id.bytes,
                let opened = ScopeCrypto.open(scope.keys, blobId: push.blobId, blob: push.data),
                let envelope = try? RelayEnvelope(decoding: opened.signed), envelope.type == .pqkeys
            else {
                return nil
            }
            return envelope.id
        }
    }

    /// Moves `lab` on `milliseconds`, a tick at a time, dialling again any node whose connection closed.
    static func run(_ lab: SpoolLab, for milliseconds: Int64, nodes: [Int]) {
        var left = milliseconds
        while left > 0 {
            let step = min(left, ScopeHeal.tickMilliseconds)
            lab.advance(step)
            left -= step
            for node in nodes where lab.tokens[node] == nil {
                lab.connect(node)
            }
        }
    }

    @Test func ourFrameRidesOnlyAScopeWhosePeerCarriesTheBit() throws {
        let mixed = try Self.greeted(bobOn: false)
        SpoolEngineLabTests.online(mixed, [0, 1])
        let scope = try #require(mixed.scopes(0).first)
        #expect(!scope.peerCarriesPq, "bob's profile carries no CAP_PQ")
        #expect(mixed.opened(scope).allSatisfy { $0.envelope.type != .pqkeys }, "so no pqkeys blob rides the scope")
        let both = try Self.greeted()
        SpoolEngineLabTests.online(both, [0, 1])
        let shared = try #require(both.scopes(0).first)
        #expect(shared.peerCarriesPq && both.scopes(1).first?.peerCarriesPq == true)
        #expect(Self.wrappers(both, shared, from: Self.alice).count == 1 && Self.wrappers(both, shared, from: Self.bob).count == 1)
        let original = try both[0].ownPqKeys().envelope.id
        #expect(!Self.wrappers(both, shared, from: Self.alice).contains(original), "the wrapper rides, never the original")
    }

    /// One blob a scope a period: a restart reuses the persisted wrapper and pushes nothing, the rounds after it settle
    /// with no LIST, and only once half the scope's retention has passed does a new wrapper go, once.
    @Test func oneBlobPerPeriodAcrossARestartAndARewrapWithNoListOnceSettled() throws {
        let stores = MeshStores.inMemory()
        let keychain = KeptSecretStore(Self.alice.keys.storedForm)
        let lab = try Self.greeted(aliceStores: stores, aliceKeychain: keychain)
        SpoolEngineLabTests.online(lab, [0, 1])
        let scope = try #require(lab.scopes(0).first)
        let first = Self.wrappers(lab, scope, from: Self.alice)
        #expect(first.count == 1)
        lab.forgetSent(0)
        lab.advance(ScopeHeal.tickMilliseconds)
        #expect(lab.lists(0) == 0, "a settled scope lists nothing at the next tick")
        // A restart over the same stores and keychain: the wrapper is read back, and nothing is pushed again.
        let wall = lab[0].clock.wallMilliseconds()
        lab.replace(
            0,
            with: try EngineFixture.ratcheting(
                Self.alice, stores: stores, keychain: keychain, wall: wall, configuration: .postQuantumOn, seed: 21))
        lab.forgetSent(0)
        SpoolEngineLabTests.online(lab, [0])
        #expect(Self.pqPushes(lab, 0, scope).isEmpty && Self.wrappers(lab, scope, from: Self.alice) == first)
        lab.forgetSent(0)
        lab.advance(ScopeHeal.tickMilliseconds)
        #expect(lab.lists(0) == 0, "settled again after the restart's one look")
        // Half the retention on: one new wrapper, pushed once.
        lab.forgetSent(0)
        Self.run(lab, for: ScopeFrames.pqWrapperMilliseconds, nodes: [0, 1])
        let pushed = Self.pqPushes(lab, 0, scope)
        #expect(pushed.count == 1 && !first.contains(pushed[0]), "one new wrapper in the period: \(pushed)")
        lab.forgetSent(0)
        lab.forgetSent(1)
        lab.advance(ScopeHeal.tickMilliseconds)
        #expect(lab.lists(0) == 0 && lab.lists(1) == 0, "and the rounds compare without a LIST once re-anchored")
    }

    /// Revision 10: the wrapper counts in the scope's digest as a frame Alice holds there, and its push is accounted as it
    /// lands. After a re-wrap the spool still lists the old one; Alice never pulls it back, and her fold equals the spool's
    /// digest once the new push lands.
    @Test func afterARewrapTheOldWrapperIsNeverPulledBackAndTheDigestsAgree() throws {
        let lab = try Self.greeted()
        SpoolEngineLabTests.online(lab, [0, 1])
        let scope = try #require(lab.scopes(0).first)
        let old = Self.wrapperBlobs(lab, scope, from: Self.alice)
        #expect(old.count == 1)
        lab.forgetSent(0)
        Self.run(lab, for: ScopeFrames.pqWrapperMilliseconds + Self.hour, nodes: [0, 1])
        let now = Self.wrapperBlobs(lab, scope, from: Self.alice)
        #expect(now.count == 2 && now.isSuperset(of: old), "the old one still listed beside the new")
        let pulled = Set(
            lab.sent[0].flatMap { record -> [[UInt8]] in
                guard case .pull(let pull) = record, pull.scope == scope.id.bytes else {
                    return []
                }
                return pull.blobIds
            })
        #expect(pulled.isDisjoint(with: Set(old.map(\.bytes))), "the old wrapper is never pulled back")
        #expect(lab.heal(0)?.localFold(scope.id) == lab.spoolDigest(scope.id), "alice's fold is the spool's digest")
        lab.forgetSent(0)
        lab.advance(ScopeHeal.tickMilliseconds)
        #expect(lab.lists(0) == 0, "and no LIST follows")
    }

    /// The blob ids of `sender`'s `pqkeys` frames the spool holds in `scope`.
    static func wrapperBlobs(_ lab: SpoolLab, _ scope: SpoolScope, from sender: TestPeer) -> Set<SpoolID> {
        Set(
            (lab.spool.scopes[scope.id]?.live ?? []).compactMap { blob in
                guard let opened = ScopeCrypto.open(scope.keys, blobId: blob.id.bytes, blob: blob.data),
                    let envelope = try? RelayEnvelope(decoding: opened.signed), envelope.type == .pqkeys,
                    envelope.senderId == sender.nodeId.string
                else {
                    return nil
                }
                return blob.id
            })
    }

    /// Alice rotates while apart from Bob: Bob pins her new frame from the relay alone, and never floods it onto his radio
    /// link to Carol.
    @Test func aPulledFramePinsAndIsNeverBridged() throws {
        let lab = try Self.greeted(withCarol: true)
        SpoolEngineLabTests.online(lab, [0, 1])
        lab.radio.link(1, 2)
        let rotating = lab[0].engine
        var ring = try #require(rotating.prekeyRing)
        _ = try ring.rotate(now: lab[0].clock.wallMilliseconds(), postQuantum: true)
        rotating.prekeyRing = ring
        rotating.syncPrekey(atStart: false)
        let rotated = try PqKeysContent(decoding: try lab[0].ownPqKeys().envelope.payload).version
        let mark = lab[1].transport.written.count
        lab.run(6)
        #expect(lab[1].postQuantum(of: Self.alice)?.version == rotated, "bob pinned alice's new frame from the relay")
        let floods = lab[1].transport.written.dropFirst(mark).filter { written in
            written.envelope.type == .pqkeys && written.envelope.senderId == Self.alice.nodeId.string
        }
        #expect(floods.isEmpty, "never bridged or re-flooded")
        #expect(lab[2].postQuantum(of: Self.alice)?.version != rotated, "carol heard nothing of it from bob")
    }

    /// A spool that stores our wrapper and then forgets it, so it never lists it: pushed again because the listing lacks it
    /// (contract §5), as any frame is, at most once an hour, never once a round: at most 9 kB a scope an hour.
    @Test func aSpoolThatNeverListsOurFrameCostsOneRePushAnHour() throws {
        let lab = try Self.greeted()
        let scope = try #require(
            lab[0].engine.ratchet.dmScopes(now: lab[0].clock.wallMilliseconds())?.first.flatMap { scopes in
                SpoolScope.of(scopes.live, peer: scopes.peerId, retiring: false, retiringUntil: nil, resetInit: nil)
            })
        lab.spool.forgetsPush = { push in
            guard let opened = ScopeCrypto.open(scope.keys, blobId: push.blobId, blob: push.data) else {
                return false
            }
            return (try? RelayEnvelope(decoding: opened.signed))?.type == .pqkeys
        }
        SpoolEngineLabTests.online(lab, [0, 1])
        let hours = 6
        Self.run(lab, for: Int64(hours) * Self.hour, nodes: [0, 1])
        let pushes = Self.pqPushes(lab, 0, scope)
        #expect(Set(pushes).count == 1, "one wrapper in the period: \(pushes)")
        #expect(pushes.count >= 2 && pushes.count <= hours + 1, "again while the listing lacks it, at most once an hour: \(pushes.count)")
    }
}
