import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The reopen guard on the reach suite's line (knit-next `bfdbad276`, knit-next ADR 2026-10.dmgw's 2026-11-18
/// amendment): a reopened id stays unmarked until a copy of it opens, so a stale copy of the original that reaches the
/// peer between the reset's two passes never costs it the second. `RestoreLabTest`'s cases at knit-next `main`, here after
/// a reinstall rather than a restore: either way the peer lost the session the originals were sealed under. The iPhone (0)
/// is the sender, the carrier (1) holds its originals in custody, and the peer (2) lost its session and reset.
extension RatchetResealReachTests {
    /// The carrier's back-fill after a relink two minutes past the first pass: inside the reopen's window, and long enough
    /// before the second pass that a mark it took would outlive it (``ResetReseal/secondPassMilliseconds``).
    static let relinkAfterFirstPass: Int64 = 2 * minute

    /// Where the line stands once the first pass died at the carrier's router: the three DMs' ids, the iPhone's clock at the
    /// first pass, and the original seal of each.
    struct FirstPass {
        let ids: [String]
        let at: Int64
        let originals: [Written]
    }

    /// The three DMs cross the carrier live, the reinstalled peer fails each and resets at the third, and the iPhone's first
    /// pass dies at the carrier's router (``aRestoredNodeBehindARelayGetsWhatCrossedItInsideTheDedupWindow()``).
    func firstPass(_ lab: EngineLab) throws -> FirstPass {
        let ids = try (1...3).map { try send(lab, 0, 2, "while you were gone \($0)") }
        let originals = try ids.map { try #require(lab.chats(from: 0, to: 2, id: $0).first) }
        #expect(Set(lab[2].resetsSent(to: iphone).map(\.envelope.id)).count == 1, "the third NO_SESSION reset the pair")
        #expect(lab[2].engine.routerCounters.reopenGuardsArmed == 3, "each failure armed a guard")
        lab.advance(Self.hop)
        lab.advance(Self.hop)
        #expect(ids.allSatisfy { lab.seals(from: 0, to: 2, id: $0) == 2 }, "the first pass sealed each again once")
        #expect(ids.allSatisfy { lab[2].stores.messages.message($0) == nil }, "and it reached nobody")
        return FirstPass(ids: ids, at: lab[0].clock.monotonicMilliseconds(), originals: originals)
    }

    /// The peer's custody loses `ids` and its link to the carrier comes back, so the carrier's back-fill hands it each
    /// original again.
    func backFill(_ lab: EngineLab, _ ids: [String]) {
        for id in ids {
            lab[2].stores.custody.remove(id)
        }
        let served = ids.map { lab.chats(from: 1, to: 2, id: $0).count }
        lab.unlink(1, 2)
        lab.link(1, 2)
        lab.advance(Self.hop)
        #expect(zip(ids, served).allSatisfy { id, before in lab.chats(from: 1, to: 2, id: id).count > before }, "the back-fill")
    }

    /// Runs the clocks to the second pass and checks that it lands every one of `ids` at the peer.
    func secondPassLands(_ lab: EngineLab, _ pass: FirstPass, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        lab.advance(pass.at + ResetReseal.secondPassMilliseconds - lab[0].clock.monotonicMilliseconds())
        lab.advance(Self.hop)
        lab.advance(Self.hop)
        #expect(
            pass.ids.allSatisfy { lab.seals(from: 0, to: 2, id: $0) == 3 }, "the second pass sealed each once more",
            sourceLocation: sourceLocation)
        let read = lab.thread(2, with: 0)
        #expect(pass.ids.allSatisfy { id in read.contains { $0.hasPrefix(id) } }, "\(comment): \(read)", sourceLocation: sourceLocation)
    }

    /// `aCopyOfTheOriginalBetweenThePassesNeverCostsTheRestoredNodeTheSecondPass` (`RestoreLabTest.kt:236`): two minutes
    /// after the first pass the peer's custody has lost the three and its link to the carrier comes back, so the carrier's
    /// back-fill hands it each original again. Without the guard such a stale copy would keep the id marked across the
    /// second pass (failed on the unmodified router). Each original now meets its id's guard and takes one try of its
    /// signature, the second pass opens, the iPhone gets its receipts, and the peer's custody and the carrier's agree.
    @Test func aCopyOfTheOriginalBetweenThePassesNeverCostsThePeerTheSecondPass() throws {
        let lab = try reinstalledLine()
        let pass = try firstPass(lab)
        lab.advance(Self.relinkAfterFirstPass)
        backFill(lab, pass.ids)
        let guarded = lab[2].engine.routerCounters
        #expect(guarded.guardedDelivered == 3 && guarded.reopenedSpent == 0, "each original took one try of its signature")
        #expect(pass.ids.allSatisfy { lab[2].stores.messages.message($0) == nil }, "and did not open")
        #expect(pass.ids.allSatisfy { !lab[2].engine.router.marks($0, now: lab[2].clock.monotonicMilliseconds()) }, "nor mark its id")

        secondPassLands(lab, pass, "the peer reads all three")
        let after = lab[2].engine.routerCounters
        #expect(after.guardedDelivered == 6 && after.deduplicated == guarded.deduplicated, "the second pass met the guards")
        lab.advance(Self.minute)
        #expect(pass.ids.allSatisfy { lab[0].stores.messages.message($0)?.delivered == true }, "and the iPhone has its receipts")
        #expect(Set(lab.liveIds(1)) == Set(lab.liveIds(2)), "the carrier's custody and the peer's hold the same ids")
    }

    /// `aCopyOfTheOriginalAfterTheSecondPassChangesNothing` (`RestoreLabTest.kt:281`): the relink comes after the second
    /// pass opened the three. The carrier's originals meet settled ids: duplicates, never a delivery under a guard.
    @Test func aCopyOfTheOriginalAfterTheSecondPassChangesNothing() throws {
        let lab = try reinstalledLine()
        let pass = try firstPass(lab)
        secondPassLands(lab, pass, "the second pass opened the three")
        let before = lab[2].engine.routerCounters
        backFill(lab, pass.ids)
        let after = lab[2].engine.routerCounters
        #expect(after.guardedDelivered == before.guardedDelivered, "none under a guard")
        #expect(after.deduplicated >= before.deduplicated + 3, "each a duplicate of the settled id")
        let held = Set(lab.liveIds(2))
        #expect(pass.ids.allSatisfy { !held.contains($0) }, "and a duplicate goes into no custody")
    }

    /// The forged variant of the first case: ahead of the honest second pass, three copies of each id in the iPhone's name
    /// carry that re-seal's own signature over the original's bytes. Each is refused as unverified and spends no try, so the
    /// real second pass still delivers.
    @Test func aCopyCarryingTheReSealsSignatureOverOtherBytesSpendsNoTry() throws {
        let lab = try reinstalledLine()
        let pass = try firstPass(lab)
        lab.advance(Self.relinkAfterFirstPass)
        backFill(lab, pass.ids)
        lab.hold(from: 1, to: 2)
        lab.advance(pass.at + ResetReseal.secondPassMilliseconds - lab[0].clock.monotonicMilliseconds())
        lab.advance(Self.hop)
        let reseals = try pass.ids.map { id in try #require(lab.chats(from: 0, to: 2, id: id).last, "the second pass") }
        #expect(zip(reseals, pass.originals).allSatisfy { $0.wire.sig != $1.wire.sig })
        let before = lab[2].engine.routerCounters
        for (reseal, original) in zip(reseals, pass.originals) {
            let forged = WireEnvelope(relay: true, sig: reseal.wire.sig, signed: original.wire.signed)
            for _ in 0..<3 {
                lab[2].engine.receiveAdmitted(InboundFrame(wire: forged, envelope: original.envelope, from: carrier.nodeId))
            }
        }
        let forged = lab[2].engine.routerCounters
        #expect(forged.reopenedUnverified == before.reopenedUnverified + 9 && forged.guardedDelivered == before.guardedDelivered)
        lab.release(from: 1, to: 2)
        lab.advance(Self.hop)
        let read = lab.thread(2, with: 0)
        #expect(pass.ids.allSatisfy { id in read.contains { $0.hasPrefix(id) } }, "the real second pass delivered: \(read)")
        #expect(lab[2].engine.routerCounters.reopenedSpent == 0, "the forgeries spent none of its tries")
    }

    /// A signed copy under a guarded id from another pinned identity, the carrier, is dropped unmarked and goes nowhere: the
    /// guard admits only the sender it names. The second pass still lands.
    @Test func aSignedCopyFromAnotherPinnedIdentityIsDroppedUnmarked() throws {
        let lab = try reinstalledLine()
        let pass = try firstPass(lab)
        let peerNode = lab[2]
        #expect(peerNode.stores.peers.peer(carrier.nodeId) != nil, "the carrier is pinned at the peer")
        let id = pass.ids[0]
        let envelope = RelayEnvelope(
            type: .chat,
            id: id,
            senderId: carrier.nodeId.string,
            sentAt: lab[1].clock.wallMilliseconds(),
            recipientId: peer.nodeId.string,
            payload: pass.originals[0].envelope.payload
        )
        let frame = try carrier.signed(envelope)
        let written = peerNode.transport.written.count
        let before = peerNode.engine.routerCounters
        peerNode.engine.receiveAdmitted(InboundFrame(wire: frame.wire, envelope: frame.envelope, from: carrier.nodeId))
        lab.advance(Self.hop)
        let after = peerNode.engine.routerCounters
        #expect(after.reopenedUnverified == before.reopenedUnverified + 1 && after.admitted == before.admitted)
        #expect(!peerNode.engine.router.marks(id, now: peerNode.clock.monotonicMilliseconds()), "unmarked")
        #expect(!peerNode.transport.written.dropFirst(written).contains { ExactKey($0.envelope.id) == ExactKey(id) }, "relayed nowhere")
        #expect(peerNode.engine.router.guardedSender(of: id, now: peerNode.clock.monotonicMilliseconds()) == ExactKey(iphone.nodeId.string))
        secondPassLands(lab, pass, "the iPhone's second pass still lands")
    }

    /// The guard lapses before any re-seal comes: the peer's reset reaches the iPhone 23 minutes late. A stale copy of the
    /// original then arrives, is marked as any id past its guard is, fails, and re-arms the guard, its reopen run ahead of
    /// every gate the heuristic adds; the first pass, which the carrier relays since its window has passed, opens.
    @Test func aStaleCopyAfterTheGuardLapsedArmsItAgainAndTheReSealOpens() throws {
        let lab = try reinstalledLine()
        lab.hold(from: 2, to: 1)
        let ids = try (1...3).map { try send(lab, 0, 2, "while you were gone \($0)") }
        let originals = try ids.map { try #require(lab.chats(from: 0, to: 2, id: $0).first) }
        let peerNode = lab[2]
        #expect(peerNode.engine.routerCounters.reopenGuardsArmed == 3 && peerNode.resetsSent(to: iphone).count == 1)
        lab.advance(ReopenGuards.guardMilliseconds + Self.minute)
        let now = peerNode.clock.monotonicMilliseconds()
        #expect(ids.allSatisfy { peerNode.engine.router.guardedSender(of: $0, now: now) == nil }, "every guard lapsed")

        for original in originals {
            peerNode.engine.receiveAdmitted(InboundFrame(wire: original.wire, envelope: original.envelope, from: carrier.nodeId))
        }
        #expect(peerNode.engine.routerCounters.reopenGuardsArmed == 6, "each stale copy re-armed its id's guard")
        #expect(ids.allSatisfy { !peerNode.engine.router.marks($0, now: peerNode.clock.monotonicMilliseconds()) })

        lab.release(from: 2, to: 1)
        lab.advance(Self.hop)
        lab.advance(Self.hop)
        lab.advance(Self.hop)
        #expect(ids.allSatisfy { lab.seals(from: 0, to: 2, id: $0) == 2 }, "the iPhone re-sealed each once")
        let read = lab.thread(2, with: 0)
        #expect(ids.allSatisfy { id in read.contains { $0.hasPrefix(id) } }, "the peer reads all three: \(read)")
    }

    /// Ported from knit-next's lab tests at `main`: one identity has the peer arm more guards than its table holds, here
    /// driven through the peer's router, and a
    /// frame under the DM's id in the iPhone's name, signed by someone else, follows. The flood evicts its own newest
    /// guards and never the iPhone's, the frame is refused as unverified, and the second pass lands.
    @Test func aFloodOfReopensFromOneIdentityNeverCostsAnotherSendersDmItsSecondPass() throws {
        let lab = try reinstalledLine()
        let pass = try firstPass(lab)
        lab.advance(3 * Self.minute)
        let peerNode = lab[2]
        let now = peerNode.clock.monotonicMilliseconds()
        for index in 0..<(ReopenGuards.defaultCapacity + 100) {
            let id = frameIdOf("sybil \(index)")
            peerNode.engine.router.markOwn(id, now: now)
            _ = peerNode.engine.router.reopen(id, sender: "the sybil", now: now)
        }
        #expect(pass.ids.allSatisfy { peerNode.engine.router.guardedSender(of: $0, now: now) == ExactKey(iphone.nodeId.string) })
        let impostor = try carrier.signed(
            RelayEnvelope(
                type: .chat,
                id: pass.ids[0],
                senderId: iphone.nodeId.string,
                sentAt: lab[0].clock.wallMilliseconds(),
                recipientId: peer.nodeId.string,
                payload: pass.originals[0].envelope.payload
            ))
        let unverified = peerNode.engine.routerCounters.reopenedUnverified
        peerNode.engine.receiveAdmitted(InboundFrame(wire: impostor.wire, envelope: impostor.envelope, from: carrier.nodeId))
        #expect(peerNode.engine.routerCounters.reopenedUnverified == unverified + 1, "the frame in the iPhone's name met the guard")
        secondPassLands(lab, pass, "the flood cost the iPhone's DMs nothing")
    }

    /// More one-guard senders than the table holds arm guards after the reinstalled peer's three (ADR 2026-10.dmgw's
    /// accepted limit: cheap identities can evict an honest sender's newest guards). The resetter holds the most, so its two
    /// newest guards make room first, and then every tie evicts the newest of the tied, so its oldest stands. An evicted
    /// guard leaves its id unmarked, as before the guard: the carrier's back-fill fails into a fresh reopen of each, and the
    /// second pass lands all three.
    @Test func moreOneGuardSendersThanTheTableHoldsStillLetTheSecondPassLand() throws {
        let lab = try reinstalledLine()
        let pass = try firstPass(lab)
        lab.advance(3 * Self.minute)
        let peerNode = lab[2]
        let now = peerNode.clock.monotonicMilliseconds()
        for index in 0..<(ReopenGuards.defaultCapacity + 1) {
            let id = frameIdOf("one of many \(index)")
            peerNode.engine.router.markOwn(id, now: now)
            _ = peerNode.engine.router.reopen(id, sender: "sender \(index)", now: now)
        }
        let router = peerNode.engine.router
        #expect(router.reopenGuardCount == ReopenGuards.defaultCapacity)
        #expect(router.guardedSender(of: pass.ids[0], now: now) == ExactKey(iphone.nodeId.string), "the resetter's oldest stands")
        #expect(pass.ids.dropFirst().allSatisfy { router.guardedSender(of: $0, now: now) == nil && !router.marks($0, now: now) })
        let armed = router.counters.reopenGuardsArmed
        backFill(lab, pass.ids)
        #expect(peerNode.engine.routerCounters.reopenGuardsArmed == armed + 2, "the evicted two armed afresh")
        secondPassLands(lab, pass, "the second pass lands")
    }
}
