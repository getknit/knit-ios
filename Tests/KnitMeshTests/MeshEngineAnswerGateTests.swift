import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The widened answer gate (the `one-sided-adds` contract §4, as knit-next ADR 2026-11.sc3w has it; `IntroSync.answerGate`,
/// `IntroSync.kt:553-558`, `MeshManager.kt:802-815` at `1fee72fc5`): beyond an accepted DM, an init is answered for a
/// sender our session row has sealed to before, and for a co-member of a group whose thread is accepted, never for a
/// stranger's group; and the accept hook's rules from Android's build: an answer that cannot be sealed yet is owed for
/// the pin, the start answers accepted quiet responders, and the debts are capped.
@Suite struct MeshEngineAnswerGateTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private static let minute: Int64 = 60_000
    /// Alice's marked intro, which earns no receipt, so the session stays one we answer and have sealed nothing on.
    private static let intro = MessageContent(
        body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Alice", status: "", contactRequest: true))
    private var now: Int64 { EngineFixture.start }

    private func rig(stores: MeshStores = .inMemory(), keychain: KeptSecretStore? = nil) throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.transport.clear()
        return (fixture, android)
    }

    /// A session we have sealed on before, here with a receipt to a stranger's DM, answers that stranger's reset at once:
    /// the row's send epoch is monotone across the re-root, as a race loser's adopted root's is (Kotlin's `neverSealed`).
    @Test func aSessionWeSealedOnBeforeAnswersTheNextInitAtOnce() throws {
        let (fixture, android) = try rig()
        let prekey = try fixture.ourPrekey()
        fixture.deliver(try android.dm("hi", to: me, prekey: prekey, id: frameIdOf("dm-1"), sentAt: now), from: android)
        let receipt = try #require(fixture.sealedReceipts(to: android).first)
        #expect(plaintext(try android.open(receipt, from: me, now: now)) != nil)
        #expect(fixture.answers(to: android).isEmpty, "a stranger: no answer to the first init")
        fixture.advance(2 * Self.minute)
        fixture.transport.clear()
        let reset = try android.resetDm(to: me, prekey: prekey, id: frameIdOf("reset-1"), at: now + 2 * Self.minute)
        fixture.deliver(reset, from: android)
        let session = try #require(fixture.ratchetRecords(of: alice).session)
        #expect(session.sendEpoch > 0, "the row has sealed before")
        #expect(fixture.answers(to: android).count == 1, "the reset's init answered at once, though Alice is no contact")
    }

    /// A co-member of a group whose thread we accepted gets its root-only group key's init answered: no seed is adopted,
    /// so no ack would answer it.
    @Test func aCoMemberOfAnAcceptedGroupGetsItsRootOnlyInitAnswered() throws {
        let (fixture, android) = try rig()
        let group = fixture.holdGroup(with: [alice])
        fixture.stores.conversations.accept(group.id)
        fixture.deliver(try rootOnly(group, from: android, to: try fixture.ourPrekey()), from: android)
        #expect(fixture.answers(to: android).count == 1)
    }

    /// A stranger's group, held but never accepted, does not count, nor does one we left.
    @Test(arguments: [false, true])
    func aCoMemberOfAStrangersGroupIsNotAnswered(left: Bool) throws {
        let (fixture, android) = try rig()
        let group = fixture.holdGroup(with: [alice], left: left)
        if left {
            fixture.stores.conversations.accept(group.id)
        }
        fixture.deliver(try rootOnly(group, from: android, to: try fixture.ourPrekey()), from: android)
        #expect(fixture.answers(to: android).isEmpty)
    }

    /// An accept whose answer cannot be sealed yet, the sender's bits not pinned, owes the init, and the pin that brings
    /// them answers it (`answerOnAccept`, `IntroSync.kt:399-405`).
    @Test func anAcceptThatCannotSealYetOwesTheInitForThePin() throws {
        let stores = MeshStores.inMemory()
        let keychain = KeptSecretStore(me.keys.storedForm)
        let (first, android) = try rig(stores: stores, keychain: keychain)
        first.deliver(
            try android.dm(Self.intro, to: me, prekey: try first.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        // A restart drops the debt; the row then loses the bits, as a pin from a card alone would leave it.
        var row = try #require(stores.peers.peer(alice.nodeId))
        row.capabilities = nil
        row.protocolVersion = nil
        stores.peers.upsert(row)
        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + Self.minute)
        restarted.transport.clear()
        restarted.engine.accept(alice.nodeId.string)
        #expect(restarted.answers(to: android).isEmpty, "nothing sealable yet")
        restarted.deliver(try android.profile(publishedAt: now + 2 * Self.minute), from: alice)
        #expect(restarted.answers(to: android).count == 1, "the pin paid the debt")
    }

    /// The start answers an accepted peer whose session we answer and have sealed nothing on: the accept came while the
    /// answer could not go, and the debt died with the process.
    @Test func theStartAnswersAnAcceptedQuietResponder() throws {
        let stores = MeshStores.inMemory()
        let keychain = KeptSecretStore(me.keys.storedForm)
        let (first, android) = try rig(stores: stores, keychain: keychain)
        first.deliver(
            try android.dm(Self.intro, to: me, prekey: try first.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        stores.conversations.accept(alice.nodeId.string) // Past the engine's hook, as an accept the process never acted on.
        #expect(first.answers(to: android).isEmpty)
        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + Self.minute)
        #expect(restarted.answers(to: android).count == 1, "answered at start")
    }

    /// At most 256 debts are held, the oldest owed evicted (`MAX_OWED`, `IntroSync.kt:545`).
    @Test func theDebtsAreCappedTheOldestEvicted() throws {
        var answers = RatchetAnswers()
        let peers = try (0...RatchetAnswers.maxOwed).map { index in
            try #require(NodeId(bytes: [UInt8](repeating: 7, count: 14) + [UInt8(index >> 8), UInt8(index & 0xFF)]))
        }
        for (index, peer) in peers.enumerated() {
            _ = answers.owe(RatchetAnswers.Init(eph: [UInt8](repeating: 1, count: 32), resetFlagged: false), to: peer, now: Int64(index))
        }
        #expect(answers.takeDebt(of: peers[0]) == nil, "the oldest went")
        #expect(answers.takeDebt(of: peers[1]) != nil && answers.takeDebt(of: peers[RatchetAnswers.maxOwed]) != nil)
    }

    /// Alice's group key for `group` carrying a root alone, no seed, sealed as her first DM to us.
    private func rootOnly(_ group: GroupInfo, from android: AndroidPeer, to prekey: PeerPrekey) throws -> TestFrame {
        let root = GroupRootPayload(root: fixtureBytes(32, seed: 9), version: 1, minter: alice.nodeId.string)
        let content = MessageContent(
            body: "", ctl: MessageContent.Control.groupKey, gk: GroupKeyPayload(groupId: group.id, keys: [], gr: root, group: group))
        return try android.dm(content, to: me, prekey: prekey, id: frameIdOf("gk-root"), sentAt: now)
    }
}
