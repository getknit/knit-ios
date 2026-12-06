import KnitStore
import KnitStoreSQL
import KnitTestSupport
import KnitWire
import Testing

/// What both peer stores hold of a peer's post-quantum keys (the `pqxdh` contract, §4, §5 and §8; ADR 2026-12.w2fp): each
/// column moves one way, by its own write, never by an upsert; a locked row keeps its ratchet bits and prekey through any
/// upsert; and the `pqkeys` frames kept to serve are bounded, strangers evicted first.
@Suite struct PeerPostQuantumStoreTests {
    private static let kinds = RepositoryKind.allCases
    private let bob = fixtureNodeId(2)
    private let kem = PeerKemPrekey(id: 1, pub: fixtureBytes(1568, seed: 1))
    private let key = fixtureBytes(2592, seed: 2)
    private let suite = Capabilities.ratchetSuite.rawValue

    private func row(_ nodeId: NodeId, capabilities: Int64? = nil, prekey: PrekeyInfo? = nil, prekeyAt: Int64 = 0) -> PeerRecord {
        PeerRecord(
            nodeId: nodeId,
            name: "",
            status: "",
            publicKey: "key",
            capabilities: capabilities,
            updatedAt: 1,
            prekey: prekey,
            prekeyProfileAt: prekeyAt
        )
    }

    private func frame(_ size: Int, seed: Int = 3) -> WireEnvelope {
        WireEnvelope(relay: true, sig: fixtureBytes(64, seed: seed), signed: fixtureBytes(size, seed: seed + 1))
    }

    @Test(arguments: kinds)
    func theBitIsStickyAndPqvOnlyRises(kind: RepositoryKind) throws {
        let store = try kind.make().peers
        store.notePostQuantumProfile(bob, pqv: 9)
        #expect(store.postQuantum(of: bob) == .absent, "no row, nothing recorded")
        store.upsert(row(bob))
        #expect(store.postQuantum(of: bob) == .row(.nothingHeld))
        store.notePostQuantumProfile(bob, pqv: 9)
        store.notePostQuantumProfile(bob, pqv: 4)
        store.upsert(row(bob, capabilities: 0xF))
        guard case .row(let held) = store.postQuantum(of: bob) else {
            Issue.record("no row")
            return
        }
        #expect(held.capable && held.pqv == 9, "an older pqv never lowers it, and an upsert never clears the bit")
    }

    @Test(arguments: kinds)
    func theKeyPinsOnceAndTheWatermarkOnlyRises(kind: RepositoryKind) throws {
        let store = try kind.make().peers
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: kem, version: 5, at: 100) == .absent)
        store.upsert(row(bob))
        #expect(!store.holdsPostQuantumPin())
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: kem, version: 5, at: 100) == .firstPin)
        #expect(store.holdsPostQuantumPin())
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: kem, version: 5, at: 200) == .stale, "an equal version")
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: kem, version: 4, at: 200) == .stale, "an older one")
        let next = PeerKemPrekey(id: 2, pub: fixtureBytes(1568, seed: 9))
        #expect(store.pinPostQuantum(bob, identityKey: fixtureBytes(2592, seed: 8), kem: next, version: 6, at: 200) == .keyDiffers)
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: next, version: 6, at: 300) == .renewed)
        let expected = PeerPostQuantum(capable: false, pqv: 0, identityKey: key, pinnedAt: 100, kem: next, version: 6)
        #expect(store.postQuantum(of: bob) == .row(expected), "the key and its stamp set once, the prekey and watermark moved")
        // A whole-row write names none of it.
        store.upsert(row(bob, capabilities: 0xF))
        #expect(store.postQuantum(of: bob) == .row(expected))
    }

    /// A locked row keeps its ratchet bits, its prekey and that prekey's watermark through any upsert, a fresh row built
    /// after a failed read included (the crypto design pass's NULL-safe guard); an unlocked row takes the write whole.
    @Test(arguments: kinds)
    func aLockedRowKeepsItsRatchetBitsAndPrekeyThroughAnyUpsert(kind: RepositoryKind) throws {
        let store = try kind.make().peers
        let carol = fixtureNodeId(3)
        let prekey = PrekeyInfo(id: 7, pub: fixtureBytes(32, seed: 4), sig: fixtureBytes(64, seed: 5))
        for peer in [bob, carol] {
            store.upsert(row(peer, capabilities: 0x1C015F, prekey: prekey, prekeyAt: 50))
        }
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: kem, version: 1, at: 1) == .firstPin)
        for peer in [bob, carol] {
            store.upsert(row(peer, capabilities: nil, prekey: nil, prekeyAt: 10))
        }
        let locked = try #require(store.peer(bob))
        #expect(locked.capabilities == suite && locked.prekey == prekey && locked.prekeyProfileAt == 50)
        let free = try #require(store.peer(carol))
        #expect(free.capabilities == nil && free.prekey == nil && free.prekeyProfileAt == 10, "the write lands whole")
        // A verified new prekey still replaces the old one on a locked row, and other bits follow the write.
        let newer = PrekeyInfo(id: 8, pub: fixtureBytes(32, seed: 6), sig: fixtureBytes(64, seed: 7))
        store.upsert(row(bob, capabilities: 0x40000, prekey: newer, prekeyAt: 60))
        let moved = try #require(store.peer(bob))
        #expect(moved.prekey == newer && moved.prekeyProfileAt == 60 && moved.capabilities == 0x40000 | suite)
    }

    /// The profile path's write for a pinned stranger, which the store cannot tell from a keep-set peer: the row lands whole
    /// past the guard (revision 10), while a plain upsert still keeps the pin's bits and prekey.
    @Test(arguments: kinds)
    func anUnlockedUpsertWritesAPinnedRowWhole(kind: RepositoryKind) throws {
        let store = try kind.make().peers
        let prekey = PrekeyInfo(id: 7, pub: fixtureBytes(32, seed: 4), sig: fixtureBytes(64, seed: 5))
        store.upsert(row(bob, capabilities: 0x1C015F, prekey: prekey, prekeyAt: 50))
        #expect(store.pinPostQuantum(bob, identityKey: key, kem: kem, version: 1, at: 1) == .firstPin)
        store.upsertUnlocked(row(bob, capabilities: 0xF, prekey: nil, prekeyAt: 60))
        let written = try #require(store.peer(bob))
        #expect(written.capabilities == 0xF && written.prekey == nil && written.prekeyProfileAt == 60)
        #expect(store.postQuantum(of: bob) != .absent && store.holdsPostQuantumPin(), "the pin itself stays")
    }

    @Test(arguments: kinds)
    func aKeptFrameMovesOnlyForwardAndNeverPastTheCap(kind: RepositoryKind) throws {
        let store = try kind.make().peers
        #expect(store.pqKeysFrame(of: bob) == nil)
        #expect(store.keepPqKeysFrame(frame(9000), of: bob, version: 5, storedAt: 10))
        #expect(!store.keepPqKeysFrame(frame(9000, seed: 7), of: bob, version: 5, storedAt: 11), "an equal version")
        #expect(!store.keepPqKeysFrame(frame(9000, seed: 7), of: bob, version: 4, storedAt: 11), "an older one")
        #expect(
            !store.keepPqKeysFrame(frame(PqKeysContent.maxSignedBytes + 1, seed: 7), of: bob, version: 6, storedAt: 11),
            "over the cap, at the store's door too")
        let kept = try #require(store.pqKeysFrame(of: bob))
        #expect(kept.version == 5 && kept.frame.signed == frame(9000).signed && kept.frame.sig == frame(9000).sig && !kept.frame.relay)
        #expect(store.keepPqKeysFrame(frame(PqKeysContent.maxSignedBytes, seed: 7), of: bob, version: 6, storedAt: 12), "the cap itself")
        #expect(store.pqKeysFrameEntries() == [PqKeysFrameEntry(nodeId: bob, byteCount: PqKeysContent.maxSignedBytes + 64, storedAt: 12)])
        store.deletePqKeysFrames(of: [bob])
        #expect(store.pqKeysFrame(of: bob) == nil && store.pqKeysFrameEntries().isEmpty)
    }

    /// 28 Sybils' frames, flooded after the keep set's, evict none of the keep set's: the pool outside it holds 256 KiB, the
    /// oldest strangers going first, and a linked or co-member peer's frame after them (the security design pass).
    @Test(arguments: kinds)
    func strangersGoFirstAndTheKeepSetStays(kind: RepositoryKind) throws {
        let store = try kind.make().peers
        let keep = (10..<14).map { fixtureNodeId($0) }
        let known = (20..<22).map { fixtureNodeId($0) }
        let sybils = (100..<128).map { fixtureNodeId($0) }
        var at: Int64 = 0
        for peer in keep + known + sybils {
            at += 1
            let kept = store.keepPqKeys(frame(9000, seed: Int(at)), of: peer, version: 1, storedAt: at) { sender in
                keep.contains(sender) ? .keep : known.contains(sender) ? .known : .stranger
            }
            #expect(kept)
        }
        let held = Set(store.pqKeysFrameEntries().map(\.nodeId))
        #expect(held.isSuperset(of: keep) && held.isSuperset(of: known), "no keep-set or known frame went")
        let pool = store.pqKeysFrameEntries().filter { !keep.contains($0.nodeId) }.reduce(0) { $0 + $1.byteCount }
        #expect(pool <= PqKeysPool.poolCapBytes)
        #expect(!held.contains(sybils[0]) && held.contains(sybils[27]), "the oldest stranger went, the newest stayed")
        let stale = store.keepPqKeys(frame(9000, seed: 1), of: sybils[27], version: 1, storedAt: at + 1) { _ in
            Issue.record("a frame not kept ranks nobody")
            return .stranger
        }
        #expect(!stale, "a version held is not kept, and evicts nothing")
        #expect(Set(store.pqKeysFrameEntries().map(\.nodeId)) == held)
    }

    /// The keep set's frames are never evicted (the `pqxdh` contract, §5, revision 37), however many: the pool evicts its
    /// strangers, then the known, oldest first in each, until it fits its cap, and stops there.
    @Test func thePoolRanksNothingUnderItsCapAndNeverEvictsTheKeepSet() {
        let peers = (0..<250).map { fixtureNodeId($0) }
        var asked = 0
        let small = peers.prefix(20).enumerated().map { PqKeysFrameEntry(nodeId: $1, byteCount: 9064, storedAt: Int64($0)) }
        let none = PqKeysPool.evictions(small) { _ in
            asked += 1
            return .stranger
        }
        #expect(none.isEmpty && asked == 0, "under the cap, nothing is ranked")
        // 250 frames, 210 of them in the keep set, well past the old 2 MiB backstop: only the pool's own are evicted, its
        // 30 strangers' oldest first, until the pool's 40 frames fit its cap; never a known or keep-set frame.
        let all = peers.enumerated().map { PqKeysFrameEntry(nodeId: $1, byteCount: 9064, storedAt: Int64($0)) }
        let strangers = Array(peers.suffix(30))
        let known = Set(peers.dropLast(30).suffix(10))
        let evicted = PqKeysPool.evictions(all) { strangers.contains($0) ? .stranger : known.contains($0) ? .known : .keep }
        let over = 40 - PqKeysPool.poolCapBytes / 9064
        #expect(evicted == Array(strangers.prefix(over)), "the oldest strangers alone, down to the cap")
        // Thirty known frames over the cap: the oldest go until the rest fit, and still no keep-set frame.
        let crowd = Set(peers.prefix(40).suffix(30))
        let trimmed = PqKeysPool.evictions(all) { crowd.contains($0) ? .known : .keep }
        let fit = PqKeysPool.poolCapBytes / 9064
        #expect(trimmed == Array(peers.prefix(40).suffix(30).prefix(30 - fit)), "the oldest known, down to the cap")
    }

    /// Frames kept only through a group roster have a tier of their own, capped at 2 MiB, evicted oldest first (revision 39);
    /// a direct contact's never goes, and the pool's own strangers go by the pool's cap.
    @Test func theRosterTierIsCappedOldestFirstAndADirectContactsFrameStays() {
        let peers = (0..<300).map { wideNodeId($0) }
        let all = peers.enumerated().map { PqKeysFrameEntry(nodeId: $1, byteCount: 9064, storedAt: Int64($0)) }
        let contacts = Set(peers.prefix(10))
        let strangers = Set(peers.suffix(5))
        let evicted = PqKeysPool.evictions(all) { contacts.contains($0) ? .keep : strangers.contains($0) ? .stranger : .roster }
        let rosterCount = 300 - 10 - 5
        let over = rosterCount - PqKeysPool.rosterCapBytes / 9064
        #expect(evicted == Array(peers.dropFirst(10).prefix(over)), "the oldest roster-only frames, down to 2 MiB")
        #expect(contacts.isDisjoint(with: evicted) && strangers.isDisjoint(with: evicted), "no contact's, and the pool fits")
    }

    @Test(arguments: kinds)
    func ourOwnFrameAndPqvRoundTrip(kind: RepositoryKind) throws {
        let store = try kind.make().ownProfile
        #expect(store.keptPqKeys() == .absent)
        let mine = frame(9000)
        #expect(store.keepPqKeys(mine, version: 42))
        guard case .kept(let kept, let version) = store.keptPqKeys() else {
            Issue.record("nothing kept")
            return
        }
        #expect(kept.sig == mine.sig && kept.signed == mine.signed && kept.relay && version == 42)
        #expect(store.pqKeysFloodPending(), "kept pending its flood")
        #expect(!store.clearPqKeysFloodPending(ofVersion: 41) && store.pqKeysFloodPending(), "another version's clear is refused")
        #expect(store.clearPqKeysFloodPending(ofVersion: 42) && !store.pqKeysFloodPending())
        #expect(store.keepPqKeys(mine, version: 43) && store.pqKeysFloodPending(), "a new frame waits for its own flood")
        var profile = store.load()
        profile.pqv = 42
        store.save(profile)
        #expect(store.load().pqv == 42)
        profile.pqv = nil
        store.save(profile)
        #expect(store.load().pqv == nil)
    }

    /// The spool's one wrapper of our frame (the `pqxdh` contract, §5, revision 5): written only onto the frame at the
    /// version named, read back byte for byte with its `sentAt`, and dropped by the next frame kept.
    @Test(arguments: kinds)
    func theSpoolWrapperBelongsToTheFrameKept(kind: RepositoryKind) throws {
        let store = try kind.make().ownProfile
        let wrapper = frame(9000, seed: 11)
        #expect(!store.keepPqKeysWrapper(wrapper, sentAt: 5, ofVersion: 42), "no frame kept, no wrapper")
        #expect(store.keptPqKeysWrapper() == .absent)
        #expect(store.keepPqKeys(frame(9000), version: 42))
        #expect(!store.keepPqKeysWrapper(wrapper, sentAt: 5, ofVersion: 41), "another version's frame")
        #expect(store.keptPqKeysWrapper() == .absent)
        #expect(store.keepPqKeysWrapper(wrapper, sentAt: 5, ofVersion: 42))
        #expect(store.keptPqKeysWrapper() == .kept(WireEnvelope(relay: true, sig: wrapper.sig, signed: wrapper.signed), sentAt: 5))
        let next = frame(9000, seed: 13)
        #expect(store.keepPqKeysWrapper(next, sentAt: 9, ofVersion: 42), "replaced in place")
        #expect(store.keptPqKeysWrapper() == .kept(WireEnvelope(relay: true, sig: next.sig, signed: next.signed), sentAt: 9))
        #expect(store.keepPqKeys(frame(9000, seed: 20), version: 43))
        #expect(store.keptPqKeysWrapper() == .absent, "a new frame drops the old frame's wrapper")
    }
}

/// A node id distinct for every `n` up to 65,535: `fixtureNodeId` repeats every 256 seeds.
private func wideNodeId(_ n: Int) -> NodeId {
    var bytes = fixtureBytes(NodeId.byteCount, seed: n % 256)
    bytes[0] ^= UInt8(n / 256 + 1)
    guard let id = NodeId(bytes: bytes) else {
        fatalError("any 16 bytes are a node id")
    }
    return id
}
