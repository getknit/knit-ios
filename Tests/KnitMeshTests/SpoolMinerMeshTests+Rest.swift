import Foundation
import KnitCrypto
import KnitStore
import KnitStoreSQL
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

// The miner across a relaunch (ADR 2026-11.adrq, G6a), here so `SpoolMinerMeshTests` stays small: Bob's stores are SQL
// over a database file, and two or three `Mesh`es over it in turn, each on a clock whose monotonic time starts again at 0
// while the wall clock carries on, at another minute within the hour.

extension SpoolMinerMeshTests {
    /// A lab whose Bob keeps every store in a database file, the database, and the file's directory, which the caller removes.
    private struct SQLLab {
        let lab: SpoolLab
        let database: KnitDatabase
        let directory: URL
    }

    private static func sqlLab() throws -> SQLLab {
        let directory = scratchDirectory("spool-miner")
        let database = try KnitDatabase.open(in: directory) { error in Issue.record("the database failed: \(error)") }
        let stores = MeshStores(
            custody: SQLCustodyStore(database),
            peers: SQLPeerStore(database),
            messages: SQLMessageStore(database),
            conversations: SQLConversationStore(database),
            blocks: SQLBlockStore(database),
            groups: SQLGroupStore(database),
            ownProfile: SQLOwnProfileStore(database),
            blobs: try SQLBlobStore(database, directory: directory.appending(path: "blobs", directoryHint: .isDirectory)),
            ratchet: SQLRatchetStore(database),
            groupRatchet: SQLGroupRatchetStore(database),
            groupRoots: SQLGroupRootStore(database),
            presenceKeys: SQLPresenceKeyStore(database),
            spoolMiner: SQLSpoolMinerStore(database),
            contactRequests: SQLContactRequestStore(database),
            intros: SQLIntroStore(database),
            transactor: database
        )
        return SQLLab(lab: try SpoolEngineLabTests.greeted(bobStores: stores), database: database, directory: directory)
    }

    /// The rig a relaunch makes over `lab`: its monotonic clock from 0, its wall clock `wallLater` past `before`'s, a fresh
    /// spool asking 8 bits, and Bob's searches held by `runner`.
    private static func relaunch(
        _ lab: SpoolLab, after before: SpoolMeshRig, wallLater: Int64, runner: FakeStampRunner
    ) async throws -> SpoolMeshRig {
        let wall = before.clock.wallMilliseconds() + wallLater
        let clock = ManualClock(wall: wall, monotonic: 0)
        return try await SpoolMeshRig.make(
            lab, nodes: [0, 1], spool: FakeSpool(powBits: 8, now: wall), runners: [FakeStampRunner(), runner], clock: clock)
    }

    private static func count(_ rig: SpoolMeshRig, _ word: String) async -> Int {
        await rig[1].spoolStatus.counts[word] ?? 0
    }

    /// A mesh spends and finds; a new mesh over the same file answers from the cache with no run, its spend carried.
    @Test func aRelaunchAnswersFromTheCacheAndCarriesTheSpend() async throws {
        let made = try Self.sqlLab()
        let lab = made.lab
        defer { try? FileManager.default.removeItem(at: made.directory) }
        let bob = FakeStampRunner()
        let first = try await SpoolMeshRig.make(
            lab, nodes: [0, 1], spool: FakeSpool(powBits: 8, now: lab[0].clock.wallMilliseconds()), runners: [FakeStampRunner(), bob])
        await first.run(2)
        #expect(bob.held.count == 1, "bob's spool asked a stamp")
        bob.release()
        await first.until { await first[1].spool.miner.running == nil }
        await first.run(2)
        let spent = await Self.count(first, "minerSpent")
        let found = await Self.count(first, "minerFound")
        #expect(spent > 0 && found == 1)
        let again = FakeStampRunner()
        let second = try await Self.relaunch(lab, after: first, wallLater: 7 * 60_000 + 13_000, runner: again)
        await second.run(2)
        let (runs, fromCache, carried) = (
            await Self.count(second, "minerRuns"), await Self.count(second, "minerFromCache"), await Self.count(second, "minerSpent")
        )
        #expect(again.started.isEmpty && runs == 0, "no search ran")
        #expect(fromCache >= 1 && carried == spent)
        let scope = try #require(await second[1].spoolScopes.first)
        let stamps = second.net.sent(by: 1).flatMap { record -> [PowStamp] in
            guard case .sub(let sub) = record else {
                return []
            }
            return sub.subs.filter { $0.scope == scope.bytes }.compactMap(\.pow)
        }
        #expect(!stamps.isEmpty && stamps.allSatisfy { SpoolPow.verify(scopeId: scope.bytes, day: $0.day, n: $0.counter, bits: 8) })
        #expect(second.spool.scopes[scope] != nil, "the new spool took the stamp")
    }

    /// A run killed before its result lands, twice: each launch's reservation is on disk before the runner holds the job,
    /// so the third launch finds the peer's share full and refuses a whole search, where nothing persisted at the end
    /// would let every relaunch mine again from 0.
    @Test func aRunKilledMidSearchStaysChargedAndTheThirdLaunchRefusesAFullSearch() async throws {
        let made = try Self.sqlLab()
        let (lab, database) = (made.lab, made.database)
        defer { try? FileManager.default.removeItem(at: made.directory) }
        let store = SQLSpoolMinerStore(database)
        let alice = SpoolEngineLabTests.alice.nodeId
        let peerSpend = { store.spendRows().filter { $0.code == 2 && $0.key == alice.bytes }.reduce(Int64(0)) { $0 + $1.spent } }
        let bob = FakeStampRunner()
        let first = try await SpoolMeshRig.make(
            lab, nodes: [0, 1], spool: FakeSpool(powBits: 8, now: lab[0].clock.wallMilliseconds()), runners: [FakeStampRunner(), bob])
        await first.run(2)
        #expect(bob.held.count == 1 && peerSpend() == SpoolPow.maxTries, "reserved before the runner held it")
        #expect((await Self.count(first, "minerSpent")) == 0, "in memory it charges at the end")
        // The process dies with the job held: its result never lands.
        let next = FakeStampRunner()
        let second = try await Self.relaunch(lab, after: first, wallLater: 3 * 60_000, runner: next)
        await second.run(2)
        #expect((await Self.count(second, "minerSpent")) == Int(SpoolPow.maxTries), "the reservation binds the next launch")
        #expect(next.held.count == 1 && next.held.first?.from == 0 && peerSpend() == 2 * SpoolPow.maxTries)
        let last = FakeStampRunner()
        let third = try await Self.relaunch(lab, after: second, wallLater: 3 * 60_000, runner: last)
        await third.run(2)
        #expect(last.started.isEmpty, "the peer's share holds no third search")
        let (refused, kept) = (await Self.count(third, "minerOverPeerShare"), await Self.count(third, "minerSpent"))
        #expect(refused >= 1 && kept == 2 * Int(SpoolPow.maxTries))
    }

    /// A search stopped by a pause leaves its counter on disk with its spend settled to what it tried; the next launch
    /// resumes from that counter.
    @Test func aStoppedSearchResumesFromItsCounterAfterARelaunch() async throws {
        let made = try Self.sqlLab()
        let (lab, database) = (made.lab, made.database)
        defer { try? FileManager.default.removeItem(at: made.directory) }
        let bob = FakeStampRunner()
        let first = try await SpoolMeshRig.make(
            lab, nodes: [0, 1], spool: FakeSpool(powBits: 8, now: lab[0].clock.wallMilliseconds()), runners: [FakeStampRunner(), bob])
        await first.run(2)
        let job = try #require(bob.held.first)
        await first[1].pauseSpool()
        bob.release(.cancelled(tried: 65_536))
        await first.until { await first[1].spool.miner.running == nil }
        #expect((await Self.count(first, "minerStopped")) == 1)
        let engineSpend = SQLSpoolMinerStore(database).spendRows().filter { $0.code == 0 }.map(\.spent)
        #expect(engineSpend == [65_536], "the reservation settled down to what the search tried")
        let next = FakeStampRunner()
        let second = try await Self.relaunch(lab, after: first, wallLater: 11 * 60_000, runner: next)
        await second.run(2)
        let resumed = try #require(next.held.first)
        #expect(resumed.scope == job.scope && resumed.day == job.day && resumed.from == 65_536)
        let (resumes, spent) = (await Self.count(second, "minerResumed"), await Self.count(second, "minerSpent"))
        #expect(resumes == 1 && spent == 65_536)
    }

    /// The plane writes before it hands out actions: a store refusing every reservation's unit means the runner never
    /// receives a start, the failure counts once, and the ask parks the shortest park.
    @Test func aReservationTheStoreRefusesNeverReachesTheRunner() async throws {
        let memory = MeshStores.inMemory()
        let refusing = RefusingMinerLoads(memory.spoolMiner, refusals: 0, unit: memory.transactor, refusesCharges: true)
        let bob = FakeStampRunner()
        let rig = try await SpoolMeshRig.make(
            spool: FakeSpool(powBits: 8, now: EngineFixture.start),
            bobStores: memory.replacing(spoolMiner: refusing),
            runners: [FakeStampRunner(), bob]
        )
        await rig.run(2)
        #expect(bob.started.isEmpty, "no start reached the runner")
        let status = await rig[1].spoolStatus
        #expect(status.counts["minerStoreWriteFailed"] == 1 && status.counts["minerRuns"] == 0)
        let scope = try #require(await rig[1].spoolScopes.first)
        let parked = await rig[1].spool.relays[SpoolMeshRig.relay]?.heal.state(scope)?.parkedUntil
        let now = rig.clock.monotonicMilliseconds()
        #expect(parked.map { $0 > now && $0 <= now + SpoolSession.minParkMilliseconds } == true, "parked the shortest park")
    }

    /// A stop set before the first counter, on a value one bit deeper than a stamp already found, ends at 0 and teaches
    /// nothing: the next launch answers the shallower ask from the cache, with nothing dropped and no run.
    @Test func aStopBeforeTheFirstCounterCostsTheNextLaunchNothing() async throws {
        let made = try Self.sqlLab()
        let lab = made.lab
        defer { try? FileManager.default.removeItem(at: made.directory) }
        let bob = FakeStampRunner()
        let first = try await SpoolMeshRig.make(
            lab, nodes: [0, 1], spool: FakeSpool(powBits: 8, now: lab[0].clock.wallMilliseconds()), runners: [FakeStampRunner(), bob])
        await first.run(2)
        bob.release()
        await first.until { await first[1].spool.miner.running == nil }
        await first.run(2)
        let scope = try #require(await first[1].spoolScopes.first)
        let found = try #require(await first[1].spool.miner.cache.entries.values.compactMap(\.found).first)
        let deeper = found.bits + 1
        try #require(deeper <= SpoolPow.maxBits)
        first.net.withSpool { spool in
            spool.forget(scope)
            spool.powBits = deeper
        }
        await first[1].removeSpoolRelay(SpoolMeshRig.relay)
        first.net.dropAll()
        let url = try #require(SpoolLab.url)
        #expect(await first[1].addSpoolRelay(SpoolMeshRig.relay, url: url))
        await first.run(4)
        let job = try #require(bob.held.first, "a search one bit deeper")
        #expect(job.bits == deeper && job.from == 0)
        await first[1].pauseSpool()
        bob.release()
        await first.until { await first[1].spool.miner.running == nil }
        #expect((await Self.count(first, "minerStopped")) == 1)
        let again = FakeStampRunner()
        let second = try await Self.relaunch(lab, after: first, wallLater: 5 * 60_000, runner: again)
        await second.run(2)
        let (runs, fromCache, dropped) = (
            await Self.count(second, "minerRuns"), await Self.count(second, "minerFromCache"), await Self.count(second, "minerRowsDropped")
        )
        #expect(again.started.isEmpty && runs == 0 && fromCache >= 1 && dropped == 0)
    }
}
