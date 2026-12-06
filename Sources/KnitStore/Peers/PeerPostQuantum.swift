public import KnitWire

/// A peer's ML-KEM-1024 prekey as pinned from its `pqkeys` frame (the `pqxdh` contract, §4 step 9): its id `kpkid` and its
/// encapsulation key. Its Ed25519 signature was verified before the pin and is not kept: the frame it came in is
/// (``PeerStore/pqKeysFrame(of:)``), while it stays in the pool.
public struct PeerKemPrekey: Sendable, Equatable {
    /// The prekey's id, `kpkid`, 1 or more.
    public var id: Int
    /// The encapsulation key, 1,568 bytes.
    public var pub: [UInt8]

    /// A pinned KEM prekey.
    public init(id: Int, pub: [UInt8]) {
        self.id = id
        self.pub = pub
    }
}

/// What this phone holds of a peer's post-quantum keys (ADR 2026-12.w2fp; the `pqxdh` contract, §4, §5 and §8), kept in
/// `peers` beside its classical pin and never written by ``PeerStore/upsert(_:)``, whose whole-row write would let a
/// read-copy-write take a pin or a lock back. Each column has its own writer, and each only ever moves one way:
///
/// - ``capable`` and ``pqv``: sticky `CAP_PQ` and the newest `pqv` any verified profile carried, as their maximum
///   (``PeerStore/notePostQuantumProfile(_:pqv:)``), recorded in every mode since recording them sends nothing.
/// - ``identityKey`` and ``pinnedAt``: the ML-DSA-87 key, pinned once and never changed, and when.
/// - ``kem`` and ``version``: the KEM prekey of the newest `pqkeys` frame pinned, and that frame's version, the watermark
///   a later frame must exceed (contract §4 step 4).
public struct PeerPostQuantum: Sendable, Equatable {
    /// Whether a verified profile of the peer's has ever carried `CAP_PQ`: once set, never cleared (contract §8). The one
    /// reading of "the peer carries `CAP_PQ`"; never `capabilities & .pq`, which a lock-free row could lose.
    public var capable: Bool
    /// The highest `pqv` a verified profile of the peer's carried, raw, never clamped; 0 for none.
    public var pqv: Int64
    /// The peer's ML-DSA-87 public key, 2,592 bytes, once pinned.
    public var identityKey: [UInt8]?
    /// When ``identityKey`` was pinned, on our wall clock.
    public var pinnedAt: Int64?
    /// The KEM prekey pinned from the newest `pqkeys` frame.
    public var kem: PeerKemPrekey?
    /// The version of the newest `pqkeys` frame pinned, 0 before any.
    public var version: Int64

    /// Nothing held: a row from before v33, or a peer that never published.
    public static let nothingHeld = Self(capable: false, pqv: 0, identityKey: nil, pinnedAt: nil, kem: nil, version: 0)

    /// What is held.
    public init(capable: Bool, pqv: Int64, identityKey: [UInt8]?, pinnedAt: Int64?, kem: PeerKemPrekey?, version: Int64) {
        self.capable = capable
        self.pqv = pqv
        self.identityKey = identityKey
        self.pinnedAt = pinnedAt
        self.kem = kem
        self.version = version
    }

    /// Whether the peer's ML-DSA key is pinned. The peer is locked (contract §8, revision 10) only while it is also in the
    /// keep set, which the engine reads (`MeshEngine.readProfileRow(of:)`); a pinned stranger is not.
    public var isPinned: Bool { identityKey != nil }
}

/// What ``PeerStore/postQuantum(of:)`` read.
public enum PostQuantumRead: Sendable, Equatable {
    /// The peer's row, and what it holds.
    case row(PeerPostQuantum)
    /// No row: the peer is not pinned.
    case absent
    /// The store could not be read now. A caller that would decide on it counts the peer as locked, never as free
    /// (ADR 2026-09.nyya: a store never throws, so this is how the failure shows).
    case unreadable
}

/// How ``PeerStore/pinPostQuantum(_:identityKey:kem:version:at:)`` went.
public enum PqPinOutcome: Sendable, Equatable {
    /// The ML-DSA key was pinned now, for the first time: `pqKeysPinned` counts it.
    case firstPin
    /// The key was already pinned, the same; the KEM prekey and the watermark moved to this frame's.
    case renewed
    /// The watermark already held this version or a newer one, so nothing moved: a frame that raced past the read.
    case stale
    /// Another ML-DSA key is pinned (contract §4 step 7): nothing moved, and `pqPinRefused` counts it.
    case keyDiffers
    /// The peer has no row.
    case absent
    /// The store could not write now: nothing moved, and inside a unit the unit failed. Memory never answers it.
    case failed
}

/// A `pqkeys` frame kept to serve (contract §5, "What a build keeps to serve"): its signature and signed bytes as they
/// arrived, read back in a point-to-point wrapper, and the version its content carries.
public struct StoredPqKeysFrame: Sendable, Equatable {
    /// The frame, `relay = false`.
    public var frame: WireEnvelope
    /// Its content's `version`.
    public var version: Int64

    /// A kept frame.
    public init(frame: WireEnvelope, version: Int64) {
        self.frame = frame
        self.version = version
    }
}

/// One kept `pqkeys` frame as the pool's eviction reads it: whose, how many bytes it costs, and when it was kept.
public struct PqKeysFrameEntry: Sendable, Equatable {
    /// Whose frame.
    public var nodeId: NodeId
    /// Its signed bytes and signature together.
    public var byteCount: Int
    /// When it was kept, on our wall clock.
    public var storedAt: Int64

    /// An entry.
    public init(nodeId: NodeId, byteCount: Int, storedAt: Int64) {
        self.nodeId = nodeId
        self.byteCount = byteCount
        self.storedAt = storedAt
    }
}

/// Which kept `pqkeys` frames go when the pool outgrows its caps (contract §5, revisions 1, 37 and 39; the security design
/// pass's eviction order, ADR 2026-12.w2fp): a pure function of the entries and each one's rank, so both stores evict alike.
/// Three tiers:
///
/// - **A direct contact's frame** (``Rank/keep``: accepted, verified or written to, never blocked) is never evicted:
///   evicting one makes this phone unready toward a locked contact, and the want, pin and evict cycle can thrash.
///   Acceptance bounds it.
/// - **A frame kept only through a group roster** (``Rank/roster``, a group the user accepted) goes in a tier of its
///   own, capped at 2 MiB, oldest kept first (revision 39): rosters are not bounded by acceptance, and one hostile contact
///   can roster any number of identities it minted across groups.
/// - **The pool** is everything else, capped at 256 KiB, about 28 frames. Flood-only strangers go first, oldest kept
///   first, a member of a group never accepted among them; then the frames of peers we hold a link to (``Rank/known``),
///   oldest first.
/// - **Lazily ranked:** while every kept frame together fits the pool's cap, nothing is ranked, so the keep set is never
///   read per frame. Over it, each entry is ranked once.
public enum PqKeysPool {
    /// What the pool outside the keep set may hold: 256 KiB.
    public static let poolCapBytes = 262_144
    /// What the frames kept only through a group roster may hold: 2 MiB (revision 39, this port's number).
    public static let rosterCapBytes = 2_097_152

    /// Where a kept frame's sender stands, in the order frames are evicted.
    public enum Rank: Sendable, Equatable {
        /// Someone we know of only through the flood, or a blocked peer.
        case stranger
        /// A peer linked to us now, outside the keep set.
        case known
        /// A peer in the keep set only through the roster of a group the user accepted: kept, and no direct contact.
        case roster
        /// A direct contact: accepted, verified or written to, and not blocked.
        case keep
    }

    /// The senders whose frames go, oldest kept first within each tier, for `entries` as they stand after a keep.
    public static func evictions(_ entries: [PqKeysFrameEntry], rank: (NodeId) -> Rank) -> [NodeId] {
        guard entries.reduce(0, { $0 + $1.byteCount }) > poolCapBytes else {
            return []
        }
        let ordered = entries.sorted { ($0.storedAt, $0.nodeId) < ($1.storedAt, $1.nodeId) }
        let ranked = ordered.map { (entry: $0, rank: rank($0.nodeId)) }
        var poolBytes = ranked.filter { $0.rank == .stranger || $0.rank == .known }.reduce(0) { $0 + $1.entry.byteCount }
        var rosterBytes = ranked.filter { $0.rank == .roster }.reduce(0) { $0 + $1.entry.byteCount }
        var evicted: [NodeId] = []
        for target in [Rank.stranger, .known] {
            for item in ranked where item.rank == target && poolBytes > poolCapBytes {
                evicted.append(item.entry.nodeId)
                poolBytes -= item.entry.byteCount
            }
        }
        for item in ranked where item.rank == .roster && rosterBytes > rosterCapBytes {
            evicted.append(item.entry.nodeId)
            rosterBytes -= item.entry.byteCount
        }
        return evicted
    }
}
