import Foundation
import KnitCrypto
import KnitMesh
import KnitPeer
import KnitStore
import KnitWire
import Testing

/// `knit-peer`'s post-quantum switch (the `pqxdh` contract, §2): on by default beside the ratchet since the paired change's
/// interop run passed (revision 35), `--pq` still taken, and `--no-pq`, which plays an iPhone on iOS 18 to 25 in trial T5.
@Suite struct PeerPostQuantumTests {
    private let home = ["HOME": "/home/tester"]

    private func run(_ arguments: [String]) throws -> RunOptions {
        guard case .run(let options) = try PeerCommand.parse(arguments, environment: home) else {
            throw UsageError.missing("run")
        }
        return options
    }

    @Test func postQuantumIsOnUnlessTurnedOff() throws {
        #expect(try run([]).postQuantum && run([]).ratchet, "the default, beside the ratchet")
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
        let noRatchet = try run(["--no-ratchet"])
        #expect(!noRatchet.ratchet && !noRatchet.postQuantum, "--no-ratchet alone takes post-quantum's default off with it")
    }

    /// A node built as `knit-peer run` builds it from the default options, which stand for the default build since the flip:
    /// with the gate open it signs `CAP_PQ` and `pqv` into its profile and keeps the `pqkeys` frame it published; with the
    /// gate shut, an iPhone below iOS 26, it stays classical, its ratchet bits and prekey as before, with no KEM prekey,
    /// no bit and no frame (the `pqxdh` contract, §2).
    @Test(arguments: [true, false])
    func aDefaultNodePublishesPostQuantumOnlyWhereTheGateIsOpen(gateOpen: Bool) async throws {
        let options = try run([])
        let state = PeerState(directory: temporaryStateDirectory())
        defer { try? FileManager.default.removeItem(atPath: state.directory) }
        let keys = try state.loadIdentity().keys
        let gate = PostQuantumGate { gateOpen }
        let stores = MeshStores.inMemory(ownProfileStore: state.profileStore())
        let node = PeerNode(
            identity: keys,
            prekeys: try state.ratchetPrekeys(for: keys, ratchet: options.ratchet, gate: gate),
            ratchet: options.ratchet,
            postQuantum: options.postQuantum,
            postQuantumGate: gate,
            stores: stores,
            radio: PeerRadio(),
            radioProfile: "android",
            clock: StillClock(),
            random: CountingGenerator(),
            log: SilentLog()
        ) { _ in
            // Nothing reads the lines.
        }
        await node.start(name: "Peer")
        let published = await waitUntil {
            stores.ownProfile.load().capabilities != nil && (!gateOpen || stores.ownProfile.keptPqKeys() != .absent)
        }
        try #require(published, "the start published")
        let own = stores.ownProfile.load()
        let capabilities = try #require(own.capabilities)
        #expect(capabilities.isSuperset(of: .ratchetSuite) && own.prekeyId != nil, "the ratchet either way")
        #expect(capabilities.contains(.pq) == gateOpen, "\(capabilities)")
        if gateOpen {
            if case .kept(_, let version) = stores.ownProfile.keptPqKeys() {
                #expect(own.pqv == version, "the profile names the frame it kept")
            } else {
                Issue.record("no pqkeys frame kept")
            }
            #expect(try state.loadPrekeys(for: keys).kemPrekeys.count == 1)
        } else {
            #expect(stores.ownProfile.keptPqKeys() == .absent && own.pqv == nil)
            #expect(try state.loadPrekeys(for: keys, postQuantumGate: PostQuantumGate { true }).kemPrekeys.isEmpty, "none minted")
        }
        await node.stop()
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
