import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// The local-epoch sweep while a previous root drains, over every store kind (the `pqxdh` contract, §9, revisions 22 and
/// 25, F3): the store reads the drain off the session row, retires nothing as acked past until it ends, and then does.
@Suite struct RatchetStoreDrainTests {
    private static let now: Int64 = 1_700_000_000_000
    /// Just past the 48 h retention windows.
    private static let stale: Int64 = 49 * 60 * 60_000
    private let peer = fixtureNodeId(1)

    @Test(arguments: RepositoryKind.allCases)
    func whileAPreviousRootDrainsTheSweepRetiresNothingAsAckedPast(kind: RepositoryKind) throws {
        let ratchet = try kind.make().ratchet
        let draining = RatchetSessionRecord(
            peerId: peer,
            confirmed: true,
            weAreInitiator: true,
            root: [UInt8](repeating: 1, count: 32),
            prevRoot: [UInt8](repeating: 9, count: 32),
            prevRootExpiresAt: Self.now + 1,
            establishedAt: Self.now,
            sendEpoch: 6,
            sendEpochPub: [UInt8](repeating: 2, count: 32),
            sendChainKey: [UInt8](repeating: 3, count: 32),
            sendEpochStartedAt: Self.now,
            highestPeAcked: 6
        )
        ratchet.upsertSession(draining)
        for epoch in 1...6 {
            let key = [UInt8](repeating: UInt8(epoch), count: 32)
            let record = RatchetLocalEpochRecord(epoch: epoch, privateKey: key, publicKey: key, createdAt: Self.now - Self.stale)
            ratchet.commitSend(draining, newLocalEpoch: record)
        }

        ratchet.sweep(now: Self.now)
        #expect(ratchet.localEpochPrivateKey(peer, epoch: 1) != nil, "held while the old root drains")

        ratchet.sweep(now: Self.now + 1)
        #expect(ratchet.localEpochPrivateKey(peer, epoch: 1) == nil, "the drain over")
        #expect(ratchet.localEpochPrivateKey(peer, epoch: 4) != nil, "the newest three stay")
    }
}
