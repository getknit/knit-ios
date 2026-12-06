import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Whether this build's post-quantum is on (the `pqxdh` contract, §2, revision 1): the OS gate, the ratchet and the switch,
/// kept on once the identity has published a `pqkeys` frame or pinned a peer's ML-DSA key, with the ratchet then on whatever
/// its switch says, and never taken for off when the item cannot say. Decided once per engine, in its `init`.
@Suite struct PostQuantumModeTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)

    @Test func theGateAndAKeptRingComeFirst() {
        for published in [PrekeyRing.PqPublished.never, .version(5), .unreadable] {
            #expect(PostQuantumMode.decide(gateOpen: false, ratchet: true, switchOn: true, published: published, pinned: .held) == .off)
        }
        #expect(PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: true, published: nil, pinned: .held) == .off)
    }

    /// The ratchet's switch turns post-quantum off only until something was published or pinned: post-quantum on implies
    /// the ratchet on, and neither switch can turn a kept mode off (contract §2; the crypto design pass's B2).
    @Test func theRatchetsSwitchCannotTurnAKeptModeOff() {
        #expect(PostQuantumMode.decide(gateOpen: true, ratchet: false, switchOn: true, published: .never, pinned: .noneHeld) == .off)
        #expect(
            PostQuantumMode.decide(gateOpen: true, ratchet: false, switchOn: true, published: .version(5), pinned: .noneHeld)
                == .kept(.published(5)))
        #expect(PostQuantumMode.decide(gateOpen: true, ratchet: false, switchOn: false, published: .never, pinned: .held) == .kept(.pinned))
        #expect(
            PostQuantumMode.decide(gateOpen: true, ratchet: false, switchOn: true, published: .unreadable, pinned: .noneHeld) == .undecided)
        for mode in [PostQuantumMode.on, .kept(.pinned), .kept(.published(1)), .undecided] {
            #expect(mode.keepsRatchetOn, "\(mode)")
        }
        #expect(!PostQuantumMode.off.keepsRatchetOn)
    }

    @Test func theSwitchTurnsItOnAndOffUntilSomethingWasPublishedOrPinned() {
        #expect(PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: true, published: .never, pinned: .noneHeld) == .on)
        #expect(PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: true, published: .unreadable, pinned: .unreadable) == .on)
        #expect(PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: false, published: .never, pinned: .noneHeld) == .off)
    }

    @Test func publishingOrPinningKeepsItOnWithTheSwitchOff() {
        let published = PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: false, published: .version(7), pinned: .noneHeld)
        #expect(published == .kept(.published(7)) && published.isOn)
        let pinned = PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: false, published: .never, pinned: .held)
        #expect(pinned == .kept(.pinned) && pinned.isOn)
    }

    @Test func whatCannotBeReadIsNeverTakenForOff() {
        let unreadable = PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: false, published: .unreadable, pinned: .noneHeld)
        let unknownPins = PostQuantumMode.decide(gateOpen: true, ratchet: true, switchOn: false, published: .never, pinned: .unreadable)
        for mode in [unreadable, unknownPins] {
            #expect(mode == .undecided && !mode.isOn && !mode.isOff)
        }
    }

    /// One gate (the `pqxdh` contract, §2): the engine's ring answers to the configuration's gate, whatever gate it loaded
    /// under, so a shut gate leaves it no KEM prekey to read or mint, and the stored ones as they were.
    @Test func aShutConfigurationGateGivesARingThatMintsNoKemPrekey() throws {
        let store = KeptSecretStore(alice.keys.storedForm)
        var minted = try PrekeyRing.load(for: alice.keys, from: store, postQuantumGate: PostQuantumGate { true })
        _ = try minted.rotate(now: EngineFixture.start, postQuantum: true)
        let loadedOpen = try PrekeyRing.load(for: alice.keys, from: store, postQuantumGate: PostQuantumGate { true })
        #expect(loadedOpen.kemPrekeys.count == 1)
        let kemList = { () throws -> CBOR? in
            guard case .map(let entries) = try CBOR.decode(try #require(store.contents)) else {
                return nil
            }
            return entries.last { $0.key == .text("pqPrekeys") }?.value
        }
        let kept = try kemList()
        let fixture = EngineFixture(
            alice, configuration: MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable), prekeys: loadedOpen)
        var ring = try #require(fixture.engine.prekeyRing)
        #expect(ring.kemPrekeys.isEmpty && ring.kemPrekey(id: 1) == nil)
        #expect(throws: PrekeyRing.Failure.postQuantum(.unavailable)) { try ring.mintKemPrekeyIfNone(now: EngineFixture.start) }
        let rotation = try ring.rotate(now: EngineFixture.start + PrekeyRing.rotationMilliseconds, postQuantum: true)
        #expect(rotation.kemPrekey == nil && rotation.kemFailure == .postQuantum(.unavailable))
        #expect(try kemList() == kept && kept != nil, "written back as stored")
    }

    @Test func theEngineDecidesOnceAndLogsAKeptSwitch() throws {
        let store = KeptSecretStore(alice.keys.storedForm)
        var ring = try PrekeyRing.load(for: alice.keys, from: store)
        try ring.recordPqPublished(1234)
        let open = PostQuantumGate { true }
        let kept = EngineFixture(alice, configuration: MeshConfiguration(ratchet: true, postQuantumGate: open), prekeys: ring)
        #expect(kept.engine.postQuantum == .kept(.published(1234)))
        #expect(kept.log.all.contains("info mesh keeps post-quantum on: this identity published pqkeys version 1234"))
        let shut = EngineFixture(
            alice, configuration: MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: .unavailable), prekeys: ring)
        #expect(shut.engine.postQuantum == .off, "an iPhone below iOS 26")
        let fresh = try PrekeyRing.load(for: alice.keys, from: KeptSecretStore(alice.keys.storedForm))
        let on = EngineFixture(
            alice, configuration: MeshConfiguration(ratchet: true, postQuantum: true, postQuantumGate: open), prekeys: fresh)
        #expect(on.engine.postQuantum == .on)
        #expect(EngineFixture(alice, configuration: MeshConfiguration(ratchet: true), prekeys: fresh).engine.postQuantum == .off)
        #expect(!MeshConfiguration().postQuantum, "off where a test starts, as the ratchet is; the app and knit-peer turn it on")
        let ratchetOff = EngineFixture(alice, configuration: MeshConfiguration(postQuantumGate: open), prekeys: ring, started: false)
        #expect(ratchetOff.engine.postQuantum == .kept(.published(1234)) && ratchetOff.engine.configuration.ratchet, "kept on, ratchet too")
    }

    /// Revision 43: a Release build defaults the switch off, and on iOS a Debug install and a TestFlight one share the
    /// Keychain identity. An identity a Debug build published under, started with the switch off over the same item and an
    /// empty database (a reinstall keeps the Keychain and loses the database, ADR 2026-09.tkww), keeps post-quantum and the
    /// ratchet on, and its profile still carries the bits, `CAP_PQ` and `pqv`; one that never published stays classical.
    @Test func aBuildDefaultingOffKeepsPostQuantumOverAnIdentityADebugBuildPublished() throws {
        let keychain = KeptSecretStore(alice.keys.storedForm)
        let debug = try EngineFixture.postQuantum(alice, keychain: keychain)
        #expect(debug.engine.postQuantum == .on)
        _ = try debug.ownPqKeys()
        let open = PostQuantumGate { true }
        let releaseDefault = MeshConfiguration(ratchet: true, postQuantum: false, postQuantumGate: open)
        let release = try EngineFixture.ratcheting(alice, stores: .inMemory(), keychain: keychain, configuration: releaseDefault, seed: 9)
        #expect(release.engine.postQuantum == .kept(.published(EngineFixture.start)) && release.engine.configuration.ratchet)
        let profile = try release.ownProfileContent()
        #expect(Capabilities(rawValue: profile.capabilities ?? 0).isSuperset(of: Capabilities.ratchetSuite.union(.pq)))
        #expect(profile.pqv == EngineFixture.start + 1, "republished past the version the Keychain kept, as a reinstall does")
        let never = try EngineFixture.ratcheting(
            bob, stores: .inMemory(), keychain: KeptSecretStore(bob.keys.storedForm), configuration: releaseDefault, seed: 10)
        #expect(never.engine.postQuantum == .off)
        #expect(!Capabilities(rawValue: try never.ownProfileContent().capabilities ?? 0).contains(.pq), "no bit")
    }

    /// A v4 envelope is a DM form by the wire rule, so the spool and the replays take it, but a build whose post-quantum is
    /// off never routes it to the ratchet (the `pqxdh` contract, §2).
    @Test func aV4EnvelopeIsADirectFormThatAnOffBuildDoesNotOpen() {
        let initial = RatchetInit(eph: [UInt8](repeating: 1, count: 32), pkid: 1, at: 1, pq: PqInit(kpkid: 1, kct: [1]))
        let header = RatchetHeader(se: 1, ek: [UInt8](repeating: 5, count: 32), pe: 0, n: 0, initial: initial)
        let v4 = EncEnvelope(version: EncEnvelope.Version.pqInit, nonce: [], ct: [1], keys: [], ratchet: header)
        #expect(RatchetInbound.isDmRatchetForm(v4))
        #expect(!RatchetInbound.opensDirect(v4, postQuantum: .off))
    }

    /// A v4 envelope addressed to a build whose post-quantum is off is what any version it cannot open is: dropped locally,
    /// and still kept in custody and relayed, since neither the router nor custody reads `v` (contract, "Who compatibility
    /// is owed to").
    @Test(arguments: [false, true])
    func aV4DirectMessageToUsIsDroppedLocallyAndStillCarriedAndRelayed(ratchet: Bool) throws {
        let fixture = EngineFixture(alice, configuration: MeshConfiguration(ratchet: ratchet, postQuantum: false))
        #expect(fixture.engine.postQuantum == .off)
        fixture.link(bob, carol)
        try fixture.pin(bob)
        fixture.advance(1000)
        fixture.transport.clear()
        _ = fixture.engine.drainEvents()
        let pq = PqInit(kpkid: 1, kct: [UInt8](repeating: 9, count: 1568))
        let initial = RatchetInit(eph: [UInt8](repeating: 1, count: 32), pkid: 1, at: EngineFixture.start, pq: pq)
        let ek = [UInt8](repeating: 5, count: 32)
        let header = RatchetHeader(se: 1, ek: ek, pe: 0, n: 0, initial: initial, flags: RatchetHeader.resetFlag)
        let ct = [UInt8](repeating: 2, count: 40)
        let v4 = EncEnvelope(version: EncEnvelope.Version.pqInit, nonce: [], ct: ct, keys: [], ratchet: header)
        let id = frameIdOf("v4-dm")
        let envelope = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: bob.nodeId.string,
            sentAt: EngineFixture.start,
            recipientId: alice.nodeId.string,
            payload: ChatContent(enc: v4).encoded
        )
        fixture.deliver(try bob.signed(envelope), from: bob)
        #expect(fixture.engine.dropped[.cannotOpen] == 1)
        #expect(fixture.stores.custody.contains(id), "kept in custody")
        fixture.advance(1000)
        #expect(fixture.transport.written(.chat).map(\.to) == [carol.nodeId], "relayed on")
        let shown = fixture.engine.drainEvents().contains { event in
            if case .received = event {
                return true
            }
            return false
        }
        #expect(!shown)
    }

    /// A v4 DM our own custody hands back at start, to a build whose post-quantum is off: the replay takes it by the wire
    /// rule, and the routing gate drops it locally, with no row, no session and its custody copy kept (the `pqxdh` contract,
    /// §2; the blobs review).
    @Test func aCustodiedV4ReplayedAtStartByAnOffBuildIsDroppedAndKept() throws {
        let fixture = try EngineFixture.ratcheting(alice, configuration: MeshConfiguration(ratchet: true, postQuantum: false))
        #expect(fixture.engine.postQuantum == .off)
        try fixture.pin(bob)
        _ = fixture.engine.drainEvents()
        let pq = PqInit(kpkid: 1, kct: [UInt8](repeating: 9, count: 1568))
        let initial = RatchetInit(eph: [UInt8](repeating: 1, count: 32), pkid: 1, at: EngineFixture.start, pq: pq)
        let header = RatchetHeader(se: 1, ek: [UInt8](repeating: 5, count: 32), pe: 0, n: 0, initial: initial)
        let v4 = EncEnvelope(
            version: EncEnvelope.Version.pqInit, nonce: [], ct: [UInt8](repeating: 2, count: 40), keys: [], ratchet: header)
        let id = frameIdOf("v4-in-custody")
        let envelope = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: bob.nodeId.string,
            sentAt: EngineFixture.start,
            recipientId: alice.nodeId.string,
            payload: ChatContent(enc: v4).encoded
        )
        let frame = try bob.signed(envelope)
        let now = fixture.clock.wallMilliseconds()
        fixture.stores.custody.store(
            CarriedFrame(envelope: frame.envelope, sig: frame.wire.sig, signed: frame.wire.signed), origin: .relayed, now: now)
        let dropped = fixture.engine.dropped[.cannotOpen] ?? 0
        fixture.engine.replayCustodiedRatchetMessages()
        #expect(fixture.engine.dropped[.cannotOpen] == dropped + 1)
        #expect(fixture.ratchetRecords(of: bob).session == nil, "no ratchet row")
        #expect(fixture.stores.messages.message(id) == nil)
        #expect(fixture.stores.custody.contains(id), "still carried")
        let shown = fixture.engine.drainEvents().contains { event in
            if case .received = event {
                return true
            }
            return false
        }
        #expect(!shown)
    }

    @Test func aPqkeysFrameIsRelayedAndNeverKeptInCustody() throws {
        let fixture = EngineFixture(alice, configuration: MeshConfiguration(ratchet: true))
        fixture.link(bob, carol)
        try fixture.pin(bob)
        fixture.advance(1000)
        fixture.transport.clear()
        let content = PqKeysContent(
            version: EngineFixture.start,
            kem: PqPrekey(id: 1, pub: [UInt8](repeating: 1, count: 1568), sig: [UInt8](repeating: 2, count: 64)),
            idk: PqIdentity(pub: [UInt8](repeating: 3, count: 2592), sig: [UInt8](repeating: 4, count: 4627)))
        let id = frameIdOf("pqkeys-1")
        let envelope = RelayEnvelope(
            type: .pqkeys, id: id, senderId: bob.nodeId.string, sentAt: EngineFixture.start, payload: content.encoded)
        fixture.deliver(try bob.signed(envelope), from: bob)
        #expect(!fixture.stores.custody.contains(id))
        fixture.advance(1000)
        #expect(fixture.transport.written(.pqkeys).map(\.to) == [carol.nodeId])
    }
}
