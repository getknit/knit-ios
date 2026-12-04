import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Which anchored init the identity's item keeps (ADR 2026-10.wcex, amended by ADR 2026-11.a25p): only one whose session is
/// no quiet responder (``QuietSession/keepsAnchor(_:)``). A quiet responder's anchor stays out of the item, so a reinstall
/// rebuilds the session fresh from the peer's next copy; the first seal that ends the quiet keeps it, an answer on accept, a
/// receipt to a stranger's DM and a seed's ack among them; a reclaim keeps it at once; and the start's pass keeps by the
/// same rule.
@Suite struct RatchetAnchorKeepTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private var now: Int64 { EngineFixture.start }

    /// The iPhone over `stores` and `keychain`, with Alice an Android phone pinned, not accepted.
    private func rig(stores: MeshStores = .inMemory(), keychain: KeptSecretStore) throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.transport.clear()
        return (fixture, android)
    }

    private func intro() -> MessageContent {
        MessageContent(
            body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Alice", status: "", contactRequest: true))
    }

    private func initEph(of frame: TestFrame) throws -> [UInt8] {
        try #require(try ChatContent(decoding: frame.envelope.payload).enc?.ratchet?.initial).eph
    }

    private func kept(_ eph: [UInt8], in fixture: EngineFixture) -> Bool {
        fixture.engine.prekeyRing?.answered(eph, by: alice.nodeId, now: fixture.clock.wallMilliseconds()) == true
    }

    /// A quiet responder keeps nothing; reinstalled, it establishes afresh from Alice's next copy of the same init, as a
    /// responder anchored on it, and sends no flagged reset.
    @Test func aQuietResponderThatReinstallsRebuildsTheSessionFreshAndSendsNoReset() throws {
        let keychain = KeptSecretStore(me.keys.storedForm)
        let (fixture, android) = try rig(keychain: keychain)
        let prekey = try fixture.ourPrekey()
        let first = try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true)
        fixture.deliver(first, from: android)
        let eph = try initEph(of: first)
        #expect(fixture.ratchetRecords(of: alice).session?.peerInitEphPub == eph)
        #expect(!kept(eph, in: fixture), "a quiet responder's anchor stays out of the item")

        let (reinstalled, _) = try rig(keychain: keychain)
        reinstalled.deliver(
            try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + 1, v3: true), from: android)
        let session = try #require(reinstalled.ratchetRecords(of: alice).session)
        #expect(session.peerInitEphPub == eph && !session.weAreInitiator && session.confirmed, "rebuilt as its responder")
        #expect(reinstalled.engine.dropped[.ratchetNoSession] == nil)
        #expect(reinstalled.resetsSent(to: alice).isEmpty, "no flagged reset")
    }

    /// A reset a quiet responder seals ends its quiet too, whatever its plan: the peer may adopt it, so X is kept, and a
    /// reinstall reads a copy of X as a lost session's rather than rebuilding a root the peer left.
    @Test func aQuietRespondersResetKeepsItsAnchorAndAReinstallReadsXAsStale() throws {
        let keychain = KeptSecretStore(me.keys.storedForm)
        let (fixture, android) = try rig(keychain: keychain)
        let prekey = try fixture.ourPrekey()
        let first = try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true)
        fixture.deliver(first, from: android)
        let eph = try initEph(of: first)
        #expect(!kept(eph, in: fixture))
        guard case .sent = fixture.engine.sendSessionReset(to: alice.nodeId, now: now + 1, cause: .onDemand) else {
            Issue.record("the reset went")
            return
        }
        #expect(kept(eph, in: fixture), "kept once the reset committed")

        let (reinstalled, _) = try rig(keychain: keychain)
        reinstalled.deliver(
            try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + 2, v3: true), from: android)
        #expect(reinstalled.engine.dropped[.ratchetNoSession] == 1, "it reads as a lost session's")
        #expect(reinstalled.ratchetRecords(of: alice).session?.peerInitEphPub != eph, "X is not rebuilt")
        #expect(!reinstalled.resetsSent(to: alice).isEmpty, "the lost session's own recovery runs instead (ADR 2026-10.wcex)")
    }

    /// The keep lands once a seal ends the quiet: our answer when the user accepts.
    @Test func theKeepLandsAfterAnAnswerOnAccept() throws {
        let (fixture, android) = try rig(keychain: KeptSecretStore(me.keys.storedForm))
        let first = try android.dm(intro(), to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now, v3: true)
        fixture.deliver(first, from: android)
        let eph = try initEph(of: first)
        #expect(!kept(eph, in: fixture))
        fixture.engine.accept(alice.nodeId.string)
        #expect(fixture.answers(to: android).count == 1)
        #expect(kept(eph, in: fixture), "kept once the answer committed")
    }

    /// Our sealed receipt to a stranger's DM ends the quiet too.
    @Test func theKeepLandsAfterAReceiptToAStrangersDm() throws {
        let (fixture, android) = try rig(keychain: KeptSecretStore(me.keys.storedForm))
        let first = try android.dm("hi", to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("dm-1"), sentAt: now)
        fixture.deliver(first, from: android)
        #expect(fixture.sealedReceipts(to: android).count == 1 && fixture.answers(to: android).isEmpty)
        #expect(kept(try initEph(of: first), in: fixture), "kept once the receipt committed")
    }

    /// And so does a seed's ack, to a co-member of a group the user accepted. In a group the user hasn't accepted we are
    /// quiet toward its co-member, so no ack goes and nothing is kept (ADR 2026-12.a4f2).
    @Test(arguments: [true, false])
    func theKeepLandsAfterASeedAck(groupAccepted: Bool) throws {
        let (fixture, android) = try rig(keychain: KeptSecretStore(me.keys.storedForm))
        let group = fixture.holdGroup(with: [alice], accepted: groupAccepted)
        let author = GroupFormAuthor(android, in: group.id)
        let seed = try author.seedDm(to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("seed-1"), sentAt: now)
        fixture.deliver(seed, from: android)
        #expect(fixture.controls(to: android).contains { $0.ctl == MessageContent.Control.groupKeyAck } == groupAccepted)
        #expect(kept(try initEph(of: seed), in: fixture) == groupAccepted, "kept once the ack committed, and only then")
    }

    /// The start's pass keeps by the same rule: a quiet responder's anchor stays out of the item after a restart.
    @Test func theStartPassLeavesAQuietRespondersAnchorOut() throws {
        let stores = MeshStores.inMemory()
        let keychain = KeptSecretStore(me.keys.storedForm)
        let (fixture, android) = try rig(stores: stores, keychain: keychain)
        let first = try android.dm(intro(), to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now, v3: true)
        fixture.deliver(first, from: android)
        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + 60_000)
        #expect(!kept(try initEph(of: first), in: restarted))
        restarted.engine.accept(alice.nodeId.string)
        let again = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + 120_000)
        #expect(kept(try initEph(of: first), in: again), "answered, it is kept, and a restart keeps it")
    }
}
