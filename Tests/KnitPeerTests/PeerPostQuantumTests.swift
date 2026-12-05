import Foundation
import KnitCrypto
import KnitPeer
import Testing

/// `knit-peer`'s post-quantum switch (the `pqxdh` contract, §2): off unless `--pq`, and `--no-pq`, which plays an iPhone
/// on iOS 18 to 25 in trial T5, is still taken.
@Suite struct PeerPostQuantumTests {
    private let home = ["HOME": "/home/tester"]

    private func run(_ arguments: [String]) throws -> RunOptions {
        guard case .run(let options) = try PeerCommand.parse(arguments, environment: home) else {
            throw UsageError.missing("run")
        }
        return options
    }

    @Test func postQuantumIsOffUnlessTurnedOn() throws {
        #expect(try !run([]).postQuantum)
        #expect(try run(["--pq"]).postQuantum)
        #expect(try run(["run", "--name", "Peer", "--pq", "--feed", "pace"]).postQuantum)
        #expect(try !run(["--no-pq"]).postQuantum)
        #expect(try run(["--pq"]).ratchet, "the ratchet stays on beside it")
        #expect(throws: UsageError.invalid(flag: "--pq", value: "--no-pq")) {
            try PeerCommand.parse(["--pq", "--no-pq"], environment: home)
        }
        #expect(PeerCommand.usage.contains("[--pq | --no-pq]"))
    }

    /// Post-quantum on implies the ratchet on (the `pqxdh` contract, §2): `--pq` refuses `--no-ratchet`, either way round.
    @Test func postQuantumRefusesTheRatchetOff() throws {
        for arguments in [["--pq", "--no-ratchet"], ["--no-ratchet", "--pq"]] {
            #expect(throws: UsageError.invalid(flag: "--pq", value: "--no-ratchet")) {
                try PeerCommand.parse(arguments, environment: home)
            }
        }
        #expect(try !run(["--no-ratchet", "--no-pq"]).ratchet, "a peer from before both is still one")
    }

    /// Once the identity in the state directory has published, a start with `--no-ratchet` is refused: peers hold its
    /// post-quantum keys pinned (contract §2). Before that it runs with no prekeys, as a build from before the ratchet.
    @Test func noRatchetIsRefusedOnceTheIdentityPublished() throws {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let keys = try state.loadIdentity().keys
        #expect(try state.ratchetPrekeys(for: keys, ratchet: false, gate: .system) == nil)
        var ring = try state.loadPrekeys(for: keys)
        try ring.recordPqPublished(1)
        #expect(throws: PeerState.StartRefusal.ratchetOffAfterPublishing) {
            try state.ratchetPrekeys(for: keys, ratchet: false, gate: .system)
        }
        #expect(try state.ratchetPrekeys(for: keys, ratchet: true, gate: .system)?.pqPublished == .version(1))
    }

    /// An identity item that cannot be read refuses the start either way, since it cannot say whether the identity published,
    /// and says why by its path alone.
    @Test func anUnreadableIdentityItemRefusesTheStart() throws {
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let keys = try state.loadIdentity().keys
        let path = state.directory + "/identity"
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let refusal = PeerState.StartRefusal.store(.unavailable("cannot read \(path)"))
        for ratchet in [true, false] {
            #expect(throws: refusal) {
                try state.ratchetPrekeys(for: keys, ratchet: ratchet, gate: .system)
            }
        }
        #expect(refusal.description == "cannot load the prekeys: \(SecretStoreError.unavailable("cannot read \(path)"))")
        #expect(state.avatarPath == state.directory + "/avatar.jpg", "the photo beside the identity")
    }
}
