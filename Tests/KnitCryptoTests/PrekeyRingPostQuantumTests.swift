import Foundation
import KnitCrypto
import KnitTestSupport
import KnitWire
import Testing

/// The identity's KEM prekeys and its last published `pqkeys` version, beside the X25519 prekeys in its own item (the
/// `pqxdh` contract, §3): minted in lockstep with a rotation, alone when none is kept, never stalling the X25519 rotation,
/// read and pruned only inside the gate, and kept as stored by every writer that does not mint them.
@Suite(.enabled(if: PostQuantumGate.system.isAvailable()))
struct PrekeyRingPostQuantumTests {
    private let start: Int64 = 1_756_200_000_000
    private let week = PrekeyRing.rotationMilliseconds

    private func keys(_ seed: Int) throws -> IdentityKeys {
        try #require(IdentityKeys(signingSeed: fixtureBytes(32, seed: seed), agreementScalar: fixtureBytes(32, seed: seed + 1)))
    }

    private func entries(_ bytes: [UInt8]?) throws -> [CBOR.Entry] {
        guard case .map(let entries) = try CBOR.decode(try #require(bytes)) else {
            Issue.record("the item is not a map")
            return []
        }
        return entries
    }

    private func value(_ key: String, in bytes: [UInt8]?) throws -> CBOR? {
        try entries(bytes).last { $0.key == .text(key) }?.value
    }

    private func load(_ identity: IdentityKeys, _ store: some SecretStore, gate: PostQuantumGate = .system) throws -> PrekeyRing {
        try PrekeyRing.load(for: identity, from: store, postQuantumGate: gate)
    }

    @Test func aLockstepRotationWritesBothListsInOneWrite() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        #expect(ring.kemPrekeys.isEmpty && ring.pqPublished == .never)
        let rotation = try #require(try ring.rotateIfDue(now: start, postQuantum: true))
        #expect(rotation.prekey.id == 1 && rotation.kemFailure == nil)
        let kem = try #require(rotation.kemPrekey)
        #expect(kem.id == 1 && kem.createdAt == start && kem.seed.count == 64 && kem.publicKey.count == 1568)
        #expect(store.writes == 1, "one write for both")
        #expect(identity.bundle.isValidSignature(kem.signature, for: RatchetCrypto.kemPrekeySigningBytes(id: 1, pub: kem.publicKey)))
        #expect(ring.newestKemPrekey?.id == 1 && ring.kemPrekey(id: 1)?.seed == kem.seed)
        let reread = try load(identity, store)
        #expect(reread.newest?.id == 1)
        #expect(reread.kemPrekey(id: 1)?.publicKey == kem.publicKey)
        #expect(reread.kemPrekey(id: 1)?.signature == kem.signature, "kept from the mint, never signed again")
        #expect("\(kem)" == "KemPrekey(1)", "no seed in a description")
    }

    @Test func aKemPrekeyIsMintedAloneWhenNoneIsKeptAndOnlyThen() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        try ring.rotate(now: start)
        let item = store.contents
        let minted = try #require(try ring.mintKemPrekeyIfNone(now: start + 1))
        #expect(minted.id == 1 && store.writes == 2)
        #expect(try value("prekeys", in: store.contents) == value("prekeys", in: item), "the X25519 list as it was")
        #expect(try ring.mintKemPrekeyIfNone(now: start + 2) == nil)
        #expect(store.writes == 2)
    }

    @Test func todaysRotationKeepsTheNewEntriesAsStored() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        _ = try ring.rotate(now: start, postQuantum: true)
        try ring.recordPqPublished(start)
        let kept = try value("pqPrekeys", in: store.contents)
        // A rotation by today's code path, which knows nothing of them, and one with post-quantum off.
        var today = try load(identity, store)
        try today.rotate(now: start + week)
        _ = try today.rotate(now: start + 2 * week, postQuantum: false)
        #expect(try value("pqPrekeys", in: store.contents) == kept)
        #expect(try value("pqPublished", in: store.contents) == CBOR(start))
        #expect(try load(identity, store).pqPublished == .version(start))
        #expect(try load(identity, store).newest?.id == 3)
    }

    @Test func kemIdsHaveTheirOwnSpaceAndTheNewestFiveAreKept() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        try ring.rotate(now: start)
        try ring.rotate(now: start + week)
        for step in 0..<6 {
            _ = try ring.rotate(now: start + Int64(step + 2) * week, postQuantum: true)
        }
        #expect(ring.newest?.id == 8)
        #expect(ring.kemPrekeys.map(\.id) == [6, 5, 4, 3, 2])
        #expect(try load(identity, store).kemPrekeys.map(\.id) == [6, 5, 4, 3, 2])
    }

    /// The KEM prekey rotates on its own 7-day age (the `pqxdh` contract, §3, revision 37): an X25519 rotation never takes a
    /// younger KEM prekey with it, and one due rides the X25519 rotation's write. The item read back keeps exactly that.
    @Test func theKemPrekeyRotatesOnItsOwnAgeNeverWithAYoungerOne() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        try ring.rotate(now: start)
        // The KEM prekey minted alone, three days after the X25519 one.
        let first = try #require(try ring.mintKemPrekeyIfDue(now: start + 3 * week / 7))
        // A week after the X25519 prekey: its rotation is due, the KEM prekey four days old is not.
        let rotation = try #require(try ring.rotateIfDue(now: start + week, postQuantum: true))
        #expect(rotation.prekey.id == 2 && rotation.kemPrekey == nil && rotation.kemFailure == nil, "the X25519 prekey alone")
        #expect(try load(identity, store).kemPrekeys.map(\.id) == [first.id], "the item keeps the one KEM prekey")
        // A week after the KEM prekey's mint, the heal mints it on its own age.
        #expect(try ring.mintKemPrekeyIfDue(now: start + 10 * week / 7 - 1) == nil)
        #expect(try ring.mintKemPrekeyIfDue(now: start + 10 * week / 7)?.id == 2)
        // Both due together: one write carries both.
        let writes = store.writes
        let both = try #require(try ring.rotateIfDue(now: start + 3 * week, postQuantum: true))
        #expect(both.kemPrekey?.id == 3 && store.writes == writes + 1)
        #expect(try load(identity, store).kemPrekeys.map(\.id) == [3, 2, 1])
        // A reinstall's forced rotation mints both, whatever the KEM prekey's age, as Android's restore does.
        #expect(try ring.rotate(now: start + 3 * week + 1, postQuantum: true).kemPrekey?.id == 4)
    }

    @Test func anEntryThisBuildCannotReadIsKeptAndNeverCounted() throws {
        let identity = try keys(1)
        let foreign = CBOR.map([
            CBOR.Entry(key: .text("id"), value: CBOR(Int64(40))), CBOR.Entry(key: .text("form"), value: .text("a newer build's")),
        ])
        let stored = CBOR.map(try entries(identity.storedForm) + [CBOR.Entry(key: .text("pqPrekeys"), value: .array([foreign]))])
        let store = MemorySecretStore(secret: stored.encoded, refuses: false)
        var ring = try load(identity, store)
        #expect(ring.kemPrekeys.isEmpty)
        let minted = try #require(try ring.mintKemPrekeyIfNone(now: start))
        #expect(minted.id == 41, "above every id stored, read or not")
        guard case .array(let list) = try value("pqPrekeys", in: store.contents) else {
            Issue.record("no list")
            return
        }
        #expect(list.count == 2 && list.last == foreign)
    }

    @Test func aKemListThatIsNotAListNeverStallsTheX25519Rotation() throws {
        let identity = try keys(1)
        let damaged = CBOR.text("not a list")
        let stored = CBOR.map(try entries(identity.storedForm) + [CBOR.Entry(key: .text("pqPrekeys"), value: damaged)])
        let store = MemorySecretStore(secret: stored.encoded, refuses: false)
        var ring = try load(identity, store)
        let rotation = try ring.rotate(now: start, postQuantum: true)
        #expect(rotation.prekey.id == 1 && rotation.kemPrekey == nil)
        #expect(rotation.kemFailure == .unreadableKemPrekeys)
        #expect(try value("pqPrekeys", in: store.contents) == damaged)
        #expect(try load(identity, store).newest?.id == 1)
        #expect(throws: PrekeyRing.Failure.unreadableKemPrekeys) { try ring.mintKemPrekeyIfNone(now: start) }
    }

    @Test func aFailedKemMintRotatesTheX25519PrekeyAlone() throws {
        let shortSeed: @Sendable () -> [UInt8] = { [1, 2, 3] }
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try PrekeyRing.load(for: identity, from: store, kemSeed: shortSeed)
        let rotation = try ring.rotate(now: start, postQuantum: true)
        #expect(rotation.prekey.id == 1 && rotation.kemPrekey == nil)
        #expect(rotation.kemFailure == .postQuantum(.invalidKey))
        #expect(try value("pqPrekeys", in: store.contents) == nil)
        #expect(ring.kemPrekeys.isEmpty && store.writes == 1)
    }

    @Test func aStoreThatCannotAnswerThrowsAndMintsNothing() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        store.refuses = true
        #expect(throws: PrekeyRing.Failure.store(.unavailable("locked"))) { try ring.rotate(now: start, postQuantum: true) }
        #expect(throws: PrekeyRing.Failure.store(.unavailable("locked"))) { try ring.mintKemPrekeyIfNone(now: start) }
        #expect(throws: PrekeyRing.Failure.store(.unavailable("locked"))) { try ring.recordPqPublished(start) }
        #expect(throws: SecretStoreError.unavailable("locked")) { try load(identity, store) }
        #expect(ring.kemPrekeys.isEmpty && ring.prekeys.isEmpty && store.writes == 0)
    }

    @Test func belowTheGateNothingIsReadMintedOrPruned() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var open = try load(identity, store)
        for step in 0..<6 {
            _ = try open.rotate(now: start + Int64(step) * week, postQuantum: true)
        }
        let kept = try value("pqPrekeys", in: store.contents)
        var shut = try load(identity, store, gate: .unavailable)
        #expect(shut.kemPrekeys.isEmpty)
        let rotation = try shut.rotate(now: start + 9 * week, postQuantum: true)
        #expect(rotation.kemFailure == .postQuantum(.unavailable) && rotation.kemPrekey == nil)
        let due = try shut.rotateIfDue(now: start + 11 * week, postQuantum: true)
        #expect(due?.kemFailure == .postQuantum(.unavailable) && due?.kemPrekey == nil, "a due rotation reads no KEM age past the gate")
        #expect(try value("pqPrekeys", in: store.contents) == kept, "written back as stored")
        #expect(throws: PrekeyRing.Failure.postQuantum(.unavailable)) { try shut.mintKemPrekeyIfNone(now: start) }
    }

    @Test func thePublishedVersionReadsAsNeverAVersionOrUnreadable() throws {
        let identity = try keys(1)
        #expect(try load(identity, MemorySecretStore(secret: nil, refuses: false)).pqPublished == .never)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        #expect(ring.pqPublished == .never)
        try ring.recordPqPublished(42)
        #expect(ring.pqPublished == .version(42))
        #expect(try load(identity, store).pqPublished == .version(42))
        let damaged = CBOR.map(try entries(identity.storedForm) + [CBOR.Entry(key: .text("pqPublished"), value: .text("x"))])
        #expect(try load(identity, MemorySecretStore(secret: damaged.encoded, refuses: false)).pqPublished == .unreadable)
        let other = try keys(9)
        #expect(try load(identity, MemorySecretStore(secret: other.storedForm, refuses: false)).pqPublished == .unreadable)
    }

    /// A ring loaded under a shut gate and opened reads the store's KEM prekeys then, and a mint reads the store again
    /// before it mints, so an opened gate never mints over a key the store keeps (the phase 1 crypto review's follow-up).
    @Test func anOpenedGateReadsTheStoreAndNeverMintsNeedlessly() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var minted = try load(identity, store)
        _ = try minted.rotate(now: start, postQuantum: true)
        let shut = try load(identity, store, gate: .unavailable)
        #expect(shut.kemPrekeys.isEmpty)
        var opened = shut.gated(by: .system)
        #expect(opened.kemPrekeys.map(\.id) == [1], "read from the store as the gate opened")
        let writes = store.writes
        #expect(try opened.mintKemPrekeyIfNone(now: start + 1) == nil)
        #expect(try opened.mintKemPrekeyIfDue(now: start + 1) == nil)
        #expect(store.writes == writes, "nothing minted")
        // A ring whose memory holds none while the store gained one since adopts the store's rather than minting.
        let other = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var behind = try load(identity, other)
        var ahead = try load(identity, other)
        let kept = try #require(try ahead.mintKemPrekeyIfNone(now: start))
        let before = other.writes
        #expect(behind.kemPrekeys.isEmpty)
        #expect(try behind.mintKemPrekeyIfNone(now: start + 1) == nil)
        #expect(other.writes == before)
        #expect(behind.newestKemPrekey?.publicKey == kept.publicKey)
        var shutRing = try load(identity, other, gate: .unavailable)
        #expect(throws: PrekeyRing.Failure.postQuantum(.unavailable)) { try shutRing.mintKemPrekeyIfNone(now: start + 1) }
    }

    @Test func aKemPrekeyARotationOldIsMintedAgainAloneAtTheHeal() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        try ring.rotate(now: start)
        let first = try #require(try ring.mintKemPrekeyIfDue(now: start))
        #expect(first.id == 1)
        #expect(try ring.mintKemPrekeyIfDue(now: start + week - 1) == nil)
        let second = try #require(try ring.mintKemPrekeyIfDue(now: start + week))
        #expect(second.id == 2 && ring.kemPrekeys.map(\.id) == [2, 1] && ring.newest?.id == 1, "the X25519 prekey as it was")
    }

    /// The version a publish reserves: past the caller's floor and past every version the item says went out, recorded
    /// before anything is signed, and never from a value the item cannot read.
    @Test func aReservedVersionPassesTheFloorAndEveryPublishedOne() throws {
        let identity = try keys(1)
        let store = MemorySecretStore(secret: identity.storedForm, refuses: false)
        var ring = try load(identity, store)
        #expect(try ring.reservePqVersion(atLeast: 100) == 100)
        #expect(try ring.reservePqVersion(atLeast: 100) == 101, "never the same version twice")
        #expect(try ring.reservePqVersion(atLeast: 500) == 500)
        #expect(ring.pqPublished == .version(500))
        #expect(try load(identity, store).pqPublished == .version(500), "recorded before it is used")
        let damaged = CBOR.map(try entries(identity.storedForm) + [CBOR.Entry(key: .text("pqPublished"), value: .text("x"))])
        var unreadable = try load(identity, MemorySecretStore(secret: damaged.encoded, refuses: false))
        #expect(throws: PrekeyRing.Failure.unreadablePqPublished) { try unreadable.reservePqVersion(atLeast: 1) }
    }

    @Test func knitPeersFileStoreKeepsTheNewEntries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pq-ring-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let store = FileSecretStore(path: directory + "/identity")
        let identity = try IdentityKeys.load(from: store).keys
        var ring = try load(identity, store)
        _ = try ring.rotate(now: start, postQuantum: true)
        try ring.recordPqPublished(start)
        var today = try load(identity, store)
        try today.rotate(now: start + week)
        let reread = try load(identity, store)
        #expect(reread.kemPrekeys.map(\.id) == [1] && reread.pqPublished == .version(start))
        #expect(try IdentityKeys.load(from: store).origin == .stored)
    }
}
