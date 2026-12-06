import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// What a `keyreq`'s `pq` draws from a holder (the `pqxdh` contract, §5, "The answer"; ADR 2026-12.w2fp, phase 2b): only
/// frames held at the version wanted, byte for byte and point to point, within the door's cap and the answer budget, whose
/// keep-set askers each have a bucket and whose strangers share one; and nothing asked onward or remembered.
@Suite struct PqKeyAnswerTests {
    private let me = fixtureNodeId(1)
    private let asker = fixtureNodeId(2)
    private let second = fixtureNodeId(3)

    /// The `n`th of many distinct node ids.
    private func nodeId(_ n: Int) -> NodeId {
        guard let id = NodeId(bytes: [0xEF, UInt8(n >> 8), UInt8(n & 0xFF)] + Array(repeating: 0, count: 13)) else {
            fatalError("any 16 bytes are a node id")
        }
        return id
    }

    /// A kept `pqkeys` frame of about 9 kB at `version`, its signature naming `seed`.
    private func frame(_ seed: Int, version: Int64 = 100, bytes: Int = 9000) -> StoredPqKeysFrame {
        StoredPqKeysFrame(
            frame: WireEnvelope(
                relay: false, sig: Array(repeating: UInt8(seed & 0xFF), count: 64), signed: Array(repeating: 7, count: bytes)),
            version: version)
    }

    private func wants(_ ids: [NodeId], version: Int64 = 100) -> [PqWant] {
        ids.map { PqWant(nodeId: $0.string, version: version) }
    }

    @Test func aHolderServesOnlyAtTheVersionWantedOrAboveByteForByte() {
        var exchange = KeyExchange()
        let held = [nodeId(1): frame(1, version: 99), nodeId(2): frame(2, version: 100), nodeId(3): frame(3, version: 101)]
        let answer = exchange.onPqRequest(
            wants([nodeId(1), nodeId(2), nodeId(3), nodeId(4)]),
            from: asker,
            kept: true,
            now: 0,
            held: { held[$0] },
            crossed: { _ in false }
        )
        let served = [held[nodeId(2)], held[nodeId(3)]].compactMap(\.self).map { kept in
            WireEnvelope(relay: false, sig: kept.frame.sig, signed: kept.frame.signed)
        }
        #expect(answer.serve == served)
        #expect(answer.skipped == 0 && answer.crossed == 0 && answer.oversize == 0)
    }

    @Test func aFrameOverTheCapOrAlreadyAcrossTheLinkIsNeitherServedNorCharged() throws {
        var exchange = KeyExchange()
        let big = frame(1, bytes: PqKeysContent.maxSignedBytes + 1)
        let crossedFrame = frame(2)
        let key = try #require(FrameKey.ofSigned(crossedFrame.frame))
        let held = [nodeId(1): big, nodeId(2): crossedFrame]
        let answer = exchange.onPqRequest(
            wants([nodeId(1), nodeId(2)]), from: asker, kept: false, now: 0, held: { held[$0] }, crossed: { $0 == key })
        #expect(answer.serve.isEmpty && answer.oversize == 1 && answer.crossed == 1 && answer.skipped == 0)
    }

    /// A fork's `keyreq` with 32 `pq` ids it knows we hold, and more past the cap: its own stranger's bucket buys about two
    /// frames in a burst (revision 37), no profile want of ours goes or is asked on, and nothing is wanted for what we lack.
    @Test func aForksThirtyTwoWantsBuyAboutTwoFramesAndTouchNoProfileWant() {
        var exchange = KeyExchange()
        let profileWant = nodeId(900)
        let wanted = exchange.want(profileWant, me: me, now: 0)
        #expect(wanted)
        var held: [NodeId: StoredPqKeysFrame] = [:]
        for n in 0..<40 {
            held[nodeId(n)] = frame(n)
        }
        let request = KeyRequestContent(nodeIds: [], pq: wants((0..<40).map(nodeId)))
        let decoded = try? KeyRequestContent(decoding: request.encoded)
        let pq = decoded?.pq ?? []
        #expect(pq.count == KeyRequestContent.maxPqWants, "a reader keeps 32")
        let answer = exchange.onPqRequest(pq, from: asker, kept: false, now: 0, held: { held[$0] }, crossed: { _ in false })
        #expect((1...2).contains(answer.serve.count), "about two 9 kB frames in its own burst: \(answer.serve.count)")
        #expect(answer.serve.count + answer.skipped == KeyRequestContent.maxPqWants)
        #expect(exchange.missingIds == [profileWant], "the profile want stands, and nothing else is wanted")
        #expect(exchange.pqWants.peers.isEmpty, "nothing is remembered for an asker")
    }

    /// A keep-set asker is charged a bucket of its own; a stranger a bucket of its own and one all strangers share (the
    /// `pqxdh` contract, §5, revision 37), so one noisy stranger cannot starve the rest, and a crowd of them buys no more
    /// than the shared bucket.
    @Test func eachKeepSetAskerHasItsOwnBucketAndStrangersTheirOwnAndAShared() {
        var budget = PqKeyAnswerBudget()
        let frameBytes = 9000
        func burst(_ peer: NodeId, kept: Bool, now: Int64) -> Int {
            (0..<20).count { _ in budget.charge(frameBytes, to: peer, kept: kept, now: now) }
        }
        let perBurst = burst(asker, kept: true, now: 0)
        let secondKept = burst(second, kept: true, now: 0)
        let strangers = (1...6).map { burst(nodeId($0), kept: false, now: 0) }
        let contact = burst(nodeId(9), kept: true, now: 0)
        // The shared bucket's debt repaid, a stranger served before is held to its own bucket's refill.
        let refill = Int64(PqKeyAnswerBudget.burstBytes / PqKeyAnswerBudget.refillBytesPerSecond) * 1000
        let refilled = burst(nodeId(7), kept: false, now: refill)
        #expect(perBurst == 5, "40 KiB on debt: five 9 kB frames")
        #expect(secondKept == perBurst, "another keep-set asker has its own")
        #expect(strangers == [2, 2, 1, 0, 0, 0], "10 KiB each on debt, until the shared 40 KiB is spent")
        #expect(contact == perBurst, "and a contact is not starved by them")
        #expect(refilled > 0)
    }

    @Test func theProfilesBudgetKeepsItsNumbers() {
        #expect(KeyExchange.answerBurstBytes == 262_144 && KeyExchange.answerRefillBytesPerSecond == 8192)
    }
}
