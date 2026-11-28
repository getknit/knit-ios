import Foundation
import KnitCrypto
import KnitMesh
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitControl

/// `{"cmd":"ratchet"}`: every pinned peer's DM ratchet state under the keys of Android's debug bridge `RATCHET`
/// (`DebugBridgeReceiver.kt:1450-1502`), and with `reset` a forced reset first, sealed, persisted and flooded, as the
/// bridge's `--es reset <peer>` sends one (ADR 2026-10.5sk9, phase P5a).
@Suite(.timeLimit(.minutes(1))) struct MeshControlRatchetTests {
    private let peer = TestKeys(seed: 4)

    @Test func theCommandParsesWithOrWithoutAPeerToReset() throws {
        let id = peer.keys.nodeId
        #expect(try ControlRequest.parse(#"{"cmd":"ratchet"}"#).get().command == .ratchet(reset: nil))
        #expect(try ControlRequest.parse(#"{"cmd":"ratchet","reset":" "}"#).get().command == .ratchet(reset: nil), "blank asks for none")
        #expect(try ControlRequest.parse(#"{"cmd":"ratchet","reset":" \#(id) "}"#).get().command == .ratchet(reset: id))
        #expect(ControlRequest.parse(#"{"cmd":"ratchet","reset":"nobody"}"#) == .failure(.invalidNodeId("nobody")))
        #expect(ControlCommand.ratchet(reset: nil).name == "ratchet")
    }

    @Test func theDumpNamesEveryPinnedPeerInAndroidsKeys() async throws {
        let rig = ControlRig()
        rig.stores.peers.upsert(
            PeerRecord(
                nodeId: peer.keys.nodeId,
                name: "Dana",
                status: "",
                publicKey: peer.keys.bundle.encoded,
                capabilities: 0x15F,
                updatedAt: 1,
                prekey: try peer.prekey(id: 2),
                prekeyProfileAt: 1
            )
        )
        var own = rig.stores.ownProfile.load()
        own.prekeyId = 3
        rig.stores.ownProfile.save(own)
        let reply = try await rig.send(#"{"cmd":"ratchet","tag":"r"}"#)
        #expect(reply["ok"] as? Bool == true && reply["reply"] as? String == "ratchet" && reply["tag"] as? String == "r")
        #expect(reply["prekeyId"] as? Int == 3)
        #expect(reply["forcedReset"] == nil, "no reset was asked for")
        let peers = try #require(reply["peers"] as? [[String: Any]])
        let dana = try #require(peers.first)
        #expect(peers.count == 1)
        #expect(dana["peer"] as? String == peer.keys.nodeId.string && dana["name"] as? String == "Dana")
        #expect(dana["capRatchet"] as? Bool == true && dana["peerPrekeyId"] as? Int == 2 && dana["peerPrekeyPinned"] as? Bool == true)
        #expect(dana["hasSession"] as? Bool == false && dana["confirmed"] as? Bool == false && dana["sendEpoch"] as? Int == 0)
        #expect(dana["rootHash"] is NSNull && (dana["localEpochs"] as? [String])?.isEmpty == true)
        #expect(dana["prevRootOwnInitAt"] is NSNull, "no race lost, so no init of ours to reclaim")
        let keys = Set(dana.keys)
        #expect(
            keys == [
                "peer", "name", "capRatchet", "peerPrekeyId", "peerPrekeyPinned", "hasSession", "confirmed", "sendEpoch",
                "lastResetSentAt", "establishedAt", "weAreInitiator", "highestPeAcked", "rootHash", "prevRootExpiresAt",
                "prevRootOwnInitAt", "hasPeerInitAnchor", "localEpochs",
            ])
    }

    @Test func aForcedResetIsDeclinedWithTheSwitchOff() async throws {
        let rig = ControlRig()
        pin(peer, in: rig.stores)
        let reply = try await rig.send(#"{"cmd":"ratchet","reset":"\#(peer.keys.nodeId)"}"#)
        #expect(reply["ok"] as? Bool == true)
        #expect(reply["forcedReset"] as? String == peer.keys.nodeId.string)
        #expect(reply["declined"] as? String == "the ratchet is off")
        #expect(reply["prekeyId"] is NSNull)
        let peers = try #require(reply["peers"] as? [[String: Any]])
        #expect(peers.first?["hasSession"] as? Bool == false)
    }

    @Test func aForcedResetIsSentAndShownInTheDumpThatFollows() async throws {
        let rig = ControlRig(configuration: MeshConfiguration(ratchet: true))
        pin(peer, in: rig.stores)
        let reply = try await rig.send(#"{"cmd":"ratchet","reset":"\#(peer.keys.nodeId)"}"#)
        #expect(reply["declined"] is NSNull)
        #expect(reply["reRooted"] as? Bool == true)
        let dana = try #require((reply["peers"] as? [[String: Any]])?.first)
        #expect(dana["hasSession"] as? Bool == true && dana["weAreInitiator"] as? Bool == true && dana["sendEpoch"] as? Int == 1)
        #expect((dana["rootHash"] as? String)?.count == RatchetPeerState.rootHashLength)
        let stamp = try #require(dana["lastResetSentAt"] as? Int)
        #expect(dana["localEpochs"] as? [String] == ["1@\(stamp)"])
        let carried = rig.stores.custody.liveFrames(now: Int64(stamp)).filter { $0.envelope.type == .chat }
        #expect(carried.map(\.envelope.recipientId) == [peer.keys.nodeId.string], "the reset went out, and we carry it as our own")
        let again = try await rig.send(#"{"cmd":"ratchet","reset":"\#(peer.keys.nodeId)"}"#)
        #expect(again["declined"] as? String == "our reset is still on its way")
        #expect(again["reRooted"] == nil)
    }

    /// The reply's `seals`, under Android's metric names (phases P5b and P5e), all five of `MeshMetrics.Seals`: a DM to the
    /// pinned peer goes with the ratchet, compact to a v3 reader, and with the switch off goes v1 and counts nothing; no
    /// reaction was sent, so both of its counts read zero.
    @Test func theDumpCountsHowOurDMsWereSealed() async throws {
        for on in [true, false] {
            let rig = ControlRig(configuration: MeshConfiguration(ratchet: on))
            pin(peer, in: rig.stores)
            let sent = try await rig.send(#"{"cmd":"dm","to":"\#(peer.keys.nodeId)","text":"hi"}"#)
            #expect(sent["pendingKey"] as? Bool == false)
            let frames = try #require(try await rig.send(#"{"cmd":"custody"}"#)["frames"] as? [[String: Any]])
            let carried = try #require(frames.first { $0["id"] as? String == sent["id"] as? String })
            #expect(carried["v"] as? Int == (on ? 3 : 1) && carried["groupForm"] as? Bool == false, "custody names the seal")
            #expect((carried["wrappedTo"] as? [String])?.isEmpty == on, "a ratchet frame wraps no keys")
            let seals = try #require(try await rig.send(#"{"cmd":"ratchet"}"#)["seals"] as? [String: Int])
            let counted = on ? 1 : 0
            #expect(
                seals == [
                    "dmSealedV2": counted, "dmSealedV3": counted, "dmSealedV1Fallback": 0, "reactionsSealed": 0,
                    "reactionsSealedFallback": 0,
                ],
                "switch \(on)")
        }
    }

    /// The reply's `receipts`, beside `seals`, under the names of Android's `MeshMetrics.Receipts` (phase P5d): the five
    /// this port counts, each zero before anything was acknowledged, with the switch on or off. The engine's tests count
    /// them (`MeshEngineSealedReceiptTests`, `MeshEngineSealedTickTests`, `MeshEngineInlineAckTests`, and
    /// `MeshEngineReAckTests` for the skipped re-acks, ADR 2026-10.8hn6).
    @Test func theDumpCountsOurReceiptsUnderAndroidsNames() async throws {
        for on in [true, false] {
            let rig = ControlRig(configuration: MeshConfiguration(ratchet: on))
            let receipts = try #require(try await rig.send(#"{"cmd":"ratchet"}"#)["receipts"] as? [String: Int])
            #expect(
                receipts == [
                    "receiptsSealed": 0, "receiptsSealedFallback": 0, "receiptsReAckSkipped": 0, "receiptsHeld": 0,
                    "receiptsHeldNow": 0, "receiptsCustodied": 0, "receiptsRidden": 0,
                ],
                "switch \(on)")
        }
    }

    /// The reply's `answers`, beside `seals` and `receipts`, under the names of Android's metrics (`introsAnswered` and
    /// `ratchetSwappedBack`, in `MeshMetrics.Keys`; phases P5e and P9a): zero before any init was answered or reclaimed, with
    /// the switch on or off. The engine's tests count them (`MeshEngineInitAnswerTests`, `RatchetRestoreLabTests`).
    @Test func theDumpCountsOurInitAnswersUnderAndroidsName() async throws {
        for on in [true, false] {
            let rig = ControlRig(configuration: MeshConfiguration(ratchet: on))
            let answers = try #require(try await rig.send(#"{"cmd":"ratchet"}"#)["answers"] as? [String: Int])
            #expect(answers == ["introsAnswered": 0, "ratchetSwappedBack": 0], "switch \(on)")
        }
    }

    /// The reply's `flooredResets`, under this port's names since Android counts only the drop (knit-next ADR 2026-11.sfms):
    /// zero before any reset was held, with the switch on or off. The engine's tests count them (`MeshEngineFlooredResetTests`).
    @Test func theDumpCountsTheResetsOurFloorRefused() async throws {
        for on in [true, false] {
            let rig = ControlRig(configuration: MeshConfiguration(ratchet: on))
            let floored = try #require(try await rig.send(#"{"cmd":"ratchet"}"#)["flooredResets"] as? [String: Int])
            #expect(
                floored == ["flooredResetsHeld": 0, "flooredResetsDropped": 0, "flooredResetsReopened": 0, "flooredResetsAdopted": 0],
                "switch \(on)")
        }
        let counts = RatchetFlooredCounts(flooredResetsHeld: 1, flooredResetsDropped: 2, flooredResetsReopened: 3, flooredResetsAdopted: 4)
        #expect(
            ControlLines.describe(counts)
                == [
                    "flooredResetsHeld": .int(1), "flooredResetsDropped": .int(2), "flooredResetsReopened": .int(3),
                    "flooredResetsAdopted": .int(4),
                ])
    }

    /// A session whose previous root is our own init, lost to a race, shows that init's stamp under Android's key
    /// (`prevRootOwnInitAt`, the debug bridge's `RATCHET`, knit-next ADR 2026-10.4mjm), and the reclaims counted so far.
    @Test func theDumpShowsTheStampOfOurOwnInitLostToARace() {
        let session = RatchetEngine.SessionState(
            peerId: peer.keys.nodeId,
            confirmed: true,
            weAreInitiator: false,
            root: [UInt8](repeating: 1, count: 32),
            prevRoot: [UInt8](repeating: 2, count: 32),
            prevRootWeAreInitiator: true,
            prevRootExpiresAt: 9,
            prevRootOwnInitAt: 4,
            establishedAt: 6
        )
        let record = PeerRecord(nodeId: peer.keys.nodeId, name: "Dana", status: "", publicKey: "key", updatedAt: 1)
        let fields = ControlLines.fields(of: RatchetPeerState(peer: record, session: session, localEpochs: []))
        #expect(fields["prevRootOwnInitAt"] == .int(4) && fields["prevRootExpiresAt"] == .int(9))
        let answers = ControlLines.describe(RatchetAnswerCounts(introsAnswered: 1, ratchetSwappedBack: 2))
        #expect(answers == ["introsAnswered": .int(1), "ratchetSwappedBack": .int(2)])
    }

    /// The reply's `groups`, beside `seals`, under the names of Android's `MeshMetrics.Groups` as its bridge reports them
    /// (`DebugBridgeReceiver.kt:1321-1329`; phase P7d): exactly those seven, all zero before anything was sent, with the switch
    /// on or off. The engine's tests count them (`MeshEngineGroupSendTests`, `MeshEngineGroupSeedTests`).
    @Test func theDumpCountsTheGroupFormUnderAndroidsNames() async throws {
        for on in [true, false] {
            let rig = ControlRig(configuration: MeshConfiguration(ratchet: on))
            let groups = try #require(try await rig.send(#"{"cmd":"ratchet"}"#)["groups"] as? [String: Int])
            #expect(
                groups == [
                    "groupSealedRatchet": 0, "groupSealedV1Fallback": 0, "groupSeedsSent": 0, "groupSeedsAdopted": 0,
                    "groupSeedsHeld": 0, "groupSeedsReplayed": 0, "groupKeyRequestsSent": 0,
                ],
                "switch \(on)")
        }
    }

    /// With the switch on, a send to a group whose other members both advertise the ratchet with a prekey mints a chain,
    /// seeds each of them and seals the group form, which `groups` shows as one ratchet seal and two seeds; with it off, the
    /// same send goes v1 and counts nothing.
    @Test func theDumpCountsAGroupSendThatMintsAndSeeds() async throws {
        let other = TestKeys(seed: 5)
        for on in [true, false] {
            let rig = ControlRig(configuration: MeshConfiguration(ratchet: on))
            pin(peer, in: rig.stores)
            pin(other, in: rig.stores)
            let made = try await rig.send(#"{"cmd":"group-create","members":["\#(peer.keys.nodeId)","\#(other.keys.nodeId)"]}"#)
            let groupId = try #require(made["id"] as? String)
            let sent = try await rig.send(#"{"cmd":"group-send","conv":"\#(groupId)","text":"hi all"}"#)
            #expect(sent["ok"] as? Bool == true && sent["pendingKey"] as? Bool == false)
            let groups = try #require(try await rig.send(#"{"cmd":"ratchet"}"#)["groups"] as? [String: Int])
            #expect(
                groups == [
                    "groupSealedRatchet": on ? 1 : 0, "groupSealedV1Fallback": 0, "groupSeedsSent": on ? 2 : 0,
                    "groupSeedsAdopted": 0, "groupSeedsHeld": 0, "groupSeedsReplayed": 0, "groupKeyRequestsSent": 0,
                ],
                "switch \(on)")
        }
    }

    private func pin(_ peer: TestKeys, in stores: MeshStores) {
        stores.peers.upsert(
            PeerRecord(
                nodeId: peer.keys.nodeId,
                name: "Dana",
                status: "",
                publicKey: peer.keys.bundle.encoded,
                capabilities: 0x15F,
                updatedAt: 1,
                prekey: try? peer.prekey(id: 1),
                prekeyProfileAt: 1
            )
        )
    }
}

/// Fixed keys that sign their own prekeys.
struct TestKeys {
    let keys: IdentityKeys

    init(seed: Int) {
        guard let made = IdentityKeys(signingSeed: fixtureBytes(32, seed: seed), agreementScalar: fixtureBytes(32, seed: seed + 100)) else {
            fatalError("fixed seeds make valid keys")
        }
        keys = made
    }

    /// Prekey `id` as these keys would publish it.
    func prekey(id: Int) throws -> PrekeyInfo {
        try SignedPrekey.mint(id: id, signedBy: keys, createdAt: 0).info
    }
}
