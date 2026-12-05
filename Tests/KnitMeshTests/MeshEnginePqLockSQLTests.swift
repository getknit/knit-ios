import Foundation
// swiftlint:disable:next seam_grdb - these tests break the database by hand, to drive SQLPeerStore's own reads and guards
import GRDB
import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh
@testable import KnitStoreSQL

/// The lock and step 4's re-pin over the database (the `pqxdh` contract, §4 and §8, revision 10): the re-pin's `noKemHeld`
/// read through `SQLPeerStore`, a keep-set read that fails writing nothing, and a downgraded peer's profile clearing its
/// pins at a stranger's and never at a contact's.
@Suite struct MeshEnginePqLockSQLTests {
    private let alice = TestPeer(seed: 1)
    private let bob = TestPeer(seed: 2)

    /// Every store in one database in memory, whose errors are collected rather than failing the test: a test here breaks
    /// a table on purpose.
    private final class SQLRig {
        let database: KnitDatabase
        let stores: MeshStores
        let directory: URL

        init() throws {
            directory = scratchDirectory("pq-lock-sql")
            database = try KnitDatabase.inMemory { _ in
                // A broken table's reports are expected.
            }
            stores = MeshStores(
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
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test func aFrameAtTheWatermarkRepinsOverTheDatabaseOnlyWithNoKemPrekeyHeld() throws {
        let rig = try SQLRig()
        let alices = try EngineFixture.postQuantum(alice, stores: rig.stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        try alices.pin(bob)
        alices.stores.conversations.accept(bob.nodeId.string) // In the keep set, so no churn limit stands in the way.
        let now = alices.clock.wallMilliseconds()
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("first"), sentAt: now), from: bob)
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("equal"), sentAt: now, kemId: 2, kemSeed: 5), from: bob)
        #expect(alices.postQuantum(of: bob)?.kem?.id == 1, "ignored while a prekey is held")
        try rig.database.writer.write { db in
            try db.execute(sql: "UPDATE peers SET pqKemPub = NULL WHERE nodeId = ?", arguments: [StoredText.bytes(bob.nodeId.string)])
        }
        #expect(alices.postQuantum(of: bob)?.kem == nil)
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("repin"), sentAt: now, kemId: 2, kemSeed: 5), from: bob)
        let held = try #require(alices.postQuantum(of: bob))
        #expect(held.kem?.id == 2 && held.version == now, "re-pinned at the same version")
    }

    /// An accepted contact's profile whose keep-set read fails, here the block list's table gone, writes nothing: no lock is
    /// ever taken for none.
    @Test func aContactsProfileWhoseKeepSetReadFailsWritesNothing() throws {
        let rig = try SQLRig()
        let alices = try EngineFixture.postQuantum(alice, stores: rig.stores, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        alices.stores.conversations.accept(bob.nodeId.string)
        let now = alices.clock.wallMilliseconds()
        let bits = Capabilities.local.union(.pq).rawValue
        alices.deliver(
            try bob.profile(version: now, publishedAt: now, capabilities: bits, prekey: try bob.prekey(id: 1), pqv: now), from: bob)
        alices.deliver(try bob.pqKeys(version: now, id: frameIdOf("pq"), sentAt: now), from: bob)
        let before = try #require(rig.stores.peers.peer(bob.nodeId))
        try rig.database.writer.write { db in try db.execute(sql: "DROP TABLE blocked_nodes") }
        alices.deliver(try bob.profile(name: "Changed", version: now + 10, publishedAt: now + 10, capabilities: 0xF), from: bob)
        #expect(rig.stores.peers.peer(bob.nodeId) == before)
    }

    /// Bob, post-quantum and the ratchet on, is pinned by Alice; then a debug downgrade (an OS without post-quantum, so no
    /// kept mode holds the ratchet on) turns his ratchet off and republishes. A stranger's row loses its bits and prekey and
    /// keeps `pqCapable`; a contact's keeps them all (revision 10).
    @Test(arguments: [false, true])
    func aDowngradedPeersProfileClearsItsPinsOnlyAtAStrangers(accepted: Bool) throws {
        let bobKeys = KeptSecretStore(bob.keys.storedForm)
        let bobs = try EngineFixture.postQuantum(bob, keychain: bobKeys, seed: 8)
        bobs.engine.updateProfile(name: "Bob", status: "", openToChat: false)
        let alices = try EngineFixture.postQuantum(alice, keychain: KeptSecretStore(alice.keys.storedForm), seed: 7)
        if accepted {
            alices.stores.conversations.accept(bob.nodeId.string)
        }
        try alices.pinPostQuantum(of: bobs)
        let pinned = try #require(alices.stores.peers.peer(bob.nodeId))
        #expect(Capabilities(rawValue: pinned.capabilities ?? 0).isSuperset(of: .ratchetSuite) && pinned.prekey != nil)
        bobs.clock.advance(minuteMilliseconds)
        let downgraded = MeshConfiguration(ratchet: false, postQuantumGate: .unavailable)
        let olds = try EngineFixture.ratcheting(bob, stores: bobs.stores, keychain: bobKeys, configuration: downgraded, seed: 9)
        #expect(!olds.engine.configuration.ratchet)
        alices.deliver(try olds.ownProfileFrame(), from: bob)
        let row = try #require(alices.stores.peers.peer(bob.nodeId))
        let hasBits = Capabilities(rawValue: row.capabilities ?? 0).isSuperset(of: .ratchetSuite)
        #expect(hasBits == accepted && (row.prekey != nil) == accepted)
        #expect(alices.postQuantum(of: bob)?.capable == true && alices.postQuantum(of: bob)?.isPinned == true)
    }

    private let minuteMilliseconds: Int64 = 60_000
}
