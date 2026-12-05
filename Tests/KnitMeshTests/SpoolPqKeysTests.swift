import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our `pqkeys` frame on the spool, rule by rule (the `pqxdh` contract, §5, "The spool", revisions 1, 3 and 5; ADR
/// 2026-12.w2fp, phase 2b): what a scope admits, what our seal cache offers, the door, and the push memo.
@Suite struct SpoolPqKeysTests {
    private let alice = ScopeFixture.alice
    private let bob = ScopeFixture.bob
    private let carol = ScopeFixture.carol
    private let relay = SpoolRelayHandle(number: 1)
    private let minute: Int64 = 60_000

    /// A `pqkeys` frame of `peer`'s, signed, at `version`.
    private func pqKeys(_ peer: TestPeer, version: Int64, label: String) throws -> TestFrame {
        try peer.pqKeys(version: version, id: frameIdOf(label), sentAt: version)
    }

    private func carried(_ frame: TestFrame) -> CarriedFrame {
        CarriedFrame(envelope: frame.envelope, sig: frame.wire.sig, signed: frame.wire.signed)
    }

    @Test func aScopeAdmitsAMembersPqKeysAloneMatchedByItsBytes() throws {
        let start = EngineFixture.start
        let ours = try pqKeys(alice, version: start, label: "a-pq").envelope
        let theirs = try pqKeys(bob, version: start, label: "b-pq").envelope
        let strangers = try pqKeys(carol, version: start, label: "c-pq").envelope
        #expect(ScopeFrames.eligible(ours, me: alice.nodeId, peer: bob.nodeId))
        #expect(ScopeFrames.eligible(theirs, me: alice.nodeId, peer: bob.nodeId))
        #expect(!ScopeFrames.eligible(strangers, me: alice.nodeId, peer: bob.nodeId), "a third party's is no member's")
        var grouped = ours
        grouped.group = GroupInfo(
            id: "g-000000000000000000000000", members: [alice.nodeId.string, bob.nodeId.string], createdBy: alice.nodeId.string)
        #expect(!ScopeFrames.addressedWithin(grouped, me: alice.nodeId, peer: bob.nodeId), "one naming a group never rides")
        var spelled = theirs
        spelled.senderId = bob.nodeId.string.uppercased()
        #expect(!ScopeFrames.addressedWithin(spelled, me: alice.nodeId, peer: bob.nodeId), "the sender matched by its bytes")
    }

    @Test func ourPqKeysRidesOnlyAScopeWhosePeerCarriesTheBit() throws {
        let start = EngineFixture.start
        let keys = ScopeCrypto.dmScope(pairwiseRoot: fixtureBytes(32, seed: 40), alice.nodeId, bob.nodeId)
        let without = try #require(SpoolScope.of(keys, peer: bob.nodeId, retiring: false, retiringUntil: nil, resetInit: nil))
        let with = without.carryingPq(true)
        #expect(with.reshaped(from: without) && with != without, "gaining the bit reshapes the scope")
        let ours = carried(try pqKeys(alice, version: start, label: "a-pq"))
        let theirs = carried(try pqKeys(bob, version: start, label: "b-pq"))
        var cache = ScopeSealCache()
        #expect(cache.held([ours, theirs], in: without, me: alice.nodeId).isEmpty, "never to a peer without the bit")
        let held = cache.held([ours, theirs], in: with, me: alice.nodeId)
        #expect(held.map(\.envelope.id) == [ours.envelope.id], "ours alone, the bit checked before the cached verdict")
        #expect(cache.held([ours], in: without, me: alice.nodeId).isEmpty, "and again after it was cached")
    }

    @Test func aPulledPqKeysNeverBridgesEvenWhenFresh() throws {
        let frame = try pqKeys(alice, version: EngineFixture.start, label: "a-pq")
        let candidate = try SpoolCandidates.candidate(frame, for: bob, with: alice, now: EngineFixture.start)
        let verified = try #require(candidate.verified(by: alice.keys.bundle))
        #expect(!verified.isLate && !verified.bridges)
    }

    /// The door: a pulled `pqkeys` frame is pinned as the radio's copy would be, and never carried, marked or bridged.
    @Test func thePulledFramePinsAndIsNeitherCarriedMarkedNorBridged() throws {
        let node = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 8)
        node.stores.conversations.accept(alice.nodeId.string)
        try node.pin(alice)
        node.link(carol)
        let frame = try pqKeys(alice, version: EngineFixture.start - minute, label: "a-pq")
        let candidate = try SpoolCandidates.candidate(frame, for: bob, with: alice, now: node.clock.wallMilliseconds(), source: .pulled)
        node.transport.clear()
        #expect(node.engine.receiveFromSpool(candidate, relay: relay) == .delivered(keptLive: false))
        #expect(node.postQuantum(of: alice)?.version == EngineFixture.start - minute, "pinned")
        #expect(!node.stores.custody.contains(frame.envelope.id) && node.engine.routerCounters.spoolAdmitted == 0)
        node.advance(Router.Configuration().jitterWindowMilliseconds)
        #expect(node.transport.written(.pqkeys).isEmpty, "never bridged onto the radios")
        // The same id off the radio afterwards is judged by its version, as an equal one: ignored, never swallowed unseen.
        node.deliver(frame, from: carol)
        #expect(node.engine.postQuantumCounts.pqKeysPinned == 1)
    }

    /// A store unit that fails under the handler leaves the frame not taken, so a later pull brings it again; a refusal is
    /// still accounted.
    @Test func aFailedUnitIsNotTakenAndTheNextPullPins() throws {
        let (stores, peers) = MeshStores.refusingPeers()
        let node = try EngineFixture.postQuantum(bob, stores: stores, keychain: KeptSecretStore(bob.keys.storedForm), seed: 8)
        node.stores.conversations.accept(alice.nodeId.string)
        try node.pin(alice)
        let frame = try pqKeys(alice, version: EngineFixture.start - minute, label: "a-pq")
        let candidate = try SpoolCandidates.candidate(frame, for: bob, with: alice, now: node.clock.wallMilliseconds(), source: .pulled)
        peers.failsPostQuantumReads = true
        #expect(node.engine.receiveFromSpool(candidate, relay: relay) == .notTaken)
        peers.failsPostQuantumReads = false
        #expect(node.engine.receiveFromSpool(candidate, relay: relay) == .delivered(keptLive: false))
        #expect(node.postQuantum(of: alice)?.version == EngineFixture.start - minute)
        #expect(node.engine.receiveFromSpool(candidate, relay: relay) == .delivered(keptLive: false), "an equal version, accounted")
    }

    /// An oversize `pqkeys` frame at the spool's door is refused unread, counted once, and never as an oversize profile.
    @Test func anOversizePqKeysIsRefusedAtTheSpoolDoorAndCountedOnce() throws {
        let node = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 8)
        try node.pin(alice)
        let huge = try alice.pqKeys(version: EngineFixture.start, id: frameIdOf("a-pq"), sentAt: EngineFixture.start) { content in
            content.idk.sig += Array(repeating: 0, count: 4000)
        }
        #expect(huge.wire.signed.count > PqKeysContent.maxSignedBytes)
        let candidate = try SpoolCandidates.candidate(huge, for: bob, with: alice, now: node.clock.wallMilliseconds())
        #expect(node.engine.receiveFromSpool(candidate, relay: relay) == .delivered(keptLive: false))
        #expect(node.engine.postQuantumCounts.pqKeysDoorRefused == 1)
        #expect(node.engine.spoolInbound.counts.oversizeProfiles == 0 && node.engine.profileOversizeRefused == 0)
        #expect(node.postQuantum(of: alice)?.version == 0)
    }

    /// The wrapper itself: kept once, reused until half the scope's retention has passed, then re-wrapped under a new id
    /// over the same content; a new publish drops it.
    @Test func theWrapperIsKeptReusedAndWrappedAgainAtHalfTheRetention() throws {
        let node = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let original = try node.ownPqKeys()
        let now = node.clock.wallMilliseconds()
        let first = try #require(node.engine.spoolPqKeysWrapper(now: now))
        #expect(first.envelope.id != original.envelope.id && first.envelope.payload == original.envelope.payload)
        #expect(first.envelope.sentAt == now && first.envelope.type == .pqkeys && FrameId.admits(first.envelope))
        #expect(alice.keys.bundle.isValidSignature(first.sig, for: first.signed))
        let again = node.engine.spoolPqKeysWrapper(now: now + ScopeFrames.pqWrapperMilliseconds - 1)
        #expect(again == first, "the one wrapper, until its period ends")
        let next = try #require(node.engine.spoolPqKeysWrapper(now: now + ScopeFrames.pqWrapperMilliseconds))
        #expect(next.envelope.id != first.envelope.id && next.envelope.payload == original.envelope.payload)
        #expect(
            node.stores.ownProfile.keptPqKeysWrapper()
                == .kept(WireEnvelope(sig: next.sig, signed: next.signed), sentAt: next.envelope.sentAt))
        let flooded = node.transport.written(.pqkeys).map(\.envelope.id)
        #expect(!flooded.contains(first.envelope.id) && !flooded.contains(next.envelope.id), "a wrapper is never flooded")
    }

    /// Revision 10: a wrapper dated more than 5 minutes ahead, as after the clock stepped back, is wrapped again.
    @Test func aWrapperDatedAheadIsWrappedAgain() throws {
        let node = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        let now = node.clock.wallMilliseconds()
        let ahead = try #require(node.engine.spoolPqKeysWrapper(now: now + WireProtocol.maxFutureSkewMilliseconds + 1))
        #expect(node.engine.spoolPqKeysWrapper(now: now + 1) == ahead, "five minutes ahead or less is still current")
        let stepped = try #require(node.engine.spoolPqKeysWrapper(now: now))
        #expect(stepped.envelope.id != ahead.envelope.id && stepped.envelope.sentAt == now, "past five minutes it is wrapped again")
    }

    @Test func anOffBuildWrapsNothing() throws {
        let shut = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable)
        let node = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: shut, seed: 7)
        #expect(node.engine.spoolPqKeysWrapper(now: node.clock.wallMilliseconds()) == nil)
    }
}
