public import KnitWire

/// This identity's ML-KEM-1024 prekeys and the last `pqkeys` version it published, kept beside its X25519 prekeys in the
/// identity's own item (the `pqxdh` contract, §3; ADR 2026-12.w2fp).
///
/// **The stored form grows additively,** as the prekeys, the answered inits and the presence generation did:
/// `pqPrekeys: [{id, seed, createdAt, sig}]`, newest first, `seed` the 64-byte `d‖z` and `sig` the Ed25519 signature over
/// ``RatchetCrypto/kemPrekeySigningBytes(id:pub:)`` kept from the mint, since CryptoKit randomizes Ed25519; and
/// `pqPublished`, an integer. An older build reads its identity by key and writes every other entry back as it was
/// stored (``PrekeyRing/persist(_:as:beside:)``), so it neither loses nor reads them. There is no ML-DSA seed: the identity
/// key derives from the Ed25519 seed (``PostQuantumIdentity``). `IdentityKeys.load` over an unreadable item and the
/// identity replacer write a new identity's map without them, which is right: they belonged to the old one.
///
/// **The gate.** Entries are read, verified and pruned only while ``PrekeyRing/postQuantumGate`` is open. Below it (an
/// iPhone on iOS 18 to 25) the ring holds none and mints none, and every write leaves the entry as it was stored.
///
/// **Ids and retention** follow the X25519 prekeys' rules with a space of their own: `kpkid` is one above the highest id
/// any stored entry names, read or not, from 1; the five highest ids this build reads are kept (`SPK_KEEP`); an entry it
/// cannot read is written back as stored, never pruned and never counted. A `pqPrekeys` value that is not one list is
/// never minted over (``PrekeyRing/Failure/unreadableKemPrekeys``).
///
/// **When one is minted.** With post-quantum on, a rotation of the X25519 prekey mints one in the same write
/// (``PrekeyRing/rotate(now:postQuantum:)``), and one is minted alone when none is kept, the first launch with post-quantum
/// on (``PrekeyRing/mintKemPrekeyIfNone(now:)``). Nothing here decides whether post-quantum is on: the engine does, once.
extension PrekeyRing {
    static let kemPrekeysKey = "pqPrekeys"
    private static let pqPublishedKey = "pqPublished"
    private static let seedKey = "seed"
    private static let kemCreatedAtKey = "createdAt"
    private static let kemSignatureKey = "sig"
    private static let kemIdKey = "id"

    /// The last `pqkeys` version this identity published, as its item says.
    public enum PqPublished: Sendable, Equatable {
        /// None was ever recorded, or nothing is stored at all.
        case never
        /// The last one published.
        case version(Int64)
        /// The item keeps it as anything but one integer, or holds another identity: whether one was published is unknown,
        /// and never taken for ``never``.
        case unreadable
    }

    /// What a rotation kept: the X25519 prekey, the KEM prekey minted beside it, if any, and why none was when one was
    /// asked for.
    public struct Rotation: Sendable {
        /// The new X25519 prekey.
        public let prekey: SignedPrekey
        /// The new KEM prekey, minted in the same write, or `nil`.
        public let kemPrekey: KemPrekey?
        /// Why no KEM prekey was minted though post-quantum was on: the X25519 prekey rotated alone.
        public let kemFailure: Failure?
    }

    /// Reserves the next `pqkeys` version and records it as published, beside every other entry of the item, before the
    /// frame is signed into the database or goes out (the `pqxdh` contract, §4; ADR 2026-12.w2fp): `max(atLeast, published
    /// + 1)` over what the store holds now, `atLeast` being the caller's `max(now, kept frame's version + 1)`. So no version
    /// is published twice, even after a restart between the reservation and the air, which signs the next one. Refuses to
    /// go on from a stored value it cannot read (``Failure/unreadablePqPublished``) or one with no successor.
    public mutating func reservePqVersion(atLeast floor: Int64) throws(Failure) -> Int64 {
        let stored = try read()
        let entries = try Self.entries(stored, of: identity)
        var version = floor
        switch Self.storedPqPublished(stored, of: identity) {
        case .never:
            break
        case .version(let published):
            guard published < Int64.max else {
                throw .unreadablePqPublished
            }
            version = max(floor, published + 1)
        case .unreadable:
            throw .unreadablePqPublished
        }
        try persist(CBOR(version), as: Self.pqPublishedKey, beside: entries)
        pqPublished = .version(version)
        return version
    }

    /// A KEM mint ready to write: the new prekey, the ring after it, and the stored list to write.
    struct KemMint {
        let fresh: KemPrekey
        let kept: [KemPrekey]
        let list: [CBOR]
    }

    /// One entry of the stored `pqPrekeys` list, and what this build reads of it.
    struct StoredKemEntry {
        /// The entry as stored, written back as it is.
        let item: CBOR
        /// The id it names, when that is an integer the wire carries.
        let id: Int?
        /// The whole prekey, when this build reads it and the identity verifies it.
        let prekey: KemPrekey?
    }

    /// The newest KEM prekey, which a `pqkeys` frame publishes, or `nil` before the first is minted.
    public var newestKemPrekey: KemPrekey? { kemPrekeys.first }

    /// KEM prekey `kpkid`, or `nil` once it has been dropped: an init made against it starts again, as for an unknown
    /// `pkid`.
    public func kemPrekey(id: Int) -> KemPrekey? {
        kemPrekeys.first { $0.id == id }
    }

    /// This ring under `gate`, the engine's own (`MeshConfiguration.postQuantumGate`), whatever gate it loaded under, so
    /// one gate decides everything post-quantum on a node: a shut gate leaves the ring no KEM prekey to read and none to
    /// mint, and the stored entries are written back as they were. A ring loaded under a shut gate and opened here reads
    /// its KEM prekeys from the store now, as a load under the open gate would have; a store that cannot answer leaves it
    /// none in memory, and a mint reads the store again before it mints (``mintKemPrekeyIfDue(now:)``), so an opened gate
    /// never mints over a key the store keeps.
    public func gated(by gate: PostQuantumGate) -> Self {
        var ring = self
        let wasOpen = postQuantumGate.isAvailable()
        ring.postQuantumGate = gate
        if !gate.isAvailable() {
            ring.kemPrekeys = []
        } else if !wasOpen {
            let stored = try? store.read()
            ring.kemPrekeys = (try? Self.storedKemPrekeys(stored, of: identity)).map(Self.kemRing(of:)) ?? []
        }
        return ring
    }

    /// Mints and keeps a KEM prekey when the store keeps none this build reads, alone in its write, and answers it; `nil`
    /// when one is kept. Throws while the gate is shut, when the store cannot answer or holds another identity, and when
    /// its `pqPrekeys` is not one list, minting nothing in each case.
    public mutating func mintKemPrekeyIfNone(now: Int64) throws(Failure) -> KemPrekey? {
        try mintKemPrekey(now: now) { _ in false }
    }

    /// Mints and keeps a KEM prekey when the store keeps none this build reads or the newest is a rotation old
    /// (``rotationMilliseconds``), alone in its write, and answers it; `nil` when none is due. What the heal runs with
    /// post-quantum on, so a KEM prekey that missed its X25519 prekey's rotation (a failed mint, or post-quantum turned on
    /// since) catches up within one heal (the `pqxdh` contract, §3). Throws as ``mintKemPrekeyIfNone(now:)`` does.
    public mutating func mintKemPrekeyIfDue(now: Int64) throws(Failure) -> KemPrekey? {
        try mintKemPrekey(now: now) { Self.kemIsDue($0, now: now) }
    }

    /// Whether the KEM prekey `newest` is a rotation old at `now` (`SPK_ROTATE_MS`, the `pqxdh` contract, §3, revision 37):
    /// its own age, never the X25519 prekey's. A stamp so far from `now` that its age does not fit is due.
    static func kemIsDue(_ newest: KemPrekey, now: Int64) -> Bool {
        let (age, overflow) = now.subtractingReportingOverflow(newest.createdAt)
        return overflow || age >= rotationMilliseconds
    }

    /// Whether a lockstep rotation over the stored `entries` mints a KEM prekey: none stored that this build reads, or the
    /// newest due on its own age (``kemIsDue(_:now:)``). Throws as a mint over them would.
    func kemDue(now: Int64, beside entries: [CBOR.Entry]) throws(Failure) -> Bool {
        guard postQuantumGate.isAvailable() else {
            throw .postQuantum(.unavailable)
        }
        return Self.kemRing(of: try Self.storedKemEntries(entries, of: identity)).first.map { Self.kemIsDue($0, now: now) } ?? true
    }

    /// Mints over what the store keeps now, never what memory last held: the ring adopts the store's KEM prekeys first, and
    /// mints only when it keeps none this build reads or `due` says the newest is due.
    private mutating func mintKemPrekey(now: Int64, due: (KemPrekey) -> Bool) throws(Failure) -> KemPrekey? {
        guard postQuantumGate.isAvailable() else {
            throw .postQuantum(.unavailable)
        }
        let entries = try Self.entries(read(), of: identity)
        let stored = Self.kemRing(of: try Self.storedKemEntries(entries, of: identity))
        if let newest = stored.first, !due(newest) {
            kemPrekeys = stored
            return nil
        }
        let minted = try kemMint(now: now, beside: entries)
        try persist(.array(minted.list), as: Self.kemPrekeysKey, beside: entries)
        kemPrekeys = minted.kept
        return minted.fresh
    }

    /// Records `version` as the last `pqkeys` version published, beside every other entry of the item, and proves it reads
    /// back. Call it before the frame goes out, so a version is never published twice.
    public mutating func recordPqPublished(_ version: Int64) throws(Failure) {
        let entries = try Self.entries(read(), of: identity)
        try persist(CBOR(version), as: Self.pqPublishedKey, beside: entries)
        pqPublished = .version(version)
    }

    /// A KEM prekey minted over the stored entries in `entries`, kept with the newest five this build reads and every
    /// entry it cannot read, not yet written.
    func kemMint(now: Int64, beside entries: [CBOR.Entry]) throws(Failure) -> KemMint {
        guard postQuantumGate.isAvailable() else {
            throw .postQuantum(.unavailable)
        }
        let held = try Self.storedKemEntries(entries, of: identity)
        // Above every id stored, read or not, and every id this ring holds.
        let id = ((held.compactMap(\.id) + kemPrekeys.map(\.id)).max() ?? 0) + 1
        guard id <= Self.largestId else {
            throw .idsExhausted
        }
        let fresh = try KemPrekey.mint(id: id, seed: kemSeed(), signedBy: identity, createdAt: now)
        let kept = Array(([fresh] + Self.kemRing(of: held)).prefix(Self.keptCount))
        let keptIds = Set(kept.map(\.id))
        let list = [Self.cbor(fresh)] + held.filter { entry in entry.prekey.map { keptIds.contains($0.id) } ?? true }.map(\.item)
        return KemMint(fresh: fresh, kept: kept, list: list)
    }

    /// The stored KEM prekey entries of the item `stored` holds for `identity`. Call it only inside the gate: it builds each
    /// entry's key to verify it.
    static func storedKemPrekeys(_ stored: [UInt8]?, of identity: IdentityKeys) throws(Failure) -> [StoredKemEntry] {
        try storedKemEntries(entries(stored, of: identity), of: identity)
    }

    private static func storedKemEntries(_ entries: [CBOR.Entry], of identity: IdentityKeys) throws(Failure) -> [StoredKemEntry] {
        let lists = entries.filter { $0.key == .text(kemPrekeysKey) }
        guard let list = lists.first else {
            return []
        }
        guard lists.count == 1, case .array(let items) = list.value else {
            throw .unreadableKemPrekeys
        }
        return items.map { item in StoredKemEntry(item: item, id: storedId(of: item), prekey: kemPrekey(from: item, of: identity)) }
    }

    /// The KEM prekeys this build reads among `entries`, newest first, each id once.
    static func kemRing(of entries: [StoredKemEntry]) -> [KemPrekey] {
        var ids = Set<Int>()
        return entries.compactMap(\.prekey).filter { ids.insert($0.id).inserted }.sorted { $0.id > $1.id }
    }

    /// The last published version the item `stored` holds for `identity`.
    static func storedPqPublished(_ stored: [UInt8]?, of identity: IdentityKeys) -> PqPublished {
        guard stored != nil else {
            return .never
        }
        guard let entries = try? entries(stored, of: identity) else {
            return .unreadable
        }
        let values = entries.filter { $0.key == .text(pqPublishedKey) }
        guard let entry = values.first else {
            return .never
        }
        guard values.count == 1, let version = entry.value.int64 else {
            return .unreadable
        }
        return .version(version)
    }

    /// One stored KEM prekey, or `nil` unless its id fits the wire, its seed makes a key, and `identity` verifies its
    /// signature over the key the seed makes.
    private static func kemPrekey(from item: CBOR, of identity: IdentityKeys) -> KemPrekey? {
        guard let id = storedId(of: item), case .bytes(let seed) = field(seedKey, of: item),
            let publicKey = try? PostQuantumCrypto.kemPublicKey(seed: seed),
            let createdAt = field(kemCreatedAtKey, of: item)?.int64, case .bytes(let signature) = field(kemSignatureKey, of: item),
            identity.bundle.isValidSignature(signature, for: RatchetCrypto.kemPrekeySigningBytes(id: id, pub: publicKey))
        else {
            return nil
        }
        return KemPrekey(id: id, seed: seed, publicKey: publicKey, signature: signature, createdAt: createdAt)
    }

    /// A new KEM prekey's entry: `{id, seed, createdAt, sig}`.
    private static func cbor(_ prekey: KemPrekey) -> CBOR {
        .map([
            CBOR.Entry(key: .text(kemIdKey), value: CBOR(Int64(prekey.id))),
            CBOR.Entry(key: .text(seedKey), value: .bytes(prekey.seed)),
            CBOR.Entry(key: .text(kemCreatedAtKey), value: CBOR(prekey.createdAt)),
            CBOR.Entry(key: .text(kemSignatureKey), value: .bytes(prekey.signature)),
        ])
    }
}
