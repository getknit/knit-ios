import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// One attempt at a remnant's owed reset, past its happy path (the `pqxdh` contract, §8, revisions 28 and 29): it waits
/// while this phone is not ready and while our undecryptable floor is unreadable, and toward a peer kept only through a
/// group, past the roster's hour, it is declined uncounted, never handed to the heuristic, and goes once the hour frees.
extension PostQuantumDowngradeEdgeTests {
    private func remnant(_ fixture: EngineFixture) -> (id: String, sentAt: Int64) {
        (id: frameIdOf("remnant"), sentAt: fixture.clock.wallMilliseconds())
    }

    /// Not ready toward the peer, its prekey aged out: one want for its `pqkeys`, and the reset waits for the pin.
    @Test func anOwedResetWaitsWhileWeAreNotReady() throws {
        let (fixture, _) = try locked()
        fixture.clock.advance(PqKeyWants.prekeyMaxAgeMilliseconds + 1)
        let attempt = fixture.engine.sendOwedDowngradeReset(
            to: bob.nodeId, frame: remnant(fixture), remnant: true, counts: false, now: fixture.clock.wallMilliseconds())
        #expect(attempt == .waiting && resetLines(fixture) == 0)
    }

    /// A floor read that fails reads as shut.
    @Test func anUnreadableFloorReadsAsShut() throws {
        let failable = FailableStores()
        let (fixture, _) = try locked(stores: failable.stores)
        failable.ratchet.failsSessions = true
        let attempt = fixture.engine.sendOwedDowngradeReset(
            to: bob.nodeId, frame: remnant(fixture), remnant: true, counts: false, now: fixture.clock.wallMilliseconds())
        failable.ratchet.failsSessions = false
        #expect(attempt == .waiting && resetLines(fixture) == 0)
    }

    /// Bob, kept only through a group: past the roster's four resets in the hour, a remnant's reset is declined and stays
    /// owed, uncounted and never noted as undecryptable; once the hour frees, it goes (blocking finding 1).
    @Test func pastTheRostersHourARemnantsResetIsDeclinedAndGoesOnceTheHourFrees() throws {
        let (fixture, _) = try locked(accepted: false)
        let roster = [alice, bob].map { GroupMember(nodeId: $0.nodeId.string) }
        fixture.stores.groups.save(GroupRecord(id: "g-1", createdBy: alice.nodeId.string, createdAt: 1, roster: roster))
        fixture.stores.conversations.accept("g-1")
        #expect(fixture.engine.readProfileLock(of: bob.nodeId) == .locked, "kept through the group alone")
        let monotonic = fixture.clock.monotonicMilliseconds()
        for _ in 0..<PqRosterResetBudget.perHour {
            fixture.engine.postQuantumState.rosterResets.take(now: monotonic)
        }
        let frame = remnant(fixture)
        let declined = fixture.engine.sendOwedDowngradeReset(
            to: bob.nodeId, frame: frame, remnant: true, counts: false, now: fixture.clock.wallMilliseconds())
        #expect(declined == .declined && resetLines(fixture) == 0)
        #expect(fixture.engine.postQuantumCounts.pqRosterResetsDeclined == 0, "uncounted")
        fixture.clock.advance(3_600_000)
        let sent = fixture.engine.sendOwedDowngradeReset(
            to: bob.nodeId, frame: frame, remnant: true, counts: false, now: fixture.clock.wallMilliseconds())
        #expect(sent == .sent && resetLines(fixture) == 1)
    }
}
