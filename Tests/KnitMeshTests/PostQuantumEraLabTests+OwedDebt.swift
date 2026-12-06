import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The debt of a classical remnant's owed reset on engines of this port (the `pqxdh` contract, §8): it settles by the clock
/// rule alone, so the root moving to the peer's own older v4 reset keeps it (revision 33, withdrawing revision 32's root
/// tag); and a re-raise goes at once, keeping its declines, so the back-off resumes after it from the count reached
/// (revision 32).
extension PostQuantumEraLabTests {
    /// The debt survives the root moving to the peer's own older v4 reset, delivered late (revision 33). Bob seals a v4
    /// reset that custody holds back, then wipes, keeping his keychain, and resets classically; its opener is lost, and
    /// its follow-up makes our reset owed while our floor is shut. His older v4 reset then lands and alice adopts it, a
    /// root bob no longer holds. The clock rule keeps the debt, since his classical init is newer, and once the floor
    /// opens our v4 reset goes and the pair converges on one post-quantum root.
    @Test func thePeersOlderV4ResetLandingLateKeepsTheDebt() throws {
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: bobKeys, seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1)
        try send(lab, 1, 0, "bob's v4 opener")
        try send(lab, 0, 1, "alice answers")
        lab[0].clock.advance(7 * Self.hour)
        lab[1].clock.advance(7 * Self.hour)
        // Bob's v4 reset, held back by custody.
        let before = Set(lab[1].transport.written(.chat).map(\.envelope.id))
        lab.hold(from: 1, to: 0)
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's v4 reset goes")
            return
        }
        lab.carry()
        let late = try #require(lab[1].transport.written(.chat).first { !before.contains($0.envelope.id) })
        let (opener, followUp) = try wipeAndResetClassically(lab, keychain: bobKeys)
        // Our floor shut, so the reset the follow-up raises stays owed.
        lab[0].engine.ratchet.lastUnreadableResetAt[bob.nodeId] = lab[0].clock.wallMilliseconds()
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.id != opener } else { true } }
        }
        #expect(lab[0].engine.postQuantumState.remnantResets.owedPeers == [bob.nodeId], "owed")
        // Bob's older v4 reset lands late, and alice adopts it.
        let rootBefore = lab[0].engine.ratchet.session(of: bob.nodeId)?.root
        lab[0].deliver(TestFrame(wire: late.wire, envelope: late.envelope), from: bob)
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.root != rootBefore, "the root moved to bob's older reset")
        #expect(lab[0].engine.postQuantumState.remnantResets.owedPeers == [bob.nodeId], "the debt is kept")
        // The floor opens, and the heal sends our reset.
        let resets = resetLines(lab, 0)
        lab[0].engine.ratchet.lastUnreadableResetAt[bob.nodeId] = 0
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == resets + 1 && lab[0].engine.postQuantumState.remnantResets.owedPeers.isEmpty)
        lab.release(from: 0, to: 1, order: Self.dropping([alice.nodeId.string]))
        lab.look(3)
        let ours = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let theirs = try #require(lab[1].engine.ratchet.session(of: alice.nodeId))
        #expect(ours.pq.postQuantum && ours.root == theirs.root && ours.confirmed && theirs.confirmed, "one post-quantum root")
        #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(followUp) }.count == 1)
    }

    /// Bob wipes a minute later, keeping `keychain`, holds alice's profile again by hand, and resets classically from no
    /// session; the opener stays out of custody, and a follow-up waits for alice behind the held link. Answers both ids.
    private func wipeAndResetClassically(_ lab: EngineLab, keychain bobKeys: KeptSecretStore) throws -> (opener: String, followUp: String) {
        // Bob wipes, his keychain kept, a minute later.
        lab[1].clock.advance(Self.minute)
        let wall = lab[1].clock.wallMilliseconds()
        lab.replace(1, with: try engine(bob, keychain: bobKeys, wall: wall, seed: 26))
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        lab.release(from: 0, to: 1) { _ in [] }
        lab[1].deliver(try lab[0].ownProfileFrame(), from: alice)
        lab.hold(from: 0, to: 1)
        let wiped = Set(lab[1].transport.written(.chat).map(\.envelope.id))
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's classical reset from no session goes")
            throw RatchetSessionSide.Unexpected()
        }
        lab.carry()
        let opener = try #require(lab[1].transport.written(.chat).first { !wiped.contains($0.envelope.id) }).envelope.id
        lab[1].stores.custody.remove(opener)
        let followUp = try send(lab, 1, 0, "after the wipe")
        return (opener, followUp)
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
