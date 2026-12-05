import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Fetching `pqkeys` frames on demand across engines (the `pqxdh` contract, §5, revisions 1, 6 and 8; ADR 2026-12.w2fp,
/// phase 2b): who wants, who is asked and who answers, what each link carries, and how a want ends.
@Suite struct MeshEnginePqKeyRecoveryTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private let dave = TestPeer(seed: 4)
    private let paul = TestPeer(seed: 5)
    private let minute: Int64 = 60_000
    private let day: Int64 = 86_400_000

    /// A post-quantum engine for `peer` that accepts every one of `contacts`, so each is in its keep set.
    private func engine(_ peer: TestPeer, seed: UInt64, accepting contacts: [TestPeer]) throws -> EngineFixture {
        let fixture = try EngineFixture.postQuantum(peer, keychain: KeptSecretStore(peer.keys.storedForm), seed: seed)
        for contact in contacts {
            fixture.stores.conversations.accept(contact.nodeId.string)
        }
        return fixture
    }

    /// Lets every pending relay of `fixtures` go and forgets what each wrote, so a lab made next carries none of it: a
    /// frame written before a link is lost, as on the air. Each one's own `pqkeys` frame counts as flooded to nobody, its
    /// pending flood cleared (the `pqxdh` contract, §4, revision 9), so the recovery path, not the flood, delivers it.
    private func quiet(_ fixtures: [EngineFixture]) {
        for fixture in fixtures {
            fixture.advance(1000)
            loseFlood(fixture)
            fixture.transport.clear()
        }
    }

    /// Clears `fixture`'s pending `pqkeys` flood, as if it went out while nobody heard it.
    private func loseFlood(_ fixture: EngineFixture) {
        if case .kept(_, let version) = fixture.stores.ownProfile.keptPqKeys() {
            fixture.stores.ownProfile.clearPqKeysFloodPending(ofVersion: version)
        }
    }

    /// The `pqkeys` frames `fixture` wrote to `peer` since its `since`th write, point to point.
    private func answers(_ fixture: EngineFixture, to peer: TestPeer, since: Int = 0) -> [Written] {
        fixture.transport.written.dropFirst(since).filter { $0.envelope.type == .pqkeys && $0.to == peer.nodeId && !$0.wire.relay }
    }

    /// The `keyreq`s with `pqkeys` wants `fixture` wrote, by neighbour.
    private func pqAsks(_ fixture: EngineFixture, since: Int = 0) -> [(to: NodeId?, wants: [PqWant])] {
        fixture.transport.written.dropFirst(since).compactMap { written in
            guard written.envelope.type == .keyRequest, let request = try? KeyRequestContent(decoding: written.envelope.payload),
                let pq = request.pq, !pq.isEmpty
            else {
                return nil
            }
            return (written.to, pq)
        }
    }

    @Test func theWantedVersionReadsThePinColumnsAndWaitsOnAFuturePqv() {
        let now = EngineFixture.start
        var held = PeerPostQuantum.nothingHeld
        held.capable = true
        held.pqv = now - 1
        #expect(MeshEngine.wantedPqVersion(held, now: now) == now - 1, "no KEM prekey held: the profile's pqv")
        held.pqv = now + WireProtocol.maxFutureSkewMilliseconds + 1
        #expect(MeshEngine.wantedPqVersion(held, now: now) == nil, "a pqv past the skew waits")
        held.pqv = now - day
        held.kem = PeerKemPrekey(id: 1, pub: [1])
        held.version = now - 2 * day
        #expect(MeshEngine.wantedPqVersion(held, now: now) == now - day, "held below the pqv")
        held.version = now - day
        #expect(MeshEngine.wantedPqVersion(held, now: now) == nil, "held at the pqv and fresh: nothing")
        held.version = now - PqKeyWants.prekeyMaxAgeMilliseconds - 1
        held.pqv = held.version
        #expect(MeshEngine.wantedPqVersion(held, now: now) == held.version + 1, "past 28 days: the next one")
    }

    /// Both start unlinked, so each one's publish flood is lost: at link-up each pins the other's profile, wants its
    /// `pqkeys`, and asks the author after the grace, who answers for itself. Then Bob is away for seven days while Alice
    /// rotates; at the next link-up her profile names the new `pqv`, and Alice herself answers his ask under the same pin.
    @Test func aMissedRotationIsAnsweredByTheAuthorUnderTheSamePin() throws {
        let alices = try engine(alice, seed: 7, accepting: [bob])
        let bobs = try engine(bob, seed: 8, accepting: [alice])
        quiet([alices, bobs])
        let lab = EngineLab([alices, bobs])
        lab.link(0, 1)
        #expect(bobs.postQuantum(of: alice)?.kem == nil, "the publish was lost")
        lab.advance(PqKeyWants.graceMilliseconds)
        lab.advance(minute)
        let first = try #require(bobs.postQuantum(of: alice))
        let identityKey = try alice.pqIdentityKey()
        #expect(first.version == EngineFixture.start && first.identityKey == identityKey)
        #expect(alices.postQuantum(of: bob)?.version == EngineFixture.start, "and the other way")
        #expect(answers(alices, to: bob).count == 1, "one answer from the author")
        lab.unlink(0, 1)
        lab.advance(PrekeyRing.rotationMilliseconds + 20 * minute)
        let rotated = try PqKeysContent(decoding: try alices.ownPqKeys().envelope.payload).version
        #expect(rotated > EngineFixture.start, "alice rotated while bob was away")
        #expect(bobs.postQuantum(of: alice)?.version == EngineFixture.start, "and bob missed it")
        loseFlood(alices) // Its flood went out to nobody.
        let since = alices.transport.written.count
        lab.link(0, 1)
        lab.advance(PqKeyWants.graceMilliseconds)
        lab.advance(minute)
        let renewed = try #require(bobs.postQuantum(of: alice))
        #expect(renewed.version == rotated && renewed.identityKey == identityKey && renewed.pqv == rotated)
        #expect(bobs.engine.postQuantumCounts.pqKeysPinned == 1, "the same pin, not a second")
        #expect(answers(alices, to: bob, since: since).count == 1, "alice answered for herself")
        #expect(bobs.engine.keyExchange.pqWants.peers.isEmpty, "the want ended at the pin")
    }

    /// P is absent; Carol and Dave hold its frame, and Alice and Bob want it, all four linked. Each asker asks one holder
    /// at a time, each holder sends each asker at most one `pqkeys` frame per cooldown, nobody asks onward, and both wants
    /// end once their answers pin.
    @Test func withTheAuthorAbsentEachAskerDrawsAtMostOneFramePerCooldown() throws {
        let fixtures = try [
            engine(alice, seed: 7, accepting: [paul]), engine(bob, seed: 8, accepting: [paul]),
            engine(carol, seed: 9, accepting: [paul]), engine(dave, seed: 10, accepting: [paul]),
        ]
        let version = EngineFixture.start - minute
        let profile = try paul.profile(
            publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, prekey: nil, pqv: version)
        let frame = try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version)
        for fixture in fixtures {
            fixture.deliver(profile, from: paul)
        }
        for holder in fixtures[2...] {
            holder.deliver(frame, from: paul)
            #expect(holder.postQuantum(of: paul)?.version == version, "a holder pinned it")
        }
        quiet(fixtures)
        let lab = EngineLab(fixtures, crossings: true)
        for (first, second) in [(0, 1), (0, 2), (0, 3), (1, 2), (1, 3), (2, 3)] {
            lab.link(first, second)
        }
        let marks = fixtures.map(\.transport.written.count)
        var windows: [[Int]] = []
        for _ in 0..<20 {
            let before = fixtures.map { holder in [alice, bob].map { answers(holder, to: $0).count } }
            lab.advance(PqKeyWants.cooldownMilliseconds)
            let after = fixtures.map { holder in [alice, bob].map { answers(holder, to: $0).count } }
            windows.append(zip(before, after).flatMap { zip($0, $1).map { $1 - $0 } })
        }
        #expect(windows.allSatisfy { $0.allSatisfy { $0 <= 1 } }, "at most one frame per holder per asker per cooldown: \(windows)")
        for (index, asker) in [alice, bob].enumerated() {
            #expect(fixtures[index].postQuantum(of: paul)?.version == version, "\(asker.nodeId) pinned it")
            #expect(fixtures[index].engine.keyExchange.pqWants.peers.isEmpty)
            let asks = pqAsks(fixtures[index], since: marks[index])
            #expect(!asks.isEmpty)
            let received = fixtures.reduce(0) { $0 + answers($1, to: asker, since: 0).count }
            #expect(received <= 2, "one answer, two at most if two holders crossed: \(received)")
        }
        for holder in 2...3 {
            #expect(pqAsks(fixtures[holder], since: marks[holder]).isEmpty, "a holder asks nobody onward")
        }
    }

    /// Carol relays Bob's flood before she pins him, so it is dropped as unpinned and her seen set and both links' memos
    /// hold its id for ten minutes. Her want asks Bob, then Alice too, backing off, and neither sends while the link would
    /// not carry it; she pins Bob's frame at the first ask after the window, each sending her at most one frame per cooldown.
    @Test func aFloodRelayedBeforeThePinIsFetchedOnceTheSeenWindowLapses() throws {
        let alices = try engine(alice, seed: 7, accepting: [bob, carol])
        let carols = try engine(carol, seed: 9, accepting: [bob, alice])
        let bobs = try engine(bob, seed: 8, accepting: [carol, alice])
        quiet([alices, carols, bobs])
        let lab = EngineLab([alices, carols, bobs], crossings: true)
        lab.link(0, 1)
        lab.link(1, 2, holding: [(from: 2, to: 1)])
        var ring = try #require(bobs.engine.prekeyRing)
        _ = try ring.rotate(now: bobs.clock.wallMilliseconds(), postQuantum: true)
        bobs.engine.prekeyRing = ring
        bobs.engine.syncPrekey(atStart: false)
        let published = try bobs.ownPqKeys()
        let version = try PqKeysContent(decoding: published.envelope.payload).version
        // The flood first, then the profiles the link-up and the publish wrote.
        lab.release(from: 2, to: 1) { items in
            items.filter(\.isPqKeys) + items.filter { !$0.isPqKeys }
        }
        lab.advance(1000)
        let flooded = carols.clock.wallMilliseconds()
        #expect(carols.postQuantum(of: bob)?.capable == true, "carol pinned the profile, which carries the bit")
        #expect(carols.postQuantum(of: bob)?.version != version, "and dropped the flood, unpinned")
        #expect(lab.delivered(of: published.envelope.id, from: 1, to: 0, since: 0) == 1, "and relayed it to alice")
        let aliceMark = alices.transport.written.count
        let bobMark = bobs.transport.written.count
        var pinnedAt: Int64?
        var windows: [[Int]] = []
        for _ in 0..<80 where pinnedAt == nil {
            let before = [answers(alices, to: carol, since: aliceMark).count, answers(bobs, to: carol, since: bobMark).count]
            lab.advance(PqKeyWants.cooldownMilliseconds)
            let after = [answers(alices, to: carol, since: aliceMark).count, answers(bobs, to: carol, since: bobMark).count]
            windows.append(zip(before, after).map { $1 - $0 })
            if carols.postQuantum(of: bob)?.version == version {
                pinnedAt = carols.clock.wallMilliseconds()
            }
        }
        let pinned = try #require(pinnedAt, "carol pinned bob's frame")
        // The seen window's 10 minutes, then at most one capped cooldown and a pass: the backoff (15 minutes at most)
        // puts its next ask 10 to 30 minutes after the swallowed answer. Pure doubling cannot keep one inside 10 to 11.
        let bound = 10 * minute + PqKeyWants.maxCooldownMilliseconds + minute
        #expect(pinned - flooded <= bound, "within the seen window and one capped cooldown: \(pinned - flooded)")
        #expect(windows.allSatisfy { $0.allSatisfy { $0 <= 1 } }, "at most one frame each per cooldown: \(windows)")
        let asked = Set(pqAsks(carols).compactMap(\.to))
        #expect(asked.contains(bob.nodeId) && asked.contains(alice.nodeId), "bob, then alice too after two asks")
    }

    /// Revision 8's hook: a locked stranger, outside the keep set, raises one want, asked as any other.
    @Test func aRefusedInitsWantReachesALockedStrangerOutsideTheKeepSet() throws {
        let alices = try engine(alice, seed: 7, accepting: [])
        let version = EngineFixture.start - minute
        alices.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        alices.engine.wantPqKeys(of: paul.nodeId)
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty, "a stranger is never wanted for the keep set")
        alices.engine.wantPqKeys(of: paul.nodeId, reason: .refusedClassicalInit)
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty, "nor for a refusal while it is not locked")
        alices.deliver(try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version), from: paul)
        #expect(alices.postQuantum(of: paul)?.isLocked == true)
        alices.engine.wantPqKeys(of: paul.nodeId, reason: .refusedClassicalInit)
        #expect(alices.engine.keyExchange.pqWants.peers.isEmpty, "a ready peer raises nothing")
        let later = EngineFixture.start
        alices.deliver(try paul.profile(publishedAt: later, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: later), from: paul)
        alices.engine.wantPqKeys(of: paul.nodeId, reason: .refusedClassicalInit)
        #expect(alices.engine.keyExchange.pqWants.version(of: paul.nodeId) == later, "one want, at the version its profile names")
        alices.link(paul)
        alices.transport.clear()
        alices.advance(PqKeyWants.graceMilliseconds + minute)
        #expect(pqAsks(alices).map(\.to) == [paul.nodeId], "asked of the author, as any want")
    }

    /// Post-quantum off: nothing is wanted or asked, and a `pq` ask is still answered from what is kept.
    @Test func anOffBuildAsksNothingAndStillServes() throws {
        let shut = MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable)
        let bobs = try EngineFixture.postQuantum(bob, keychain: KeptSecretStore(bob.keys.storedForm), configuration: shut, seed: 8)
        bobs.stores.conversations.accept(paul.nodeId.string)
        let version = EngineFixture.start - minute
        bobs.deliver(try paul.profile(publishedAt: version, capabilities: 0xFFF | Capabilities.pq.rawValue, pqv: version), from: paul)
        let frame = try paul.pqKeys(version: version, id: frameIdOf("paul-pq"), sentAt: version)
        bobs.deliver(frame, from: paul)
        try bobs.pin(carol)
        bobs.link(carol)
        bobs.transport.clear()
        bobs.advance(PqKeyWants.graceMilliseconds + minute)
        #expect(pqAsks(bobs).isEmpty && bobs.engine.keyExchange.pqWants.peers.isEmpty)
        let ask = try carol.signed(
            RelayEnvelope(
                type: .keyRequest,
                id: frameIdOf("carol-ask"),
                senderId: carol.nodeId.string,
                payload: KeyRequestContent(nodeIds: [], pq: [PqWant(nodeId: paul.nodeId.string, version: version)]).encoded
            ),
            relay: false)
        bobs.deliver(ask, from: carol)
        let served = answers(bobs, to: carol)
        #expect(served.count == 1 && served.first?.wire.signed == frame.wire.signed && served.first?.wire.sig == frame.wire.sig)
        let higher = try carol.signed(
            RelayEnvelope(
                type: .keyRequest,
                id: frameIdOf("carol-ask-2"),
                senderId: carol.nodeId.string,
                payload: KeyRequestContent(nodeIds: [], pq: [PqWant(nodeId: paul.nodeId.string, version: version + 1)]).encoded
            ),
            relay: false)
        bobs.transport.clear()
        bobs.deliver(higher, from: carol)
        #expect(bobs.transport.written.isEmpty, "nothing good enough: nothing served, nothing asked onward")
    }
}

extension EngineLab.Carried {
    /// Whether this is a `pqkeys` frame.
    var isPqKeys: Bool {
        guard case .frame(let written) = self else {
            return false
        }
        return written.envelope.type == .pqkeys
    }
}
