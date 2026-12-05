import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The 60 s re-offer runs the `pqkeys` asks with each want's own cooldown and backoff intact (the `pqxdh` contract, §5;
/// Android's mesh lab found its re-offer waived both): one neighbour at a time, never every neighbour, and fewer asks as
/// the cooldown doubles to its 15 minutes.
@Suite struct MeshEnginePqAskPaceTests {
    private let alice = TestPeer(seed: 1)
    private let paul = TestPeer(seed: 5)
    private let holders = (20..<24).map { TestPeer(seed: $0) }
    private let minute: Int64 = 60_000

    @Test func theReofferKeepsEachWantsCooldownAndAsksOneNeighbourAtATime() throws {
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        alices.stores.conversations.accept(paul.nodeId.string)
        let pq = 0xFFF | Capabilities.pq.rawValue
        let version = EngineFixture.start - minute
        alices.deliver(try paul.profile(publishedAt: version, capabilities: pq, pqv: version), from: paul)
        for holder in holders {
            alices.deliver(try holder.profile(publishedAt: version, capabilities: pq, pqv: version), from: holder)
            alices.link(holder)
        }
        alices.transport.clear()
        var passes: [[NodeId]] = []
        for _ in 0..<60 {
            let mark = alices.transport.written.count
            alices.advance(minute)
            let asked = alices.transport.written.dropFirst(mark).filter { written in
                written.envelope.type == .keyRequest
                    && ((try? KeyRequestContent(decoding: written.envelope.payload))?.pq ?? []).contains { $0.nodeId == paul.nodeId.string }
            }
            passes.append(asked.compactMap(\.to))
        }
        #expect(passes.allSatisfy { $0.count <= 1 }, "one neighbour a pass, never all \(holders.count): \(passes)")
        let asks = passes.count { !$0.isEmpty }
        #expect(asks >= 4 && asks <= 9, "the cooldown doubles to 15 minutes over the hour's 60 passes: \(asks) asks")
        // The gaps between asks double, then hold at the 15-minute cap: the last two are equal, and about 15 passes.
        let minutes = passes.indices.filter { !passes[$0].isEmpty }
        let gaps = zip(minutes.dropFirst(), minutes).map { $0 - $1 }
        #expect(gaps.count >= 3 && gaps.suffix(2).allSatisfy { (15...16).contains($0) }, "capped at 15 minutes: \(gaps)")
        #expect(gaps == gaps.sorted(), "the gaps never shrink: \(gaps)")
    }
}
