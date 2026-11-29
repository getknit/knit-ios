import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Carol's first-contact intro to Bob for `ios-emitted-v1.json` (ADR 2026-11.a25p; the `one-sided-adds` contract, Vectors):
/// a run of its own, apart from the main one (``EmittedRatchetFrames``), since its reader is a Bob who holds no session and
/// no contact for Carol. Carol's engine pins Bob from a profile carrying the ratchet's bits and bobSpk1, then adds him from
/// his contact link, which seals her profile to him as a v3 `CTL_PROFILE` marked `contactRequest`, its X3DH init riding.
/// knit-next's `IosEmittedVectorTest` opens it as such a Bob, checks the mark reads `true`, that a request is recorded and
/// that no answer goes. Its draws are fixed (``keyPairSeeds``), its frame id from the engine's seeded generator.
enum EmittedContactRequest {
    /// The entry's name.
    static let name = "carolContactRequestToBob"
    /// The run's clock, after the main run's last frame.
    static let start: Int64 = EmittedRatchetFrames.start + 20_000
    /// Carol's draws for the intro, unused by every other run in the file.
    static let keyPairSeeds = [198, 199]
    static let ivSeeds: [Int] = []
    /// What Carol presents in the intro: an ordinary edited profile, since Android's applier ignores a version of 0. The
    /// start's republish moves its version to the run's clock.
    static let own = OwnProfile(name: "Carol", status: "hi", version: 1700)

    /// Carol's intro to Bob, made by her engine at `wall`: ``start`` for the file, and anything else for a stale copy.
    static func make(carol: IdentityKeys, bob: IdentityKeys, wall: Int64 = start) throws -> Written {
        let draws = FixedDraws(plan: ["keyPair": keyPairSeeds, "iv": ivSeeds])
        let fixture = try EmittedRatchetFrames.engine(of: carol, draws: draws, wall: wall, own: own)
        let bobSide = try EmittedRatchetReplay.bob(bob)
        fixture.deliver(try bobSide.android.profile(publishedAt: wall, name: "Bob"), from: bobSide.android)
        let links = try #require(ContactCard.encode(bob, name: "Bob", issuedAt: wall))
        let card = try #require(ContactCard.parse(links.url).card)
        RatchetVectorReplay.move(fixture, to: wall + 1000)
        fixture.transport.clear()
        #expect(fixture.engine.addContact(card, from: .link, unblock: false) == .added(bob.nodeId))
        let sent = EngineFixture.once(fixture.transport.written(.chat)).filter { $0.envelope.recipientId == bob.nodeId.string }
        #expect(sent.count == 1, "one intro")
        #expect(draws.spent, "Carol's engine took every draw the intro lists")
        return try #require(sent.first)
    }
}
