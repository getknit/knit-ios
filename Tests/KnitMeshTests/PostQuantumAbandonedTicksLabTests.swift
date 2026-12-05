import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The ✓✓ that rode an abandoned classical init of ours, re-sent under the root held now (the `pqxdh` contract, §9, revision
/// 22, F2), on two engines of this port: after a kind loss, and after our own re-root over the init. Chosen by the ledger's
/// root tag, sealed one tick per twelve ids, and never again on a second copy of the frame that abandoned the init.
@Suite struct PostQuantumAbandonedTicksLabTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)
    private static let minute: Int64 = 60_000
    /// The ✓✓ alice seals under her classical init: three ticks' worth once flushed.
    private static let acked = (0..<25).map { frameIdOf("bobs-dm-\($0)") }

    private func lab() throws -> EngineLab {
        EngineLab([
            try EngineFixture.ratcheting(alice, keychain: KeptSecretStore(alice.keys.storedForm), configuration: .postQuantumOn, seed: 11),
            try EngineFixture.ratcheting(bob, keychain: KeptSecretStore(bob.keys.storedForm), configuration: .postQuantumOn, seed: 12),
        ])
    }

    private let dropPq: ([EngineLab.Carried]) -> [EngineLab.Carried] = { items in
        items.filter { if case .frame(let written) = $0 { written.envelope.type != .pqkeys } else { true } }
    }

    /// Alice's ✓✓ for each of ``acked``, sealed under the classical init she holds pending toward bob, whose root tag it
    /// answers.
    private func sealTicksUnderPendingInit(_ lab: EngineLab) throws -> Int64 {
        let pending = try #require(lab[0].engine.ratchet.session(of: bob.nodeId))
        #expect(pending.weAreInitiator && !pending.confirmed && !pending.pq.postQuantum, "alice's classical init is pending")
        let tag = RatchetCrypto.rootTag(pending.root)
        for id in Self.acked {
            #expect(lab[0].engine.sendSealedReceipt(for: id, to: bob.nodeId, answering: false) == .sent)
        }
        #expect(Self.acked.allSatisfy { lab[0].engine.reAcks.entry($0, author: bob.nodeId.string)?.rootTag == tag })
        return tag
    }

    /// The receipt ids now filed for ``acked``, which must all have left the abandoned root and gone on the air.
    private func reSent(_ lab: EngineLab, abandoned: Int64) throws -> Set<String> {
        let entries = try Self.acked.map { try #require(lab[0].engine.reAcks.entry($0, author: bob.nodeId.string)) }
        #expect(entries.allSatisfy { $0.rootTag != abandoned }, "every ✓✓ re-sent under another root")
        let receipts = Set(entries.map(\.receiptId))
        let written = Set(lab[0].transport.written(.chat).map(\.envelope.id))
        #expect(receipts.isSubset(of: written), "each one on the air")
        return receipts
    }

    /// Bob holds alice locked and sends his v4 opener first; alice, not ready toward him, starts a classical init and seals
    /// her ✓✓ under it, which bob refuses unread. His opener beats her init by kind, and her ✓✓ go again under his root: 25
    /// ids in three ticks, and none more when his opener comes again.
    @Test func afterAKindLossTheTicksThatRodeOurInitAreReSentOncePerTwelve() throws {
        let lab = try lab()
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 1, to: 0)])
        #expect(lab[1].postQuantum(of: alice)?.kem != nil, "bob holds alice locked")
        let opener = try #require(lab[1].engine.sendDirectMessage("bob's v4 opener", to: alice.nodeId)).id
        lab.carry()
        lab.advance(Self.minute)
        lab[0].deliver(try lab[1].ownProfileFrame(), from: bob)
        lab.carry()
        _ = try #require(lab[0].engine.sendDirectMessage("alice's classical init", to: bob.nodeId))
        let abandoned = try sealTicksUnderPendingInit(lab)
        lab.carry()
        lab.release(from: 1, to: 0, order: dropPq)
        lab.look(2)
        #expect(lab[0].engine.ratchet.session(of: bob.nodeId)?.pq.postQuantum == true, "alice adopted bob's root")
        let receipts = try reSent(lab, abandoned: abandoned)
        #expect(receipts.count == (Self.acked.count + 11) / 12, "one tick per twelve ids")

        // The opener again: nothing abandoned now, so no tick more.
        let frame = try #require(lab[1].transport.written(.chat).first { $0.envelope.id == opener })
        let before = lab[0].transport.written(.chat).count
        lab[0].deliver(TestFrame(wire: frame.wire, envelope: frame.envelope), from: bob)
        lab.carry()
        #expect(try reSent(lab, abandoned: abandoned) == receipts)
        #expect(lab[0].transport.written(.chat).count == before, "nothing sealed")
    }

    /// Alice's ✓✓ ride her classical first contact; once she is ready, her next DM re-roots over that init, and the ✓✓ wait
    /// for bob's answer to the re-root, then go under it: 25 ids in three ticks.
    @Test func afterOurOwnReRootTheTicksThatRodeTheInitGoOnceTheReRootIsAnswered() throws {
        let lab = try lab()
        lab[0].stores.conversations.accept(bob.nodeId.string)
        lab[1].stores.conversations.accept(alice.nodeId.string)
        lab.link(0, 1, holding: [(from: 0, to: 1), (from: 1, to: 0)])
        lab.release(from: 0, to: 1, order: dropPq)
        lab.hold(from: 0, to: 1)
        _ = try #require(lab[0].engine.sendDirectMessage("under the classical init", to: bob.nodeId))
        lab.carry()
        lab.advance(Self.minute)
        // Bob's profile alone: alice flushes her DM under a classical init, and seals her ✓✓ under it.
        lab[0].deliver(try lab[1].ownProfileFrame(), from: bob)
        lab.carry()
        let abandoned = try sealTicksUnderPendingInit(lab)
        lab[0].deliver(try lab[1].ownPqKeys(), from: bob)
        lab.carry()
        _ = try #require(lab[0].engine.sendDirectMessage("on the new root", to: bob.nodeId))
        lab.carry()
        #expect(lab[0].engine.postQuantumCounts.pqReRootsSent == 1)
        #expect(lab[0].engine.presentation.heldTicks.count(for: bob.nodeId) == Self.acked.count, "held for bob's answer")
        // Bob never reads what alice sealed under her classical init, as a peer that has locked her refuses it: only her
        // v4 frames reach him.
        lab.release(from: 0, to: 1) { items in
            items.filter { item in
                guard case .frame(let written) = item, written.envelope.type == .chat,
                    let enc = try? ChatContent(decoding: written.envelope.payload).enc
                else {
                    return true
                }
                return enc.version == EncEnvelope.Version.pqInit
            }
        }
        lab.release(from: 1, to: 0, order: dropPq)
        lab.look(2)
        #expect(lab[1].engine.ratchet.session(of: alice.nodeId)?.pq.postQuantum == true, "bob took the re-root")
        let receipts = try reSent(lab, abandoned: abandoned)
        #expect(receipts.count == (Self.acked.count + 11) / 12, "one tick per twelve ids")
        #expect(lab[0].engine.presentation.heldTicks.count(for: bob.nodeId) == 0)
    }
}
