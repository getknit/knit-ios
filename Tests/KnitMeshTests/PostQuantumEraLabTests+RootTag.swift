import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Revision 32's two rules for the reset a classical remnant makes owed, on engines of this port (the `pqxdh` contract, §8):
/// an entry is judged under the root it was owed against, and a retry under another root settles it whatever the clocks
/// say; and a re-raise goes at once, keeping its declines, so the back-off resumes after it from the count reached.
extension PostQuantumEraLabTests {
    /// We are the responder of bob's post-quantum root, and bob's clock runs an hour ahead. An entry is owed; then we reset
    /// by another path, on demand, and bob takes it. Once our floor opens, the retry settles with nothing sent: the root it
    /// was judged under is gone, though bob's stamp, an hour ahead, would still pass the gate against the new root.
    @Test func aRetryUnderAnotherRootSettlesWhateverTheClocksSay() throws {
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1)
        lab[1].clock.advance(Self.hour)
        try send(lab, 1, 0, "bob's v4 opener")
        try send(lab, 0, 1, "alice answers")
        let held = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(!held.weAreInitiator && held.confirmed && held.pq.postQuantum, "alice responds to bob's root")
        let monotonic = lab[0].clock.monotonicMilliseconds()
        let owed = OwedRemnantReset(
            frameId: frameIdOf("remnant"),
            sentAt: lab[1].clock.wallMilliseconds(),
            initAt: lab[1].clock.wallMilliseconds() + Self.minute,
            rootTag: RatchetCrypto.rootTag(held.root),
            owedAt: monotonic,
            declines: 1,
            retryAt: monotonic + 2 * Self.hour
        )
        lab[0].engine.postQuantumState.remnantResets.owe(bob.nodeId, owed)
        // Our reset's init must be newer than bob's stamp for him to take it: our clock just passes his.
        lab[0].clock.advance(Self.hour + 1000)
        guard case .sent = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's own reset goes")
            return
        }
        lab.carry()
        try send(lab, 1, 0, "on alice's new root")
        let moved = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(moved.weAreInitiator && moved.confirmed && moved.root != held.root, "the root moved, and bob is on it")
        #expect(MeshEngine.remnantPostdates(moved, initAt: owed.initAt), "the clocks alone would still call for it")
        let resets = resetLines(lab, 0)
        lab[0].clock.advance(RatchetResetPolicy.resetMilliseconds + 1)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets && lab[0].engine.postQuantumState.remnantResets.owedPeers.isEmpty)
    }

    /// A re-raise while a back-off is pending goes at once (revision 32); bob adopted our init under a minute ago, so qerd
    /// declines it, and its declines carry over: the next retry waits per the count reached, eight minutes, not one.
    @Test func aReRaiseGoesAtOnceAndItsBackOffResumesFromTheKeptCount() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: true, bobAccepts: true)
        let withoutAlicesKeys = Self.dropping([alice.nodeId.string])
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        let opener = try #require(lab[1].engine.sendDirectMessage("bob's classical opener", to: alice.nodeId)).id
        lab.carry()
        let original = try #require(lab[1].transport.written(.chat).first { $0.envelope.id == opener })
        lab[1].stores.custody.remove(opener)
        lab[0].clock.advance(4 * Self.minute)
        try send(lab, 0, 1, "alice's v4 init")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.id != opener } else { true } }
        }
        let held = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(held.confirmed && held.weAreInitiator && held.pq.postQuantum)
        let monotonic = lab[0].clock.monotonicMilliseconds()
        let backingOff = OwedRemnantReset(
            frameId: frameIdOf("earlier"),
            sentAt: lab[0].clock.wallMilliseconds(),
            initAt: lab[0].clock.wallMilliseconds(),
            rootTag: RatchetCrypto.rootTag(held.root),
            owedAt: monotonic,
            declines: 3,
            retryAt: monotonic + Self.hour
        )
        lab[0].engine.postQuantumState.remnantResets.owe(bob.nodeId, backingOff)
        lab[1].stores.custody.remove(opener)
        lab[0].deliver(TestFrame(wire: original.wire, envelope: original.envelope), from: bob)
        lab.carry()
        let declined = "no post-quantum reset to \(bob.nodeId): the peer adopted our init"
        #expect(lab[0].log.all.contains { $0.contains(declined) }, "tried at once")
        let owed = try #require(lab[0].engine.postQuantumState.remnantResets.owed(bob.nodeId))
        #expect(owed.declines == 4 && owed.retryAt == monotonic + RemnantResets.declineRetryAt(0, declines: 4))
        #expect(owed.frameId == original.envelope.id, "the newest remnant takes the entry over")
        lab[0].clock.advance(2 * Self.minute)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == 0, "inside the kept back-off")
        lab[0].clock.advance(7 * Self.minute)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == 1, "past it, the reset goes")
    }
}
