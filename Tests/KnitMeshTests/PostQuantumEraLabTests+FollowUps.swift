import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A refused classical reset's follow-ups on engines of this port (the `pqxdh` contract, §8, revisions 22 and 25, F4): read
/// read-only after our own v4 reset, counting nothing past the opener, and drawing one ask when the opener never came. And
/// F1 against a peer that has locked us (§9, revision 22): our classical reset keeps the epoch the peer's ✓✓ is sealed
/// against, so it still opens.
extension PostQuantumEraLabTests {
    /// The resets alice's classical remnant reads made owed (revision 28).
    private func owed(_ lab: EngineLab) -> Int {
        lab[0].log.all.filter { $0.contains("a post-quantum reset: we read a classical remnant of theirs") }.count
    }

    /// Alice has locked bob, who is not ready toward her; bob's classical reset is refused and alice's v4 reset goes, held
    /// short of bob.
    func refusedReset() throws -> EngineLab {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: false, bobAccepts: true)
        try send(lab, 1, 0, "hello, stranger")
        try send(lab, 0, 1, "hi")
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].clock.advance(2 * Self.minute)
        lab.hold(from: 0, to: 1)
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's classical reset goes")
            throw RatchetSessionSide.Unexpected()
        }
        lab.carry()
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1 && resetLines(lab, 0) == 1, "refused, and reset once")
        return lab
    }

    /// The commonest order: the flagged opener refused, our v4 reset out, then bob's unflagged follow-up meets our own pending
    /// init in the race branch. It is read, and nothing more is counted, reset or asked.
    @Test func aFollowUpAfterOurOwnV4ResetIsReadAndCountsNothingMore() throws {
        let lab = try refusedReset()
        let followUp = try send(lab, 1, 0, "a follow-up on the refused reset")
        #expect(lab.thread(0, with: 1).contains { $0.hasPrefix(followUp) }, "read")
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1, "the opener alone")
        #expect(resetLines(lab, 0) == 1 && owed(lab) == 0, "our own reset is unconfirmed: none owed on top")
        // A copy of it again, past the router's window: nothing more is counted or sent.
        let frame = try #require(lab[1].transport.written(.chat).first { $0.envelope.id == followUp })
        lab[0].clock.advance(11 * Self.minute)
        lab[0].deliver(TestFrame(wire: frame.wire, envelope: frame.envelope), from: bob)
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 1 && resetLines(lab, 0) == 1)
        #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(followUp) }.count == 1, "delivered once")
    }

    /// A post-quantum pair, and then a classical reset of bob's whose flagged opener never reaches alice: its follow-ups are
    /// read, and the first makes alice's own v4 reset owed, uncounted, never again for the second (revision 28).
    @Test func aFollowUpWhoseOpenerNeverCameMakesOneResetOwed() throws {
        let lab = try refusedReset()
        // Bob never gets alice's pqkeys, so his next reset is classical again.
        let withoutAlicesKeys = Self.dropping([alice.nodeId.string])
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        try send(lab, 1, 0, "on alice's root")
        try send(lab, 0, 1, "confirmed")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
        #expect(lab[1].postQuantum(of: alice)?.kem == nil, "bob is not ready toward alice")
        let refused = lab[0].engine.postQuantumCounts.pqDowngradeRefused
        let resets = resetLines(lab, 0)
        lab[0].clock.advance(7 * Self.hour)
        lab[1].clock.advance(7 * Self.hour)
        lab.hold(from: 1, to: 0)
        let before = Set(lab[1].transport.written(.chat).map(\.envelope.id))
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's second classical reset goes")
            return
        }
        lab.carry()
        let opener = try #require(lab[1].transport.written(.chat).first { !before.contains($0.envelope.id) }).envelope.id
        // The opener never reaches alice, by any road: out of bob's custody, so no look serves it.
        lab[1].stores.custody.remove(opener)
        let first = try send(lab, 1, 0, "first follow-up")
        let second = try send(lab, 1, 0, "second follow-up")
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.id != opener } else { true } }
        }
        lab.look(1)
        #expect(lab.thread(0, with: 1).contains { $0.hasPrefix(first) } && lab.thread(0, with: 1).contains { $0.hasPrefix(second) })
        #expect(owed(lab) == 1, "one owed reset, for the init's ephemeral and the peer's six hours")
        #expect(resetLines(lab, 0) == resets + 1, "and it went: our v4 reset")
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == refused, "a follow-up is no refusal")
    }

    /// F1 against a peer that has locked us: alice, not ready toward bob, resets classically; bob refuses it, and his ✓✓ for
    /// her DM, sealed on the old root against her epoch, still opens at her.
    @Test func aResetTowardALockedPeerKeepsTheEpochItsTickIsSealedAgainst() throws {
        let lab = try pair(aliceKeeps: false, bobKeeps: true, aliceAccepts: true, bobAccepts: false)
        try send(lab, 0, 1, "hello")
        try send(lab, 1, 0, "hi")
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.hold(from: 1, to: 0)
        let dm = try send(lab, 0, 1, "before the reset")
        lab[0].clock.advance(2 * Self.minute)
        guard case .sent(let reset, reRooted: true) = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's classical reset re-roots")
            return
        }
        #expect(reset.version != EncEnvelope.Version.pqInit && (reset.ratchet?.se ?? 0) > 1, "classical, numbered past")
        lab.carry()
        #expect(lab[1].engine.postQuantumCounts.pqDowngradeRefused >= 1, "bob refused it")
        lab.release(from: 1, to: 0)
        lab.look(2)
        #expect(lab[0].stores.messages.message(dm)?.delivered == true, "bob's ✓✓ opened")
        #expect((lab[0].engine.dropped[.ratchetAeadFail] ?? 0) == 0)
    }

    /// Bob's classical reset from no session, its opener lost, and its unflagged follow-ups, toward an alice who holds a
    /// post-quantum session with him and does not keep him.
    private func strangersFollowUps(_ lab: EngineLab) throws -> (first: String, second: String) {
        lab.hold(from: 1, to: 0)
        let before = Set(lab[1].transport.written(.chat).map(\.envelope.id))
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's classical reset goes")
            throw RatchetSessionSide.Unexpected()
        }
        lab.carry()
        let opener = try #require(lab[1].transport.written(.chat).first { !before.contains($0.envelope.id) }).envelope.id
        lab[1].stores.custody.remove(opener)
        let first = try send(lab, 1, 0, "first follow-up")
        let second = try send(lab, 1, 0, "second follow-up")
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.id != opener } else { true } }
        }
        lab.look(1)
        return (first, second)
    }

    /// Alice's chats to bob, by id.
    private func chatsToBob(_ lab: EngineLab) -> Set<String> {
        Set(lab[0].transport.written(.chat).filter { $0.envelope.recipientId == bob.nodeId.string }.map(\.envelope.id))
    }

    /// No ask, no count and nothing sealed toward a peer outside the keep set (the security review): a pinned stranger who
    /// reinstalled and resets toward alice's post-quantum session with it.
    @Test func aPinnedStrangersFollowUpDrawsNoAskNoCountAndNothingSealed() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: true, aliceAccepts: false, bobAccepts: true)
        try send(lab, 1, 0, "bob's v4 hello")
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true, "a post-quantum session, alice quiet")
        // Bob reinstalls: no session and no pin of alice's, so his reset is classical and he is locked toward nobody.
        let wall = lab[1].clock.wallMilliseconds()
        lab.replace(1, with: try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), wall: wall, seed: 22))
        lab.link(0, 1, holding: [(from: 0, to: 1)])
        lab.release(from: 0, to: 1, order: Self.dropping([alice.nodeId.string]))
        lab.hold(from: 0, to: 1)
        #expect(lab[1].postQuantum(of: alice)?.kem == nil)
        let refused = lab[0].engine.postQuantumCounts.pqDowngradeRefused
        let sealed = chatsToBob(lab)
        _ = try strangersFollowUps(lab)
        #expect(owed(lab) == 0 && lab[0].engine.postQuantumCounts.pqDowngradeRefused == refused)
        #expect(chatsToBob(lab) == sealed, "nothing sealed toward a stranger")
    }

    /// The same toward a peer alice accepted and then blocked: out of the keep set, so unlocked, and blocked besides.
    @Test func aBlockedPeersFollowUpDrawsNoAskNoCountAndNothingSealed() throws {
        let lab = try refusedReset()
        let withoutAlicesKeys = Self.dropping([alice.nodeId.string])
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        try send(lab, 1, 0, "on alice's root")
        try send(lab, 0, 1, "confirmed")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        lab[0].engine.block(bob.nodeId)
        lab[0].clock.advance(7 * Self.hour)
        lab[1].clock.advance(7 * Self.hour)
        let refused = lab[0].engine.postQuantumCounts.pqDowngradeRefused
        let sealed = chatsToBob(lab)
        _ = try strangersFollowUps(lab)
        #expect(owed(lab) == 0 && lab[0].engine.postQuantumCounts.pqDowngradeRefused == refused)
        #expect(chatsToBob(lab) == sealed, "nothing sealed toward a blocked peer")
    }

    /// A locked peer's late classical opener, read after our v4 init beat it by kind and his answers confirmed us (the race
    /// remnant, which makes the reset owed too, revisions 27 and 28). Stamped inside the skew window of our init, it makes one
    /// v4 reset owed, uncounted; outside it, none. His re-seal of the opener then meets our exists gate, and each DM lands once.
    @Test(arguments: [(behind: 4 * PostQuantumEraLabTests.minute, owed: 1), (behind: 6 * PostQuantumEraLabTests.minute, owed: 0)])
    func aLateOpenerAfterOurKindWinOwesAResetOnlyInsideTheSkewWindow(behind: Int64, owed expected: Int) throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: false, aliceAccepts: true, bobAccepts: true)
        let withoutAlicesKeys = Self.dropping([alice.nodeId.string])
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        let opener = try #require(lab[1].engine.sendDirectMessage("bob's classical opener", to: alice.nodeId)).id
        let tail = try #require(lab[1].engine.sendDirectMessage("on the same classical init", to: alice.nodeId)).id
        lab.carry()
        let original = try #require(lab[1].transport.written(.chat).first { $0.envelope.id == opener })
        let originalTail = try #require(lab[1].transport.written(.chat).first { $0.envelope.id == tail })
        lab[1].stores.custody.remove(opener)
        lab[1].stores.custody.remove(tail)
        lab[0].clock.advance(behind)
        try send(lab, 0, 1, "alice's v4 init")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        // Bob adopts alice's init by kind and answers; his re-seal of the opener and the original wait, so the answer
        // confirms alice first and the original arrives late.
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { ![opener, tail].contains(written.envelope.id) } else { true } }
        }
        let held = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(held.confirmed && held.weAreInitiator && held.pq.postQuantum, "alice's init won and is confirmed")
        lab[1].stores.custody.remove(opener)
        lab[1].stores.custody.remove(tail)
        lab[0].deliver(TestFrame(wire: original.wire, envelope: original.envelope), from: bob)
        // A second frame on the same init raises nothing more: once per ephemeral.
        lab[0].deliver(TestFrame(wire: originalTail.wire, envelope: originalTail.envelope), from: bob)
        lab.carry()
        #expect(owed(lab) == expected)
        // Bob adopted our init under a minute ago, so qerd declines the owed reset at once; it stays owed, and the heal
        // past the minute sends it.
        #expect(resetLines(lab, 0) == 0, "declined inside the peer's minute")
        lab[0].clock.advance(2 * Self.minute)
        lab[0].engine.heal()
        #expect(resetLines(lab, 0) == expected, "the owed reset went at the heal")
        #expect(lab[0].engine.postQuantumCounts.pqDowngradeRefused == 0)
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.look(2)
        #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(opener) }.count == 1, "the opener once, its re-seal gated")
        #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(tail) }.count == 1)
    }

    /// The test both sides owe (revision 28): bob wipes his state and can open nothing under the post-quantum root he shared
    /// with alice, who keeps him locked. His classical reset's opener never reaches her; its follow-ups are read and make her
    /// v4 reset owed, which bob adopts by the kind rule, and his reset arm re-seals his day under the post-quantum root. The
    /// pair recovers: one post-quantum root on both sides, each follow-up once, nothing dark past the floor.
    @Test func aWipedPeersClassicalResetRecoversThroughOurOwedReset() throws {
        let lab = try refusedReset()
        let withoutAlicesKeys = Self.dropping([alice.nodeId.string])
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.hold(from: 0, to: 1)
        try send(lab, 1, 0, "on alice's root")
        try send(lab, 0, 1, "confirmed")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true)
        lab[0].clock.advance(7 * Self.hour)
        lab[1].clock.advance(7 * Self.hour)
        // Bob wipes: a new engine on new stores, his identity kept; he holds no session, no pin and no root of alice's.
        let wall = lab[1].clock.wallMilliseconds()
        lab.replace(1, with: try engine(bob, keychain: KeptSecretStore(bob.keys.storedForm), wall: wall, seed: 23))
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        // Nothing alice held for him reaches him, her custody's old frames among them: only her profile, by hand.
        lab.release(from: 0, to: 1) { _ in [] }
        lab.hold(from: 0, to: 1)
        lab[1].deliver(try lab[0].ownProfileFrame(), from: alice)
        #expect(lab[1].engine.ratchet.session(of: alice.nodeId) == nil && lab[1].postQuantum(of: alice)?.kem == nil)
        let before = Set(lab[1].transport.written(.chat).map(\.envelope.id))
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's classical reset from no session goes")
            return
        }
        lab.carry()
        let opener = try #require(lab[1].transport.written(.chat).first { !before.contains($0.envelope.id) }).envelope.id
        lab[1].stores.custody.remove(opener)
        let first = try send(lab, 1, 0, "first after the wipe")
        let second = try send(lab, 1, 0, "second after the wipe")
        let refused = lab[0].engine.postQuantumCounts.pqDowngradeRefused
        let resets = resetLines(lab, 0)
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.id != opener } else { true } }
        }
        #expect(owed(lab) == 1 && lab[0].engine.postQuantumCounts.pqDowngradeRefused == refused, "owed, uncounted")
        #expect(resetLines(lab, 0) == resets + 1, "exactly one v4 reset of alice's")
        lab.release(from: 0, to: 1, order: withoutAlicesKeys)
        lab.look(3)
        let ours = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let theirs = try #require(lab[1].engine.ratchet.session(of: alice.nodeId))
        #expect(ours.pq.postQuantum && theirs.pq.postQuantum && ours.root == theirs.root, "one post-quantum root")
        #expect(ours.confirmed && theirs.confirmed)
        for id in [first, second] {
            #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(id) }.count == 1, "\(id) once")
        }
        // Nothing stays dark: each direction delivers at once.
        let out = try send(lab, 0, 1, "after the recovery")
        let back = try send(lab, 1, 0, "and back")
        #expect(lab.thread(1, with: 0).contains { $0.hasPrefix(out) } && lab.thread(0, with: 1).contains { $0.hasPrefix(back) })
    }

    /// Revision 30's case: bob started the post-quantum root and alice confirmed it; alice then loses her state and her pin
    /// of bob, and sends a lone classical reset with no follow-ups. Bob's confirmed init no longer shuts the gate, so his
    /// refusal sends his v4 reset, alice adopts it by the kind rule, and the pair confirms one post-quantum root.
    @Test func aLoneClassicalResetAfterAWipeIsAnsweredWithOurV4Reset() throws {
        let lab = try pair(aliceKeeps: true, bobKeeps: true, aliceAccepts: true, bobAccepts: true)
        try send(lab, 1, 0, "bob's v4 opener")
        try send(lab, 0, 1, "alice confirms")
        let held = try #require(lab[1].engine.ratchet.session(of: alice.nodeId))
        #expect(held.weAreInitiator && held.confirmed && held.pq.postQuantum, "bob's confirmed post-quantum init")
        lab[0].clock.advance(7 * Self.hour)
        lab[1].clock.advance(7 * Self.hour)
        // Alice wipes: new stores, her identity kept; she holds bob's profile again by hand, never his pqkeys.
        let wall = lab[0].clock.wallMilliseconds()
        lab.replace(0, with: try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), wall: wall, seed: 24))
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        lab.release(from: 1, to: 0) { _ in [] }
        lab[0].deliver(try lab[1].ownProfileFrame(), from: bob)
        lab.hold(from: 1, to: 0)
        let resets = resetLines(lab, 1)
        guard case .sent = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's lone classical reset goes")
            return
        }
        lab.release(from: 0, to: 1)
        #expect(lab[1].engine.postQuantumCounts.pqDowngradeRefused >= 1, "bob refused it")
        #expect(resetLines(lab, 1) == resets + 1, "and sent his v4 reset")
        lab.release(from: 1, to: 0, order: Self.dropping([bob.nodeId.string]))
        lab.look(3)
        let ours = try #require(lab[1].engine.ratchet.session(of: alice.nodeId))
        let theirs = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(ours.pq.postQuantum && theirs.pq.postQuantum && ours.root == theirs.root && ours.confirmed && theirs.confirmed)
    }

    /// While bob's own v4 init is still unconfirmed, a crossing classical reset draws nothing: alice adopts his init by the
    /// kind rule (revisions 11 and 30).
    @Test func aCrossingClassicalResetWhileOurInitIsUnconfirmedDrawsNothing() throws {
        let lab = try pair(aliceKeeps: false, bobKeeps: true, aliceAccepts: true, bobAccepts: true)
        lab.hold(from: 1, to: 0)
        lab.hold(from: 0, to: 1)
        _ = try #require(lab[1].engine.sendDirectMessage("bob's v4 init", to: alice.nodeId))
        lab.carry()
        #expect(lab[1].engine.ratchet.session(of: alice.nodeId)?.confirmed == false)
        guard case .sent = lab[0].engine.sendRatchetReset(to: bob.nodeId) else {
            Issue.record("alice's classical reset goes")
            return
        }
        lab.release(from: 0, to: 1)
        #expect(lab[1].engine.postQuantumCounts.pqDowngradeRefused >= 1, "refused")
        #expect(resetLines(lab, 1) == 0, "and answered with nothing")
    }

    /// Revision 31's case: alice is the responder of bob's post-quantum root, and bob's clock runs an hour ahead, so her
    /// `establishedAt` is his stamp an hour past hers. Bob wipes soon after; his flagged opener is lost, and his follow-up's
    /// init, compared raw against that stamp, still reads as newer: exactly one v4 reset of alice's goes, and the pair
    /// confirms one post-quantum root.
    @Test func aWipedPeerWhoseClockRunsAheadStillDrawsOurReset() throws {
        // Bob's keychain outlives his wipe, as an iPhone's does: his KEM prekeys with it.
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let lab = EngineLab([
            try engine(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 11),
            try engine(bob, keychain: bobKeys, seed: 12),
        ])
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1)
        #expect(lab[0].postQuantum(of: bob)?.kem != nil && lab[1].postQuantum(of: alice)?.kem != nil)
        // Bob's clock jumps an hour ahead once the pins are in: a pqkeys version that far ahead is never pinned (§4).
        lab[1].clock.advance(Self.hour)
        try send(lab, 1, 0, "bob's v4 opener")
        try send(lab, 0, 1, "alice answers")
        let held = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(!held.weAreInitiator && held.confirmed && held.pq.postQuantum, "alice responds to bob's post-quantum root")
        lab[0].clock.advance(2 * Self.minute)
        lab[1].clock.advance(2 * Self.minute)
        let wall = lab[1].clock.wallMilliseconds()
        lab.replace(1, with: try engine(bob, keychain: bobKeys, wall: wall, seed: 25))
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        lab.release(from: 0, to: 1) { _ in [] }
        lab[1].deliver(try lab[0].ownProfileFrame(), from: alice)
        lab.hold(from: 0, to: 1)
        let before = Set(lab[1].transport.written(.chat).map(\.envelope.id))
        guard case .sent = lab[1].engine.sendRatchetReset(to: alice.nodeId) else {
            Issue.record("bob's classical reset from no session goes")
            return
        }
        lab.carry()
        let opener = try #require(lab[1].transport.written(.chat).first { !before.contains($0.envelope.id) }).envelope.id
        lab[1].stores.custody.remove(opener)
        let followUp = try send(lab, 1, 0, "after the wipe")
        let resets = resetLines(lab, 0)
        lab.release(from: 1, to: 0) { items in
            items.filter { if case .frame(let written) = $0 { written.envelope.id != opener } else { true } }
        }
        #expect(resetLines(lab, 0) == resets + 1, "exactly one v4 reset")
        lab.release(from: 0, to: 1, order: Self.dropping([alice.nodeId.string]))
        lab.look(3)
        let ours = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        let theirs = try #require(lab[1].engine.ratchet.session(of: alice.nodeId))
        #expect(ours.pq.postQuantum && ours.root == theirs.root && ours.confirmed && theirs.confirmed, "one post-quantum root")
        #expect(resetLines(lab, 0) == resets + 1, "and no second")
        #expect(lab.thread(0, with: 1).filter { $0.hasPrefix(followUp) }.count == 1)
    }
}
