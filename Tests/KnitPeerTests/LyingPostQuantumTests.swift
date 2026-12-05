import Foundation
import KnitCrypto
import KnitMesh
import KnitPeer
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// Trial T6 through the whole node (the `pqxdh` contract, "Interop run, flip and trials"): `knit-peer run --lying --pq`
/// against a peer with post-quantum on that pinned it and accepted it, so holds it locked. A classical init and a v1 DM are
/// refused and move `pqDowngradeRefused`, a `pqkeys` frame under another ML-DSA key moves `pqPinRefused`, and a profile
/// without the bit leaves the sticky bit where it is kept.
@Suite(.serialized, .timeLimit(.minutes(1))) struct LyingPostQuantumTests {
    /// The liar and the receiver linked, each with the other's keys pinned, the liar's `pqkeys` among them, and the receiver
    /// holding the liar accepted.
    private func lockedRig(log: LineLog) async throws -> LyingTrialRig {
        let rig = try LyingTrialRig(log: log, postQuantum: true)
        await rig.start()
        try await rig.link()
        rig.receiverStores.conversations.accept(rig.keys.nodeId.string)
        let liar = rig.keys.nodeId
        let pinned = await rig.exchange {
            guard case .row(let quantum) = rig.receiverStores.peers.postQuantum(of: liar) else {
                return false
            }
            return quantum.isPinned && rig.stores.peers.peer(rig.receiverKeys.nodeId)?.prekey != nil
        }
        try #require(pinned, "each end pinned the other, the liar's pqkeys at the receiver")
        return rig
    }

    @Test func eachT6ForgeIsRefusedByAPeerThatLockedTheLiar() async throws {
        let log = LineLog()
        let rig = try await lockedRig(log: log)
        defer { rig.remove() }
        let receiver = rig.receiverKeys.nodeId.string

        let classical = try await rig.send(#"{"cmd":"classical-init","peer":"\#(receiver)","text":"downgraded"}"#)
        #expect(classical["ok"] as? Bool == true && classical["id"] is String && (classical["signedBytes"] as? Int ?? 0) > 0)
        #expect(await rig.exchange { await rig.receiver.postQuantumCounts.pqDowngradeRefused == 1 }, "the classical init refused")
        #expect(log.lines.contains { $0.hasPrefix("lying: forged a classical init to \(receiver) as ") })

        let v1 = try await rig.send(#"{"cmd":"classical-init","peer":"\#(receiver)","form":"v1"}"#)
        #expect(v1["ok"] as? Bool == true)
        #expect(await rig.exchange { await rig.receiver.postQuantumCounts.pqDowngradeRefused == 2 }, "the v1 DM refused")
        #expect(rig.receiverStores.messages.message(try #require(v1["id"] as? String)) == nil)

        let pqKeys = try await rig.send(#"{"cmd":"forge-pqkeys"}"#)
        #expect(pqKeys["ok"] as? Bool == true)
        #expect(await rig.exchange { await rig.receiver.postQuantumCounts.pqPinRefused == 1 }, "the other ML-DSA key refused")
        #expect(log.lines.contains { $0.hasPrefix("lying: forged pqkeys ") })

        rig.liarClock.advance(by: 1000)
        let dropped = try await rig.send(#"{"cmd":"drop-pq-bit"}"#)
        let id = try #require(dropped["id"] as? String)
        let liar = rig.keys.nodeId
        let without = await rig.exchange {
            let bits = rig.receiverStores.peers.peer(liar)?.capabilities ?? Capabilities.pq.rawValue
            return !Capabilities(rawValue: bits).contains(.pq)
        }
        #expect(without, "the receiver's row follows the forged profile \(id)")
        guard case .row(let quantum) = rig.receiverStores.peers.postQuantum(of: liar) else {
            Issue.record("the receiver still holds the liar's row")
            return
        }
        #expect(quantum.capable && quantum.isPinned, "the sticky bit and the pin stay")
        #expect(log.lines.contains { $0.hasPrefix("lying: forged profile without the post-quantum bit as \(id)") })
    }

    @Test func aClassicalInitNeedsAPinnedPeer() async throws {
        let rig = try LyingTrialRig(postQuantum: true)
        defer { rig.remove() }
        await rig.start()
        let stranger = IdentityKeys.generate().nodeId.string
        let cases: [(String, String)] = [
            (#"{"cmd":"classical-init"}"#, "missing peer"),
            (#"{"cmd":"classical-init","peer":"x"}"#, "not a node id: x"),
            (#"{"cmd":"classical-init","peer":"\#(stranger)"}"#, "\(stranger) has no pinned bundle and prekey"),
        ]
        for (line, error) in cases {
            let reply = try await rig.send(line)
            #expect(reply["ok"] as? Bool == false && reply["error"] as? String == error, "\(line)")
        }
        #expect(rig.parts?.radio.paddedProfile == nil, "nothing injected")
    }
}
