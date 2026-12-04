import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Our delivery ticks toward a sender whose init we hold as a quiet responder (the `quiet-ticks` contract §1-§2; knit-ios
/// #66, knit-next #377), on the iPhone with the switch on and Alice pinned as an Android phone with the ratchet, linked, so
/// each tick goes live (`sealLiveTick`). Alice's marked intro leaves the iPhone her responder with nothing sealed; a room post
/// of hers then draws a tick, sealed exactly when the answer gate would let us answer her (``MeshEngine/mayAnswer(_:)``),
/// her own block apart, and otherwise sent as the cleartext receipt.
@Suite struct MeshEngineQuietTickTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private var now: Int64 { EngineFixture.start }
    /// Alice's marked intro, which earns no receipt, so the session stays one we answer and have sealed nothing on.
    private static let intro = MessageContent(
        body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Alice", status: "", contactRequest: true))

    /// How our tick for one of Alice's room posts went.
    private enum TickForm: Equatable {
        case clear
        case sealed
    }

    /// What the user did that may make Alice accepted, written to the stores alone, after her intro opened, so nothing is
    /// answered by the write itself, as a stale read inside the seal's unit would find it.
    enum Acceptance: CaseIterable, Sendable {
        case unaccepted
        case dmAccepted
        case verified
        case authored
        case acceptedGroup
        case carolsGroup
        case carolsGroupCarolBlocked
    }

    private func rig() throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me)
        let android = try AndroidPeer(alice)
        try fixture.pin(android)
        fixture.link(alice)
        fixture.transport.clear()
        return (fixture, android)
    }

    /// Alice's intro opened: we hold her session as its responder, and have sealed nothing on it.
    private func openIntro(_ fixture: EngineFixture, _ android: AndroidPeer) throws {
        fixture.deliver(
            try android.dm(Self.intro, to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now), from: android)
        let session = try #require(fixture.ratchetRecords(of: alice).session)
        #expect(!session.weAreInitiator && session.sendEpoch == 0, "a quiet responder")
        #expect(fixture.answers(to: android).isEmpty, "her answer is held")
    }

    /// Our tick for a fresh room post of Alice's, live over her link.
    private func tick(_ fixture: EngineFixture, _ android: AndroidPeer, post: String) throws -> TickForm? {
        fixture.transport.clear()
        fixture.deliver(try alice.roomPost("hi", id: frameIdOf(post), sentAt: now), from: alice)
        let clear = try fixture.transport.written(.receipt).filter { $0.to == alice.nodeId }.map { written in
            try ReceiptContent(decoding: written.envelope.payload).ackId
        }
        let sealed = fixture.sealedReceipts(to: android).compactMap { android.receiptAcks($0, from: me) }
        switch (clear, sealed) {
        case ([frameIdOf(post)], []):
            return .clear
        case ([], [[frameIdOf(post)]]):
            return .sealed
        default:
            Issue.record("expected one tick, clear or sealed; got \(clear) and \(sealed)")
            return nil
        }
    }

    private func accept(_ acceptance: Acceptance, on fixture: EngineFixture) throws {
        switch acceptance {
        case .unaccepted:
            return
        case .dmAccepted:
            fixture.stores.conversations.accept(alice.nodeId.string)
        case .verified:
            var row = try #require(fixture.stores.peers.peer(alice.nodeId))
            row.verified = true
            fixture.stores.peers.upsert(row)
        case .authored:
            let thread = alice.nodeId.string
            let ours = MessageRecord(
                id: frameIdOf("ours"), senderId: me.nodeId, recipientId: alice.nodeId, conversationId: thread, body: "x", sentAt: now)
            fixture.stores.messages.save(ours)
        case .acceptedGroup:
            fixture.stores.conversations.accept(fixture.holdGroup(with: [alice]).id)
        case .carolsGroup, .carolsGroupCarolBlocked:
            // Carol is a contact who wrote in the group, so its thread is accepted, and Alice is on its roster.
            let group = fixture.holdGroup(with: [alice, carol])
            fixture.stores.conversations.accept(carol.nodeId.string)
            let carols = MessageRecord(
                id: frameIdOf("carols"), senderId: carol.nodeId, recipientId: nil, conversationId: group.id, body: "x", sentAt: now)
            fixture.stores.messages.save(carols)
            if acceptance == .carolsGroupCarolBlocked {
                fixture.stores.blocks.block(carol.nodeId, deviceTag: nil)
            }
        }
    }

    /// The contract's parity (revision 1): on a quiet row, Alice unblocked, the tick goes in the clear exactly when the
    /// answer gate would refuse her. Carol's block drops her from the group's senders, as the gate drops her, so ticks to
    /// Alice go in the clear again until our first seal to her (the contract §5's accepted cost).
    @Test(arguments: Acceptance.allCases)
    func aTickToAQuietSenderIsClearExactlyWhenTheGateWouldRefuseThem(acceptance: Acceptance) throws {
        let (fixture, android) = try rig()
        try openIntro(fixture, android)
        try accept(acceptance, on: fixture)
        let mayAnswer = fixture.engine.mayAnswer(alice.nodeId)
        let before = fixture.ratchetRecords(of: alice)
        let form = try tick(fixture, android, post: "post-1")
        let expected: TickForm = [.unaccepted, .carolsGroupCarolBlocked].contains(acceptance) ? .clear : .sealed
        #expect(form == expected)
        #expect((form == .clear) == !mayAnswer, "the quiet test and the answer gate agree")
        if form == .clear {
            #expect(fixture.ratchetRecords(of: alice) == before, "a quiet refusal writes nothing")
            #expect(fixture.engine.receipts.receiptsSealedFallback == 0, "and counts no fallback")
            #expect(try tick(fixture, android, post: "post-2") == .clear, "and the next stays quiet")
        } else {
            #expect(fixture.ratchetRecords(of: alice).session?.sendEpoch == 1, "the seal ended the quiet")
        }
    }

    /// Alice's own block plays no part (the contract §1): a block never shows on the air, so a peer never accepted gets
    /// the clear tick blocked or not, and an accepted one the sealed tick, though the answer gate refuses a blocked peer.
    @Test(arguments: [false, true])
    func aBlockOfTheSenderNeverChangesTheTicksForm(accepted: Bool) throws {
        let (fixture, android) = try rig()
        try openIntro(fixture, android)
        try accept(accepted ? .dmAccepted : .unaccepted, on: fixture)
        fixture.stores.blocks.block(alice.nodeId, deviceTag: nil)
        #expect(!fixture.engine.mayAnswer(alice.nodeId))
        let before = fixture.ratchetRecords(of: alice)
        #expect(try tick(fixture, android, post: "post-1") == (accepted ? .sealed : .clear))
        if !accepted {
            #expect(fixture.ratchetRecords(of: alice) == before, "a quiet refusal writes nothing, blocked or not")
        }
    }

    /// With no session at all, a tick is not quiet: it starts one as initiator, as before (the contract §7's gap, unchanged).
    @Test func aTickWithNoSessionStartsOneAsBefore() throws {
        let (fixture, android) = try rig()
        #expect(try tick(fixture, android, post: "post-1") == .sealed)
        #expect(fixture.ratchetRecords(of: alice).session?.weAreInitiator == true)
    }
}
