import Foundation
import KnitPeer
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// knit-peer's own `pqkeys` frame at the edges (the `pqxdh` contract, §4): the flag answers only for a frame kept at its
/// version, a file that is not our frame reads as none, a write that cannot land keeps what was held, a unit undone puts
/// the frame back, and the `--lying` store passes all of it through, keeping no spool wrapper, since knit-peer runs none.
@Suite struct FileOwnProfilePqKeysTests {
    private func pqKeys(version: Int64, seed: Int = 1) -> WireEnvelope {
        let content = PqKeysContent(
            version: version,
            kem: PqPrekey(id: 1, pub: fixtureBytes(1568, seed: seed), sig: fixtureBytes(64, seed: seed + 1)),
            idk: PqIdentity(pub: fixtureBytes(2592, seed: seed + 2), sig: fixtureBytes(4627, seed: seed + 3)))
        let envelope = RelayEnvelope(
            type: .pqkeys, id: frameIdOf("ours-\(version)"), senderId: "sender", sentAt: version, payload: content.encoded)
        return WireEnvelope(relay: true, sig: fixtureBytes(64, seed: seed + 4), signed: envelope.encoded)
    }

    @Test func theFlagAnswersOnlyForTheFrameKeptAtItsVersion() {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let store = state.profileStore()
        #expect(!store.pqKeysFloodPending(), "nothing kept, nothing pending")
        #expect(!store.clearPqKeysFloodPending(ofVersion: 42), "nothing kept to clear")
        #expect(store.keepPqKeys(pqKeys(version: 42), version: 42))
        #expect(!store.clearPqKeysFloodPending(ofVersion: 41) && store.pqKeysFloodPending(), "another version's flood")
        #expect(store.clearPqKeysFloodPending(ofVersion: 42) && !store.pqKeysFloodPending())
    }

    @Test func aFileThatIsNotOurPqKeysFrameReadsAsNone() throws {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        try FileManager.default.createDirectory(atPath: state.directory, withIntermediateDirectories: true)
        let profile = RelayEnvelope(type: .profile, id: frameIdOf("profile"), senderId: "sender", sentAt: 1, payload: [0xA0])
        let wire = WireEnvelope(sig: fixtureBytes(64, seed: 9), signed: profile.encoded)
        try Data(wire.encoded).write(to: URL(fileURLWithPath: state.directory + "/pqkeys-frame"))
        #expect(state.profileStore().keptPqKeys() == .absent, "a frame of another type")
    }

    @Test func aWriteThatCannotLandKeepsWhatWasHeld() throws {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let path = state.directory + "/pqkeys-frame"
        try FileManager.default.createDirectory(atPath: path + "/in-the-way", withIntermediateDirectories: true)
        let store = state.profileStore()
        #expect(!store.keepPqKeys(pqKeys(version: 42), version: 42))
        #expect(store.lastError?.hasPrefix("cannot write \(path): ") == true, "the path, never the bytes")
        #expect(store.keptPqKeys() == .unreadable && !store.pqKeysFloodPending())
    }

    @Test func aUnitUndoneRestoresOurPqKeysFrame() {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let store = state.profileStore()
        let first = pqKeys(version: 42)
        #expect(store.keepPqKeys(first, version: 42))
        let unit = MemoryTransactor(stores: [store])
        let undone = unit.atomically { () -> Int? in
            store.keepPqKeys(pqKeys(version: 43, seed: 7), version: 43)
            return nil
        }
        #expect(undone == .abandoned)
        #expect(state.profileStore().keptPqKeys() == .kept(WireEnvelope(sig: first.sig, signed: first.signed), version: 42))
    }

    @Test func theForgingStorePassesOurPqKeysThroughAndKeepsNoWrapper() {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let inner = state.profileStore()
        let store = ForgingOwnProfileStore(wrapping: inner)
        let ours = pqKeys(version: 42)
        let kept = KeptPqKeys.kept(WireEnvelope(sig: ours.sig, signed: ours.signed), version: 42)
        #expect(store.keptPqKeys() == .absent && !store.pqKeysFloodPending())
        #expect(store.keepPqKeys(ours, version: 42) && inner.keptPqKeys() == kept && store.keptPqKeys() == kept)
        #expect(store.pqKeysFloodPending() && inner.pqKeysFloodPending())
        #expect(store.clearPqKeysFloodPending(ofVersion: 42) && !inner.pqKeysFloodPending())
        #expect(!store.keepPqKeysWrapper(ours, sentAt: 43, ofVersion: 42), "a store that keeps no wrapper refuses one")
        #expect(store.keptPqKeysWrapper() == .absent && inner.keptPqKeysWrapper() == .absent)
    }
}
