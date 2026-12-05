import KnitCrypto
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// Carol's post-quantum frames in `ios-emitted-v1.json` (``EmittedPqFrames``, the `pqxdh` contract, "Vectors"): the committed
/// ones are what this build makes, each DM byte for byte from the section's recorded draws, and the checks can fail.
extension EmittedVectorTests {
    @Test(.disabled(if: VectorFile.writing), .enabled(if: PostQuantumGate.system.isAvailable(), "ML-KEM needs iOS 26 or macOS 26"))
    func theCommittedPostQuantumFramesAreCurrent() throws {
        let committed = try #require(EmittedVectors.committed, "run the tests with KNIT_WRITE_VECTORS=1 to write the file")
        let section = try #require(committed.pq, "run the tests with KNIT_WRITE_VECTORS=1 to write the pq section")
        let carol = try carol()
        let alice = try keyed("alice")
        let frames = EmittedPqFrames.self
        let pqKeys = try #require(committed.frames[frames.pqKeys])
        let profile = try #require(committed.frames[frames.profile])
        #expect(frames.isCurrentPqKeys(pqKeys.wire, carol: carol), "\(frames.pqKeys) \(Self.stale)")
        #expect(frames.isCurrentProfile(profile.wire, carol: carol), "\(frames.profile) \(Self.stale)")
        #expect(try frames.isCurrent(section, frames: committed.frames, carol: carol, alice: alice), "the pq exchanges \(Self.stale)")
        let rebuilt = try frames.vectors(carol: carol, alice: alice, committed: committed)
        #expect(rebuilt.section == section, "the pq section \(Self.stale)")
        for (name, entry) in rebuilt.frames {
            #expect(committed.frames[name] == entry, "\(name) \(Self.stale)")
        }
    }

    /// Each check refuses what is not its frame, and a DM sealed from another recorded encapsulation is not current.
    @Test(.enabled(if: PostQuantumGate.system.isAvailable(), "ML-KEM needs iOS 26 or macOS 26"))
    func thePostQuantumChecksTellACurrentFrameFromAStaleOne() throws {
        let carol = try carol()
        let alice = try keyed("alice")
        let frames = EmittedPqFrames.self
        let built = try frames.vectors(carol: carol, alice: alice, committed: nil)
        let pqKeys = try #require(built.frames[frames.pqKeys]?.wire)
        let profile = try #require(built.frames[frames.profile]?.wire)
        #expect(frames.isCurrentPqKeys(pqKeys, carol: carol) && frames.isCurrentProfile(profile, carol: carol))
        #expect(!frames.isCurrentPqKeys(profile, carol: carol) && !frames.isCurrentProfile(pqKeys, carol: carol))
        #expect(!frames.isCurrentPqKeys(pqKeys, carol: alice), "another sender's keys")
        #expect(try frames.isCurrent(built.section, frames: built.frames, carol: carol, alice: alice))
        // A second build encapsulates afresh: its frames are not the first's.
        let again = try frames.vectors(carol: carol, alice: alice, committed: nil)
        #expect(try !frames.isCurrent(built.section, frames: again.frames, carol: carol, alice: alice))
        let initHex = try #require(built.frames[frames.carolInit]?.wire)
        let answerHex = try #require(built.frames[frames.carolAnswer]?.wire)
        let initWire = try #require(Hex.decode(initHex))
        let answerWire = try #require(Hex.decode(answerHex))
        let sizes = (try WireEnvelope(decoding: initWire).signed.count, try WireEnvelope(decoding: answerWire).signed.count)
        #expect(sizes.0 > 1800 && sizes.1 < 400, "a v4 init carries the 1,568-byte ciphertext, the v3 answer none")
    }
}
