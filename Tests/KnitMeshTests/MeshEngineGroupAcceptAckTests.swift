import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The user's Accept of a group acknowledges the seeds we held while quiet toward their senders (the `quiet-ticks`
/// contract §3, revisions 6 to 8; ADR 2026-12.a4f2; knit-ios #66): each other member's newest held seed, once, and
/// nothing when it can't: the switch off, a group we have left, or a store that fails the read.
@Suite struct MeshEngineGroupAcceptAckTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private let bob = TestPeer(seed: 3)
    private var now: Int64 { EngineFixture.start }

    /// The iPhone with Alice and Bob pinned as Android phones, each having sent us its seed in `group`: two sessions we
    /// answer and never sealed on, so the two acks were held.
    private func seeded(
        _ fixture: EngineFixture, left: Bool = false
    ) throws -> (group: GroupInfo, androids: [AndroidPeer]) {
        let androids = try [alice, bob].map { try AndroidPeer($0) }
        for android in androids {
            try fixture.pin(android)
        }
        let group = fixture.holdGroup(with: [alice, bob], left: left)
        for (index, android) in androids.enumerated() {
            let seed = try GroupFormAuthor(android, in: group.id).seedDm(
                to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("seed-\(index)"), sentAt: now)
            fixture.deliver(seed, from: android)
        }
        return (group, androids)
    }

    private func acks(_ fixture: EngineFixture, to android: AndroidPeer) -> Int {
        fixture.controls(to: android).count { $0.ctl == MessageContent.Control.groupKeyAck }
    }

    @Test func anAcceptAcksEachQuietMembersSeedOnce() throws {
        let fixture = try EngineFixture.ratcheting(me)
        let (group, androids) = try seeded(fixture)
        #expect(androids.allSatisfy { acks(fixture, to: $0) == 0 }, "both held while quiet")
        fixture.engine.accept(group.id)
        #expect(androids.allSatisfy { acks(fixture, to: $0) == 1 }, "one ack each, at once")
    }

    @Test func aGroupWeLeftAcksNothing() throws {
        let fixture = try EngineFixture.ratcheting(me)
        let (group, androids) = try seeded(fixture, left: true)
        fixture.engine.accept(group.id)
        #expect(androids.allSatisfy { acks(fixture, to: $0) == 0 })
    }

    @Test func aReadTheStoreFailsAcksNothingAndIsLogged() throws {
        let refusing = RefusingGroupRatchetStore()
        let stores = MeshStores.inMemory().replacing(groupRatchet: refusing, transactor: refusing.transactor)
        let fixture = try EngineFixture.ratcheting(me, stores: stores)
        let (group, androids) = try seeded(fixture)
        refusing.refuse(.reads)
        fixture.engine.accept(group.id)
        refusing.refuse([])
        #expect(androids.allSatisfy { acks(fixture, to: $0) == 0 })
        #expect(fixture.log.all.contains { $0.contains("mesh no seed acks on accepting \(group.id): a store failed") })
    }

    @Test func withTheSwitchOffAnAcceptReadsNoRatchetTables() throws {
        let fixture = try EngineFixture.ratcheting(me, configuration: MeshConfiguration(ratchet: false))
        let group = fixture.holdGroup(with: [alice, bob])
        fixture.engine.accept(group.id)
        #expect(fixture.transport.written(.chat).isEmpty)
    }
}
