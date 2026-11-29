import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A reclaim keeps its anchor in the identity's item at once, before any seal of ours under it (ADR 2026-10.wcex, amended
/// by ADR 2026-11.a25p): a reclaim makes us the initiator with no send chain, which ``QuietSession/keepsAnchor(_:)`` keeps
/// where a test of the chain alone would not, so a reinstall right after it still reads that init as a lost session's. And
/// the start's pass keeps it by the same rule, for a process that ended before the keep.
extension RatchetRestoreLabTests {
    @Test func aReclaimKeepsItsAnchorAtOnceAndTheStartPassKeepsItToo() throws {
        let peers = [TestPeer(seed: 1), TestPeer(seed: 2)]
        let keychains = peers.map { KeptSecretStore($0.keys.storedForm) }
        let lab = EngineLab([
            try EngineFixture.ratcheting(peers[0], keychain: keychains[0], seed: 11),
            try EngineFixture.ratcheting(peers[1], keychain: keychains[1], seed: 12),
        ])
        lab.link(0, 1)
        // The restored node is the smaller id, so the stayer loses the race and reclaims its own init when the restored node
        // seals under it as responder (as `aRaceAndThenTheWinnersRestoreFromABackupMeetOnOneRoot` runs it).
        let restored = peers[0].nodeId < peers[1].nodeId ? 0 : 1
        let stayer = 1 - restored
        let backup = keychains[restored].contents
        lab.hold(from: 0, to: 1)
        lab.hold(from: 1, to: 0)
        _ = try #require(lab[restored].engine.sendDirectMessage("the restored node opens", to: peers[stayer].nodeId))
        lab.carry()
        let opener = try #require(lab[stayer].engine.sendDirectMessage("the stayer opens", to: peers[restored].nodeId)).id
        lab.carry()
        lab.release(from: restored, to: stayer)
        lab.release(from: stayer, to: restored) { items in items.filter { $0.id == opener } }
        lab.unlink(0, 1)
        lab.advance(10 * 60_000)
        let wall = lab[stayer].clock.wallMilliseconds()
        lab.replace(restored, with: try EngineFixture.ratcheting(peers[restored], keychain: KeptSecretStore(backup), wall: wall, seed: 21))
        lab.link(0, 1, holding: [(from: stayer, to: restored)])
        let node = ExactKey(peers[restored].nodeId.string)
        lab.release(from: stayer, to: restored) { items in
            items.filter { item in
                guard case .frame(let written) = item, ExactKey(written.envelope.recipientId ?? "") == node else {
                    return true
                }
                return ExactKey(written.envelope.id) == ExactKey(opener)
            }
        }
        let beforeReclaim = keychains[stayer].contents

        _ = try #require(lab[restored].engine.sendDirectMessage("after the restore", to: peers[stayer].nodeId))
        lab.carry()
        #expect(lab[stayer].engine.answers.ratchetSwappedBack == 1, "the stayer reclaimed")
        let session = RatchetRecords.session(try #require(lab[stayer].ratchetRecords(of: peers[restored]).session))
        let anchor = try #require(session.peerInitEphPub)
        #expect(session.weAreInitiator && QuietSession.keepsAnchor(session))
        let now = lab[stayer].clock.wallMilliseconds()
        #expect(lab[stayer].engine.prekeyRing?.answered(anchor, by: peers[restored].nodeId, now: now) == true, "kept at once")

        // A process that ended before the keep: the item as it was before the reclaim, the session as it is after. The
        // start's pass keeps the reclaimed anchor.
        let restarted = try EngineFixture.ratcheting(
            peers[stayer], stores: lab[stayer].stores, keychain: KeptSecretStore(beforeReclaim), wall: now, seed: 31)
        #expect(restarted.engine.prekeyRing?.answered(anchor, by: peers[restored].nodeId, now: now) == true, "and the start keeps it")
    }
}
