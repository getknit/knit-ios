import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our own group seeds toward a member we are quiet toward (the `quiet-ticks` contract §3-§4, revision 6; ADR 2026-12.a4f2;
/// knit-ios #66), on the iPhone with the switch on and Alice pinned as an Android phone with the ratchet. A distribution the
/// user's act starts (here a reaction in a group the user has not accepted, which mints with no row) goes, as a seal the user
/// starts. A re-send, from the outbox's flush or a key request's answer, is held: nothing sealed, no floor stamped, the
/// outbox untouched, so it goes at the first trigger once we are no longer quiet.
@Suite struct MeshEngineQuietSeedTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private var now: Int64 { EngineFixture.start }
    /// Alice's marked intro, which earns no receipt, so the session stays one we answer and have sealed nothing on.
    private static let intro = MessageContent(
        body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Alice", status: "", contactRequest: true))

    /// The iPhone with Alice pinned.
    private func rig() throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.transport.clear()
        return (fixture, android)
    }

    /// A group with Alice that `fixture` holds and the user has not accepted.
    private func group(_ fixture: EngineFixture) throws -> GroupRecord {
        try #require(fixture.stores.groups.group(fixture.holdGroup(with: [alice]).id))
    }

    /// Alice's intro opened: we hold her session as its responder, and have sealed nothing on it.
    private func openIntro(_ fixture: EngineFixture, _ android: AndroidPeer) throws {
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        let session = try #require(fixture.ratchetRecords(of: alice).session)
        #expect(!session.weAreInitiator && session.sendEpoch == 0, "a quiet responder")
    }

    /// Our reaction in `group`, which mints our first send chain there and distributes its seed.
    private func react(_ fixture: EngineFixture, in group: GroupRecord) {
        let reaction = ReactionRecord(messageId: frameIdOf("gm-x"), reactor: me.nodeId, emoji: "\u{1F525}", updatedAt: now)
        fixture.engine.sendGroupReaction(reaction, in: group)
    }

    private func seeds(_ fixture: EngineFixture, to android: AndroidPeer) -> Int {
        fixture.controls(to: android).count { $0.ctl == MessageContent.Control.groupKey }
    }

    /// The user's own act distributes to a quiet member, ungated, and that seal ends the quiet, as any seal the user starts.
    @Test func aDistributionTheUserStartsGoesToAQuietMember() throws {
        let (fixture, android) = try rig()
        let group = try group(fixture)
        try openIntro(fixture, android)
        react(fixture, in: group)
        #expect(seeds(fixture, to: android) == 1, "the mint's seed went")
        #expect(fixture.ratchetRecords(of: alice).session?.sendEpoch == 1, "sealed under her session")
    }

    /// A seed we distributed under a session we lost, Alice's intro then opening a fresh one we answer and have never sealed
    /// on: the flush and the key request's answer, which a new root would otherwise let go at once, are held. The user's
    /// accept, of the group or of Alice's DM, sends it at once (revision 7); a DM's accept sends no seed ack.
    @Test(arguments: ["group", "dm"])
    func aReSendToAQuietMemberIsHeldWithNoFloorStamped(accepting: String) throws {
        let (fixture, android) = try rig()
        let group = try group(fixture)
        react(fixture, in: group)
        #expect(seeds(fixture, to: android) == 1, "the mint's seed, under a session it started")
        guard case .settled(true) = fixture.engine.ratchet.forget(alice.nodeId) else {
            Issue.record("the session was forgotten")
            return
        }
        try openIntro(fixture, android)
        let outbox = fixture.stores.groupRatchet.keySend(group.id, member: alice.nodeId)
        #expect(outbox != nil && outbox?.ackedEpoch == 0, "the seed is still owed")
        let key = GroupSendFloors.Key(group.id, alice.nodeId)
        let floor = fixture.engine.groupFloors.seeds[key]
        fixture.transport.clear()

        fixture.engine.flushPendingGroupKeys(for: alice.nodeId, force: false)
        fixture.engine.redistributeGroupKey(in: group.id, to: alice.nodeId)
        #expect(fixture.chats(to: alice).isEmpty, "nothing sealed")
        #expect(fixture.engine.groupFloors.seeds[key] == floor, "no floor stamped")
        #expect(fixture.stores.groupRatchet.keySend(group.id, member: alice.nodeId) == outbox, "the outbox untouched")
        #expect(fixture.ratchetRecords(of: alice).session?.sendEpoch == 0, "still quiet")
        let held = "mesh no group seed for \(group.id) to \(alice.nodeId): we are quiet toward them"
        #expect(fixture.log.all.contains { $0.contains(held) })

        fixture.engine.accept(accepting == "group" ? group.id : alice.nodeId.string)
        #expect(seeds(fixture, to: android) == 1, "accepted, the held re-send goes at once")
        #expect(fixture.engine.groupFloors.seeds[key]?.sends == 1, "and stamps the floor")
        if accepting == "dm" {
            #expect(!fixture.controls(to: android).contains { $0.ctl == MessageContent.Control.groupKeyAck }, "a DM accept acks no seed")
        }
    }
}
