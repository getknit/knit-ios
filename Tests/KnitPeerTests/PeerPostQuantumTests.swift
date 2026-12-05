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
}
