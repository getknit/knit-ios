import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Carol's first-contact intro to Bob in `ios-emitted-v1.json` (``EmittedContactRequest``, ADR 2026-11.a25p): what it
/// says, and what a Bob holding no contact for Carol does with the committed copy, as knit-next's `IosEmittedVectorTest`
/// checks it with Android's engine.
extension EmittedVectorTests {
    /// A fresh run's intro: a v3 `CTL_PROFILE` to Bob, its init naming bobSpk1, marked as a contact request.
    @Test func carolsContactRequestSaysWhatTheRunDid() throws {
        let (carol, alice, bob) = (try carol(), try keyed("alice"), try bob())
        let built = try EmittedRatchetFrames.vectors(carol: carol, alice: alice, bob: bob, committed: nil)
        let entry = try #require(built.frames[EmittedContactRequest.name]?.sealed)
        #expect(entry.version == 3 && entry.form == "dm" && entry.se == 1 && entry.pe == 0 && entry.n == 0)
        #expect(entry.initPrekey == "bobSpk1", "a first contact: the init rides")
        #expect(entry.content.ctl == 8 && entry.content.pr?.contactRequest == true, "marked")
        // The start's republish moves the version to the clock: an ordinary edited profile, never the version-0 edge.
        #expect(entry.content.pr?.name == "Carol" && entry.content.pr?.status == "hi" && (entry.content.pr?.version ?? 0) > 0)
        let shifted = try EmittedContactRequest.make(carol: carol, bob: bob, wall: EmittedContactRequest.start + 1)
        let current = try EmittedContactRequest.make(carol: carol, bob: bob)
        #expect(
            !EmittedRatchetFrames.isCurrent(Hex.encode(shifted.wire.encoded), signed: current.wire.signed, by: carol.bundle),
            "a run at another clock is stale")
    }

    /// Bob's engine, holding bobSpk1 and no contact for Carol, pins her committed ratchet profile and receives the committed
    /// intro: the mark reads `true`, a request is recorded, and nothing goes back to her.
    @Test(.disabled(if: VectorFile.writing))
    func aBobWithNoContactRecordsTheCommittedRequestAndAnswersNothing() throws {
        let committed = try #require(EmittedVectors.committed, "run the tests with KNIT_WRITE_VECTORS=1 to write the file")
        let (carol, bob) = (try carol(), try bob())
        let entry = try #require(committed.frames[EmittedContactRequest.name])
        #expect(entry.sealed?.content.pr?.contactRequest == true)
        let pair = try EmittedRatchetFrames.prekeyPair("bobSpk1")
        let ring = try PrekeyRing.load(for: bob, from: KeptSecretStore(bob.storedForm)) { pair }
        let fixture = EngineFixture(
            TestPeer(keys: bob), configuration: MeshConfiguration(ratchet: true), prekeys: ring, wall: EmittedContactRequest.start)
        let sender = TestPeer(keys: carol)
        let profile = try EmittedRatchetReplay.written(try #require(committed.frames[EmittedRatchetFrames.Name.profile]).wire)
        fixture.engine.receiveAdmitted(InboundFrame(wire: profile.wire, envelope: profile.envelope, from: sender.nodeId))
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        let intro = try EmittedRatchetReplay.written(entry.wire)
        fixture.engine.receiveAdmitted(InboundFrame(wire: intro.wire, envelope: intro.envelope, from: sender.nodeId))
        #expect(fixture.stores.contactRequests.request(of: carol.nodeId) != nil, "a request is recorded")
        #expect(fixture.engine.drainEvents().contains(.contactRequested(carol.nodeId)))
        #expect(
            fixture.transport.written(.chat).allSatisfy { $0.envelope.recipientId != carol.nodeId.string }, "no answer goes to Carol")
    }
}
