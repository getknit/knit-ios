import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Resets and the relay (ADR 2026-11.adrq, P4a and P9b), over ``SpoolLab``: the peer's reset reaches us through the old
/// scope and is adopted, and our own, while it waits for its answer, keeps the scope of the root it replaced, the one the
/// peer still reads, and rides it, while the new root's scope takes the answer (knit-next ADR 2026-10.j67x rule 1). Each
/// case keeps the radios apart from the reset on, and judges the pair on what the relay alone carried.
///
/// knit-next's `ResetOverRelayLabTest` (`mesh/lab/ResetOverRelayLabTest.kt` at `989abec66`) has seven cases:
/// - `aResetToAPeerOnlyTheRelayReachesCrossesItAndThePairCarriesOnUnderTheNewSession` (`:63`), and
/// - `aSecondResetPastTheFloorWithTheFirstUnansweredStillCrossesTheRelay` (`:118`), here under their names;
/// - `aMutualResetWhoseWinnerHearsTheAnswerFirstEndsOnTheWinnersRoot` (`:165-167`) is `@Ignore`d in Kotlin under
///   knit/knit-next#184, the engine's half of a winner adopting the loser's stale flagged reset, and is not ported: it
///   needs a hold on one scope's `sub` that ``FakeSpool`` lacks, and the relay's half of it is
///   `ScopeFramesTests.aResetOfOursThatIsNoLongerPendingIsPushedIntoNoDmScope`;
/// - `theReplacedErasOwnInitReplayedByTheRelayIsNoRaceAgainstOurReset` (`:285`), here under its name, over a cold launch;
/// - `theReplacedErasInitSealedSinceOurResetStillRacesAndThePairMeetsOnOneRoot` (`:355`) and
///   `aResetBobsFloorRefusedIsReOpenedWhenTheFloorEndsAndItsDmLands` (`:411`) are radio cases, covered by
///   `RatchetSessionsResetTests` and `MeshEngineFlooredResetTests`;
/// - `aFollowUpAheadOfItsResetOpensAfterItsSignatureHasMetTheGuardFourTimes` (`:484`) is the reopen guard's, ADR
///   2026-11.em74's.
@Suite struct SpoolResetLabTests {
    /// The ids of Alice's frames the spool holds in `scope`.
    private func alices(_ lab: SpoolLab, _ scope: SpoolScope) -> Set<String> {
        Set(lab.opened(scope).map(\.envelope).filter { $0.senderId == SpoolEngineLabTests.alice.nodeId.string }.map(\.id))
    }

    @Test func aPeersResetOverTheRelayIsAdoptedAndThePairCarriesOn() throws {
        let lab = try SpoolEngineLabTests.greeted()
        SpoolEngineLabTests.online(lab, [1])
        let old = try #require(lab.scopes(1).first)
        // Alice, offline, writes once under the old root, then resets; a test injector pushes both into the old scope as
        // Android does, the reset first.
        let oldEra = try SpoolEngineLabTests.send(lab, 0, 1, "from the old era")
        lab.advance(SpoolEngineLabTests.minute)
        let before = Set(lab[0].stores.custody.liveIds(now: lab[0].clock.wallMilliseconds()))
        guard case .sent = lab[0].engine.sendRatchetReset(to: SpoolEngineLabTests.bob.nodeId) else {
            Issue.record("alice's reset went out")
            return
        }
        lab.pump()
        #expect(
            lab.scopes(0).contains { $0.retiring && $0.id == old.id } && lab.scopes(0).count == 2,
            "alice's own reset moved the pair to the reset's two scopes in its turn (j67x's rule 1)")
        let resetId = try #require(lab[0].stores.custody.liveIds(now: lab[0].clock.wallMilliseconds()).first { !before.contains($0) })
        var injector = RawMember(lab.spool, scope: old.id)
        for id in [resetId, oldEra] {
            let carried = try #require(lab[0].stores.custody.frame(id, now: lab[0].clock.wallMilliseconds()))
            injector.push(try #require(ScopeFrames.seal(carried, into: old)))
        }
        lab.pump()
        let scopes = lab.scopes(1)
        #expect(scopes.count == 2 && scopes.last?.id == old.id && scopes.last?.retiring == true, "the old scope retires in the same turn")
        let live = try #require(scopes.first { !$0.retiring })
        #expect(live.id != old.id, "the new root's scope is live")
        lab.run(6)
        #expect(!lab.spool.liveIds(live.id).isEmpty, "bob's answer lands under the new scope")
        #expect(lab[1].stores.messages.message(oldEra) != nil, "the old era's DM opens under the drained root")
        #expect(lab[1].engine.ratchet.floors(for: SpoolEngineLabTests.alice.nodeId).undecryptableIds == 0, "no era evidence")
        #expect(lab[1].engine.dropped[.ratchetAeadFail] == nil)

        // The answer reaches Alice by radio; then text goes both ways over the relay alone.
        lab.radio.link(0, 1)
        lab.radio.unlink(0, 1)
        #expect(lab.radio.sessionsAgree(0, 1))
        lab.connect(0)
        lab.run(6)
        let toBob = try SpoolEngineLabTests.send(lab, 0, 1, "after the reset")
        let toAlice = try SpoolEngineLabTests.send(lab, 1, 0, "heard")
        lab.run(12)
        #expect(lab[1].stores.messages.message(toBob) != nil && lab[0].stores.messages.message(toAlice) != nil, "both ways")

        // The retiring scope leaves once its drain ends.
        lab.advance(48 * 60 * SpoolEngineLabTests.minute + SpoolEngineLabTests.minute)
        #expect(!lab.scopes(1).contains { $0.id == old.id }, "the drain's end took the retiring scope")
    }
    /// Case 1 (`:63`): Bob's reset to Alice, whom the relay alone reaches. His table keeps the scope of the root it
    /// replaced, retiring and carrying the reset, beside the new root's; the reset rides the old scope Alice reads, she
    /// adopts it and answers under the new root, and Bob pulls the answer out of the new scope and confirms. The radio
    /// stays apart throughout.
    @Test func aResetToAPeerOnlyTheRelayReachesCrossesItAndThePairCarriesOnUnderTheNewSession() throws {
        let lab = try SpoolEngineLabTests.greeted()
        SpoolEngineLabTests.online(lab, [0, 1])
        let old = try #require(lab.scopes(1).first)
        let oldRoot = try #require(lab[1].ratchetRecords(of: lab[0].me).session).root
        let before = Set(lab[1].stores.custody.liveIds(now: lab[1].clock.wallMilliseconds()))
        guard case .sent = lab[1].engine.sendRatchetReset(to: SpoolEngineLabTests.alice.nodeId) else {
            Issue.record("bob's reset went out")
            return
        }
        lab.pump()
        let resetId = try #require(lab[1].stores.custody.liveIds(now: lab[1].clock.wallMilliseconds()).first { !before.contains($0) })
        let reset = try #require(lab[1].stores.custody.frame(resetId, now: lab[1].clock.wallMilliseconds()))
        let resetBlob = try #require(ScopeFrames.seal(reset, into: old)).id
        let newRoot = try #require(lab[1].ratchetRecords(of: lab[0].me).session).root
        #expect(newRoot != oldRoot, "a fresh root")
        let pending = lab.scopes(1)
        #expect(pending.count == 2 && pending.allSatisfy { $0.resetInit != nil }, "both of the pair's scopes carry the reset")
        #expect(pending.last?.id == old.id && pending.last?.retiring == true, "the old scope retires, beside the new one")
        let fresh = try #require(pending.first { !$0.retiring })
        let earlier = alices(lab, old)

        lab.run(12)
        #expect(lab.spool.liveIds(old.id).contains(resetBlob), "the reset rode the scope alice reads")
        #expect(lab[0].ratchetRecords(of: lab[1].me).session?.root == newRoot, "alice adopted it over the relay")
        // Alice's frames since the reset ride the new scope alone, and Bob holds what it served him.
        let answers = alices(lab, fresh).subtracting(earlier)
        #expect(!answers.isEmpty, "her answer went to the new scope")
        #expect(alices(lab, old) == earlier, "and nothing of hers since went to the old one")
        #expect(answers.allSatisfy { lab[1].stores.custody.contains($0) }, "bob took it from the new scope")
        #expect(lab.radio.sessionsAgree(0, 1), "one root, confirmed on both sides")
        #expect(lab.scopes(1).allSatisfy { $0.resetInit == nil }, "the answer cleared the reset off both scopes")
        #expect(lab.scopes(0).first { !$0.retiring }?.id == lab.scopes(1).first { !$0.retiring }?.id, "both on one live scope")

        let toAlice = try SpoolEngineLabTests.send(lab, 1, 0, "after the reset")
        let toBob = try SpoolEngineLabTests.send(lab, 0, 1, "heard it")
        lab.run(12)
        #expect(lab[0].stores.messages.message(toAlice) != nil && lab[1].stores.messages.message(toBob) != nil, "both ways")
        #expect(lab.radio.sessionsAgree(0, 1))
    }

    /// Case 2 (`:118`): a second reset past the one-minute floor over our own, the first never having left Bob, who was off
    /// the relay. The second keeps the root the first replaced in its drain, the one Alice is on, so it rides the scope she
    /// still pulls, and only it does: the first is a reset of ours no longer pending, pushed nowhere.
    @Test func aSecondResetPastTheFloorWithTheFirstUnansweredStillCrossesTheRelay() throws {
        let lab = try SpoolEngineLabTests.greeted()
        SpoolEngineLabTests.online(lab, [0, 1])
        let old = try #require(lab.scopes(1).first)
        lab.disconnect(1)
        let wall = { lab[1].clock.wallMilliseconds() }
        var held = Set(lab[1].stores.custody.liveIds(now: wall()))
        guard case .sent = lab[1].engine.sendRatchetReset(to: SpoolEngineLabTests.alice.nodeId) else {
            Issue.record("the first reset went out")
            return
        }
        lab.pump()
        let firstId = try #require(lab[1].stores.custody.liveIds(now: wall()).first { !held.contains($0) })
        let firstRoot = try #require(lab[1].ratchetRecords(of: lab[0].me).session).root
        lab.advance(RatchetResetPolicy.resetReplacementMilliseconds)
        held = Set(lab[1].stores.custody.liveIds(now: wall()))
        guard case .sent = lab[1].engine.sendRatchetReset(to: SpoolEngineLabTests.alice.nodeId) else {
            Issue.record("the second reset went out")
            return
        }
        lab.pump()
        let secondId = try #require(lab[1].stores.custody.liveIds(now: wall()).first { !held.contains($0) })
        let newRoot = try #require(lab[1].ratchetRecords(of: lab[0].me).session).root
        #expect(newRoot != firstRoot, "the second re-rooted")
        #expect(lab.scopes(1).last?.id == old.id && lab.scopes(1).last?.retiring == true, "the drain keeps the root alice is on")

        lab.connect(1)
        lab.run(12)
        let first = try #require(lab[1].stores.custody.frame(firstId, now: wall()))
        let second = try #require(lab[1].stores.custody.frame(secondId, now: wall()))
        #expect(lab.spool.liveIds(old.id).contains(try #require(ScopeFrames.seal(second, into: old)).id), "the second rode it")
        #expect(!lab.spool.liveIds(old.id).contains(try #require(ScopeFrames.seal(first, into: old)).id), "the first went nowhere")
        let fresh = try #require(lab.scopes(1).first { !$0.retiring })
        #expect(!lab.spool.liveIds(fresh.id).contains(try #require(ScopeFrames.seal(first, into: fresh)).id))
        #expect(lab[0].ratchetRecords(of: lab[1].me).session?.root == newRoot, "alice adopted the second over the relay")
        #expect(lab.radio.sessionsAgree(0, 1), "bob confirmed on her answer over the relay")

        let toAlice = try SpoolEngineLabTests.send(lab, 1, 0, "after both resets")
        let toBob = try SpoolEngineLabTests.send(lab, 0, 1, "heard it")
        lab.run(12)
        #expect(lab[0].stores.messages.message(toAlice) != nil && lab[1].stores.messages.message(toBob) != nil, "both ways")
    }

    /// Case 4 (`:285`): the init that minted the root our reset replaced, re-pulled while the reset waits, is no race. The
    /// smaller id made that root by its own reset, so its reset frame, init attached, sits in that root's scope for the
    /// spool's 48 h. A day on it has left both custodies, and the larger id relaunches, so nothing remembers it was pulled.
    /// That phone resets with the relay off, comes back, and pulls the old frame out of the scope its reset now rides
    /// (rule 2: a frame that predates our session is read, not raced). Pass: both on the resetter's root.
    @Test func theReplacedErasOwnInitReplayedByTheRelayIsNoRaceAgainstOurReset() throws {
        let stores = [MeshStores.inMemory(), MeshStores.inMemory()]
        let peers = [SpoolEngineLabTests.alice, SpoolEngineLabTests.bob]
        let keychains = peers.map { KeptSecretStore($0.keys.storedForm) }
        let lab = try SpoolEngineLabTests.greeted(
            aliceStores: stores[0], bobStores: stores[1], aliceKeychain: keychains[0], bobKeychain: keychains[1])
        let (small, large) = peers[0].nodeId < peers[1].nodeId ? (0, 1) : (1, 0)
        SpoolEngineLabTests.online(lab, [0, 1])
        let firstScope = try #require(lab.scopes(large).first)
        guard case .sent = lab[small].engine.sendRatchetReset(to: peers[large].nodeId) else {
            Issue.record("the smaller id's reset went out")
            return
        }
        lab.run(12)
        let oldRoot = try #require(lab[small].ratchetRecords(of: lab[large].me).session).root
        #expect(lab.radio.sessionsAgree(0, 1), "the old root settled on both over the relay")
        let oldScope = try #require(lab.scopes(large).first { !$0.retiring })
        #expect(oldScope.id != firstScope.id)

        // A day on: the old root's opening frames are out of both custodies, still at the spool.
        lab.advance(CustodyLimits().ttlMilliseconds + 60 * SpoolEngineLabTests.minute)
        lab.disconnect(large)
        let wall = lab[large].clock.wallMilliseconds()
        let relaunched = try EngineFixture.ratcheting(peers[large], stores: stores[large], keychain: keychains[large], wall: wall, seed: 21)
        lab.replace(large, with: relaunched)
        guard case .sent = lab[large].engine.sendRatchetReset(to: peers[small].nodeId) else {
            Issue.record("the larger id's reset went out")
            return
        }
        lab.pump()
        let newRoot = try #require(lab[large].ratchetRecords(of: lab[small].me).session).root
        #expect(newRoot != oldRoot)
        #expect(lab.scopes(large).contains { $0.id == oldScope.id && $0.retiring && $0.resetInit != nil }, "the reset rides the old scope")
        let oldEra = Set(lab.spool.liveIds(oldScope.id))
        lab.forgetSent(large)
        lab.connect(large)
        lab.run(12)
        let rePulled = lab.sent[large].contains { record in
            guard case .pull(let pull) = record else {
                return false
            }
            return pull.scope == oldScope.id.bytes && pull.blobIds.contains { SpoolID($0).map(oldEra.contains) == true }
        }
        #expect(rePulled, "the resetter re-pulled the old root's frames")
        #expect(lab[small].ratchetRecords(of: lab[large].me).session?.root == newRoot, "the smaller id adopted the reset")
        #expect(lab[large].ratchetRecords(of: lab[small].me).session?.root == newRoot, "the resetter stayed on its own root")
        #expect(lab.radio.sessionsAgree(0, 1), "and confirmed on it")

        let toSmall = try SpoolEngineLabTests.send(lab, large, small, "after the reset")
        let toLarge = try SpoolEngineLabTests.send(lab, small, large, "heard it")
        lab.run(12)
        #expect(lab[small].stores.messages.message(toSmall) != nil && lab[large].stores.messages.message(toLarge) != nil, "both ways")
        #expect(lab[large].ratchetRecords(of: lab[small].me).session?.root == newRoot, "still on the resetter's root")
    }

    /// Case 1 through a proof-of-work spool whose `maxScopes` is one short of Bob's table (blobs' shape 5): the reset's
    /// new scope is new to the spool, which refuses its first `sub`, and while its stamp is mined it holds its room, so
    /// Carol's scope, ranked last, never takes it. Bob reaches the relay only after his reset, and on that one connection
    /// the reset rides the old scope, Alice answers in the new one, and he pulls it. The radio stays apart throughout.
    @Test func aResetCrossesAProofOfWorkSpoolAtItsScopeCapOnOneConnection() throws {
        let limits = SpoolLimits(maxBlob: 65_536, maxRecord: 66_048, maxScopes: 2, maxPull: 64, maxFramesCap: 400, maxTtlMs: 604_800_000)
        let spool = FakeSpool(limits: limits, powBits: 4, now: EngineFixture.start)
        let lab = try SpoolEngineLabTests.greeted(withCarol: true, spool: spool)
        lab.radio.link(1, 2)
        try SpoolEngineLabTests.send(lab, 1, 2, "hello carol")
        try SpoolEngineLabTests.send(lab, 2, 1, "hi bob")
        lab.advance(SpoolEngineLabTests.minute)
        try SpoolEngineLabTests.send(lab, 1, 2, "again")
        try SpoolEngineLabTests.send(lab, 2, 1, "and again")
        lab.advance(SpoolEngineLabTests.minute)
        lab.radio.unlink(1, 2)
        // Alice is Bob's most recent peer, so her pair ranks first and Carol's scope last.
        lab.radio.link(0, 1)
        try SpoolEngineLabTests.send(lab, 1, 0, "latest")
        lab.radio.unlink(0, 1)
        SpoolEngineLabTests.online(lab, [0])
        let old = try #require(lab.scopes(0).first)
        let carol = try #require(lab.scopes(1).first { $0.peer == SpoolEngineLabTests.carol.nodeId })
        // Carol never dials the relay; the spool holds her scope, so its `sub` would need no stamp.
        spool.scopes[carol.id] = FakeSpool.Scope(bounds: ScopeFrames.bounds)

        let before = Set(lab[1].stores.custody.liveIds(now: lab[1].clock.wallMilliseconds()))
        guard case .sent = lab[1].engine.sendRatchetReset(to: SpoolEngineLabTests.alice.nodeId) else {
            Issue.record("bob's reset went out")
            return
        }
        lab.pump()
        let wall = lab[1].clock.wallMilliseconds()
        let resetId = try #require(lab[1].stores.custody.liveIds(now: wall).first { !before.contains($0) })
        let reset = try #require(lab[1].stores.custody.frame(resetId, now: wall))
        let resetBlob = try #require(ScopeFrames.seal(reset, into: old)).id
        #expect(lab.scopes(1).count == 3 && lab.scopes(1).last?.id == carol.id, "the pair first, Carol's scope last")
        let fresh = try #require(lab.scopes(1).first { $0.peer == SpoolEngineLabTests.alice.nodeId && !$0.retiring })

        lab.holdsRuns = true
        lab.connect(1)
        let token = lab.tokens[1]
        for _ in 0..<6 {
            lab.run(2)
            // Every search held so far ends now, each node's in turn.
            while lab.endRun(1) != nil || lab.endRun(0) != nil {
                lab.pump()
            }
        }
        lab.run(12)
        #expect(lab.tokens[1] == token && token != nil, "one connection")
        #expect(lab.spool.liveIds(old.id).contains(resetBlob), "the reset rode the scope alice reads")
        #expect(lab.radio.sessionsAgree(0, 1), "one root, confirmed on both sides")
        let answers = alices(lab, fresh)
        #expect(!answers.isEmpty && answers.allSatisfy { lab[1].stores.custody.contains($0) }, "bob took her answer from the new scope")
        #expect(lab.operations(1, on: carol.id) == 0, "Carol's scope never took the room")
    }
}
