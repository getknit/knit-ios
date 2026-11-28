import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// P8d: a cold launch over the same stores, within custody's day, meets our own DM on the relay after its ✓✓ (ADR
/// 2026-11.adrq). The relaunched heal lists the DM, a fresh router answers `.new`, and the door must not carry it back into
/// custody and bridge it onto the radios, where every carrier behind us that took the receipt refuses it, so each new link
/// serves it again until custody's day ends. Alice (0) sends Bob (1) a DM over the relay, Bob acknowledges it, and Alice
/// relaunches with Carol (2), who carries for others, on her radio.
@Suite struct SpoolOwnAckedColdLaunchTests {
    private typealias Lab = SpoolEngineLabTests

    /// What a relaunched Alice did with the DM: her router's bridges, her door's bridge spend, her radio writes of it
    /// through the heal's settling and then through two relinks of Carol, and whether her custody and Carol's hold it.
    private struct AfterLaunch: CustomStringConvertible {
        var spoolBridged = 0
        var bridgeSpent = 0
        var writes = 0
        var writesOnRelinks = 0
        var aliceHolds = false
        var carolHolds = false
        var description: String {
            "spoolBridged \(spoolBridged), bridged \(bridgeSpent), writes \(writes), on relinks \(writesOnRelinks), "
                + "alice holds \(aliceHolds), carol holds \(carolHolds)"
        }
    }

    /// Alice's DM to Bob over the relay, delivered and ticked ✓✓ there; Bob and Alice are apart on the radio.
    private func ackedOverTheRelay() throws -> (SpoolLab, String) {
        let lab = try Lab.greeted(withCarol: true)
        Lab.online(lab, [0, 1])
        let id = try Lab.send(lab, 0, 1, "acked before the launch")
        lab.run(12)
        #expect(lab[1].stores.messages.message(id)?.body == "acked before the launch", "bob has it over the relay")
        #expect(lab[0].stores.messages.message(id)?.delivered == true, "alice's row is ticked ✓✓")
        return (lab, id)
    }

    /// Alice's writes of `id` from her transport's `since`th entry on.
    private func writes(_ lab: SpoolLab, of id: String, since: Int) -> Int {
        lab[0].transport.written[since...].count { ExactKey($0.envelope.id) == ExactKey(id) }
    }

    /// Relaunches Alice over her stores a minute on, links Carol, reconnects the relay, and runs the heal until it settles;
    /// then half an hour on Carol's link, and two relinks of it. `atStop` runs as the old process stops, with nothing
    /// carried after it.
    private func relaunchAlice(_ lab: SpoolLab, _ id: String, atStop: (() -> Void)? = nil) throws -> AfterLaunch {
        lab.advance(Lab.minute)
        atStop?()
        let wall = lab[0].clock.wallMilliseconds()
        lab.replace(0, with: try EngineFixture.ratcheting(Lab.alice, stores: lab[0].stores, wall: wall, seed: 17))
        lab.radio.link(0, 2)
        lab.connect(0)
        lab.run(12)
        var after = AfterLaunch()
        after.spoolBridged = lab[0].engine.routerCounters.spoolBridged
        after.bridgeSpent = lab[0].engine.spoolInbound.counts.bridged
        after.writes = writes(lab, of: id, since: 0)
        let settled = lab[0].transport.written.count
        lab.run(30, every: Lab.minute)
        for _ in 0..<2 {
            lab.radio.unlink(0, 2)
            lab.advance(Lab.minute)
            lab.radio.link(0, 2)
            lab.run(6)
        }
        after.writesOnRelinks = writes(lab, of: id, since: settled)
        after.aliceHolds = lab[0].stores.custody.frame(id, now: lab[0].clock.wallMilliseconds()) != nil
        after.carolHolds = lab[2].stores.custody.frame(id, now: lab[2].clock.wallMilliseconds()) != nil
        return after
    }

    /// The common case, and the baseline: a ratcheting pair's ✓✓ is sealed, and a sealed receipt purges nothing (ADR
    /// 2026-09.p6nb, amended), so Alice's custody still holds the DM at the launch. The door finds it held and bridges
    /// nothing; custody's own exchange serves Carol one copy, which she carries, and a relink serves none. The heal never
    /// pulls a frame custody holds, so the door's rule is not reached.
    @Test func aSealedTickLeavesOurDMHeldAndTheColdLaunchBridgesNothing() throws {
        let (lab, id) = try ackedOverTheRelay()
        #expect(lab[0].stores.custody.frame(id, now: lab[0].clock.wallMilliseconds()) != nil, "a sealed ✓✓ purges nothing")
        let after = try relaunchAlice(lab, id)
        #expect(after.spoolBridged == 0 && after.bridgeSpent == 0, "nothing bridged: \(after)")
        #expect(after.writes == 1 && after.carolHolds, "custody serves carol one copy, and she keeps it: \(after)")
        #expect(after.writesOnRelinks == 0, "and serves no other: \(after)")
        #expect(after.aliceHolds, "held to its TTL: \(after)")
    }

    /// The suspicion: Bob's receipt is the cleartext fallback (his seal could not be made, `receiptsSealedFallback`), which
    /// purges the DM from every custody it reaches, Alice's included, before her cold launch. Inside one process the
    /// tombstone refuses the relay's copy. Before P8d nothing in memory remembered the purge after the launch: the door
    /// carried the DM back into Alice's custody and bridged it, and Carol, who took Bob's receipt from Alice's custody,
    /// refused every copy, so each new link served it again (`spoolBridged 1, bridged 1, writes 2, on relinks 3, alice
    /// holds true`). Bob's receipt outlives the launch in Alice's custody, and the start seeds the memo from it
    /// (``CustodySync/seedEarlyReceipts(_:now:)``).
    @Test func aClearTickPurgedOurDMAndTheColdLaunchNeitherCarriesNorBridgesIt() throws {
        let (lab, id) = try ackedOverTheRelay()
        // Bob's cleartext receipt purges his own copy, and reaches Alice over a brief radio link.
        lab[1].engine.sendReceipt(for: id)
        lab.radio.link(0, 1)
        lab.radio.unlink(0, 1)
        var wall = lab[0].clock.wallMilliseconds()
        #expect(lab[0].stores.custody.frame(id, now: wall) == nil, "the clear ✓✓ purged alice's copy")
        #expect(lab[0].engine.custody.isTombstoned(id, now: wall), "and tombstoned it")
        // In the same process, past the router's memory, the relay's copy is refused by the tombstone and not bridged.
        lab.advance(SeenSet.defaultWindowMilliseconds + 1)
        wall = lab[0].clock.wallMilliseconds()
        let scope = try #require(lab.scopes(0).first)
        let served = (lab.spool.scopes[scope.id]?.live ?? []).compactMap { blob in
            let arrival = SpoolArrival(scope: scope.id, blobId: blob.id, data: blob.data)
            return ScopeCandidate(opening: arrival, in: scope, me: Lab.alice.nodeId, source: .pulled, now: wall)
        }
        let candidate = try #require(served.first { ExactKey($0.frameId) == ExactKey(id) }, "the relay still serves it")
        // Bob's sealed ✓✓ came over the relay too, and was bridged then: count from here.
        let bridged = lab[0].engine.routerCounters.spoolBridged
        #expect(lab.deliver(candidate, to: 0) == .delivered(keptLive: false), "refused in-process")
        #expect(lab[0].engine.routerCounters.spoolBridged == bridged, "not bridged in-process")
        #expect(lab[0].stores.custody.frame(id, now: wall) == nil, "not carried back in-process")
        let after = try relaunchAlice(lab, id)
        #expect(after.spoolBridged == 0 && after.bridgeSpent == 0, "nothing bridged: \(after)")
        #expect(after.writes == 0 && after.writesOnRelinks == 0, "no copy on carol's link: \(after)")
        #expect(!after.aliceHolds, "alice's custody does not carry it back: \(after)")
        #expect(!after.carolHolds, "carol, vaccinated by the receipt, never keeps it: \(after)")
    }

    /// The radio's half of the same launch: Carol carried the DM before Bob's clear ✓✓ reached Alice, and never took the
    /// receipt. After Alice's cold launch, with no relay, Carol's custody serves the DM back: Alice refuses it, and the
    /// receipt Alice serves Carol purges Carol's copy, so the two custodies agree.
    @Test func aRadioNeighbourServingThePurgedDMAfterTheColdLaunchIsRefusedToo() throws {
        let (lab, id) = try ackedOverTheRelay()
        lab.radio.link(0, 2)
        lab.radio.unlink(0, 2)
        #expect(lab[2].stores.custody.frame(id, now: lab[2].clock.wallMilliseconds()) != nil, "carol carries it")
        lab[1].engine.sendReceipt(for: id)
        lab.radio.link(0, 1)
        lab.radio.unlink(0, 1)
        #expect(lab[0].stores.custody.frame(id, now: lab[0].clock.wallMilliseconds()) == nil, "the clear ✓✓ purged alice's copy")
        lab.advance(Lab.minute)
        let wall = lab[0].clock.wallMilliseconds()
        lab.replace(0, with: try EngineFixture.ratcheting(Lab.alice, stores: lab[0].stores, wall: wall, seed: 18))
        #expect(lab[0].engine.custody.earlyReceiptCount >= 1, "the start remembered bob's receipt")
        lab.radio.link(0, 2)
        lab.run(6)
        let now = lab[0].clock.wallMilliseconds()
        #expect(lab[0].stores.custody.frame(id, now: now) == nil, "alice refuses carol's copy")
        #expect(lab[0].engine.custody.isTombstoned(id, now: now), "and tombstones it")
        #expect(lab[2].stores.custody.frame(id, now: lab[2].clock.wallMilliseconds()) == nil, "the receipt purged carol's")
    }

    /// The consistent form of the related case under ADR 2026-09.p6nb: after a sealed ✓✓, which purges nothing anywhere,
    /// custody lets the DM go before its TTL (its cap's eviction, here a removal), and the cold launch's heal brings it
    /// back once, a frame still live on every other node. Carol takes the one copy and keeps it, and no relink serves
    /// another.
    @Test func ourDMCustodyLetGoAfterASealedTickComesBackOnce() throws {
        let (lab, id) = try ackedOverTheRelay()
        // As the old process stops, so its own heal cannot pull it back first.
        let after = try relaunchAlice(lab, id) { lab[0].stores.custody.remove(id) }
        #expect(after.aliceHolds, "carried back: \(after)")
        #expect(lab[0].engine.spoolInbound.counts.delivered == 1, "the relaunched heal brought it back: \(after)")
        #expect(after.spoolBridged == 1 && after.bridgeSpent == 1 && after.writes == 1, "one copy on carol's link: \(after)")
        #expect(after.writesOnRelinks == 0 && after.carolHolds, "and carol keeps it: \(after)")
    }
}
