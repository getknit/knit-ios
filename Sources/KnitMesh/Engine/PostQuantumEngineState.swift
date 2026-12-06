import KnitCrypto
import KnitWire

/// What the engine's post-quantum receive and publish keep in memory (the `pqxdh` contract, §4; ADR 2026-12.w2fp): the
/// mode, the counts, the churn limit, an off build's watermarks, our ML-DSA identity key once derived, and the one re-send
/// of our kept frame. Gone with the process; the pins live in the store.
internal struct PostQuantumEngineState {
    /// Whether post-quantum is on, decided once, in the engine's `init`.
    let mode: PostQuantumMode
    /// The counts so far.
    var counts = PostQuantumCounts()
    /// Who may have a `pqkeys` frame admitted to the signature checks now.
    var churn = PqKeysChurn()
    /// With post-quantum off, the highest version kept of each sender's frame, which outlives the pool's eviction.
    var unpinnedVersions = PqKeysWatermarks()
    /// Our ML-DSA-87 identity key, derived from the Ed25519 seed at its first use (contract §3).
    var identityKey: PostQuantumIdentity?
    /// The version of our kept `pqkeys` frame this process flooded, so a pending flag whose clear failed never floods it
    /// twice in one process (the `pqxdh` contract, §4, revision 9).
    var floodedVersion: Int64?
    /// The pace of our at-once re-roots (the `pqxdh` contract, §9).
    var pacer = PqRootPacer()
    /// The budget roster-only peers' threshold-one resets share (§8, revision 16).
    var rosterResets = PqRosterResetBudget()
    /// The peers whose reinstalled-node reset (ADR 2026-10.wcex) is held for their `pqkeys` (§8, "Restore", revision 25): a
    /// pin, an accept or an unblock fires it toward a kept peer or a group co-member, and nothing drops it. In memory: the
    /// next stale init the peer sends asks again.
    var owedResets: Set<NodeId> = []
    /// The held resets of ``owedResets`` whose release was declined for a reason that will clear (§8, revision 38), each with
    /// its declines and when the heal may retry it, on the monotonic clock. Only these does the heal retry.
    var owedResetRetries: [NodeId: (declines: Int, retryAt: Int64)] = [:]
    /// The owed downgrade resets, per sender: a locked peer's classical remnants raised them (§8, revisions 22, 25 and 28,
    /// F4), and so does a counted refusal whose reset did not go (revision 37).
    var remnantResets = RemnantResets()
    /// The refused frames `pqDowngradeRefused` counted, once per sender and id (§10, revision 37).
    var countedRefusals = PqCountedRefusals()

    /// The state of an engine whose mode is `mode`, nothing counted or derived yet.
    init(mode: PostQuantumMode) {
        self.mode = mode
    }
}

/// What post-quantum's receive did so far, under the names both phones report (contract §10), and this port's own door,
/// churn and check counts beside them.
public struct PostQuantumCounts: Sendable, Equatable {
    /// First pins of a peer's ML-DSA key (`pqKeysPinned`).
    public internal(set) var pqKeysPinned = 0
    /// Sessions established or replaced under a v4 init, on either side of it (`pqRoots`, contract §10, revision 7): ours at
    /// the commit of the seal that minted it, the peer's at the commit of the open that adopted it. Never a reclaim, nor an
    /// init already resolved. The session layer counts it (``RatchetSessions/pqRoots``).
    public internal(set) var pqRoots = 0
    /// `pqkeys` frames refused because another ML-DSA key is pinned for their sender (`pqPinRefused`).
    public internal(set) var pqPinRefused = 0
    /// `pqkeys` frames refused at the door, their `signed` over ``PqKeysContent/maxSignedBytes``, before anything read them.
    /// Each was still relayed.
    public internal(set) var pqKeysDoorRefused = 0
    /// `pqkeys` frames from a sender outside the keep set refused by the churn limit (``PqKeysChurn``): its own interval,
    /// or the bucket every such sender shares.
    public internal(set) var pqKeysChurnRefused = 0
    /// `pqkeys` frames refused at step 4 for their version: more than 5 minutes ahead of our clock, or older than 28 days
    /// behind it (the `pqxdh` contract, §4, revisions 1 and 8).
    public internal(set) var pqKeysVersionRefused = 0
    /// `pqkeys` frames admitted to the signature checks, `kem.sig` and on: what the churn limit bounds.
    public internal(set) var pqKeysChecked = 0
    /// `pqkeys` wants asked for, one per want per neighbour asked (phase 2b, ``PqKeyWants``).
    public internal(set) var pqKeysAsked = 0
    /// `pqkeys` frames served on request (phase 2b).
    public internal(set) var pqKeysServed = 0
    /// `pqkeys` frames held at the version asked for and not served, the asker's bucket spent (``PqKeyAnswerBudget``).
    public internal(set) var pqKeysAnswersSkipped = 0
    /// `pqkeys` wants refused because the want table, or its share for strangers, was full.
    public internal(set) var pqKeysWantsRefused = 0
    /// Classical inits, and v1 DMs addressed to us, refused from a locked peer (`pqDowngradeRefused`, contract §10).
    public internal(set) var pqDowngradeRefused = 0
    /// Post-quantum re-roots of a classical session we sealed (§9), at once or at the next seal.
    public internal(set) var pqReRootsSent = 0
    /// Threshold-one resets toward roster-only peers the hourly budget declined, each left to the 3-frame heuristic (§8,
    /// revision 16).
    public internal(set) var pqRosterResetsDeclined = 0

    /// No counts yet.
    public init() {
        // Every count starts at zero.
    }
}

/// The churn limit on `pqkeys` frames from senders outside the keep set (the security design and review passes, ADR
/// 2026-12.w2fp), keyed on the monotonic clock:
/// - **per sender,** one new version per 10 minutes, so an identity that floods versions buys one Ed25519 check, one
///   modulus check, one ML-DSA verify and one pool write per interval;
/// - **for all of them together,** a bucket of 32 admissions refilled one per 10 seconds, so a swarm of identities buys at
///   most 32 verifies at once and 360 an hour, about 2 s of ML-DSA a day at its worst. A direct contact is admitted past
///   either limit; a peer kept only through a group roster is not (revision 39).
internal struct PqKeysChurn {
    /// How long a sender waits between two admitted versions.
    static let limitMilliseconds: Int64 = 600_000
    /// How many senders are remembered; the one admitted longest ago goes first.
    static let maxSenders = 256
    /// The shared bucket's size.
    static let burst = 32
    /// How long the shared bucket takes to gain one admission back.
    static let refillMilliseconds: Int64 = 10_000

    private var admitted: [NodeId: Int64] = [:]
    private var tokens = burst
    private var refilledAt: Int64?

    /// Whether `sender` may have a frame admitted now, past its own interval and the shared bucket, and if so records it.
    mutating func admits(_ sender: NodeId, now: Int64) -> Bool {
        if let last = admitted[sender], now &- last < Self.limitMilliseconds {
            return false
        }
        refill(now: now)
        guard tokens > 0 else {
            return false
        }
        tokens -= 1
        admitted[sender] = now
        if admitted.count > Self.maxSenders, let oldest = admitted.min(by: { $0.value < $1.value })?.key {
            admitted[oldest] = nil
        }
        return true
    }

    /// Hands back `sender`'s admission, whose frame a store unit then failed to take: its next copy is admitted again.
    mutating func release(_ sender: NodeId) {
        admitted[sender] = nil
        tokens = min(Self.burst, tokens + 1)
    }

    private mutating func refill(now: Int64) {
        guard let at = refilledAt, tokens < Self.burst else {
            refilledAt = now
            return
        }
        let gained = max(0, now &- at) / Self.refillMilliseconds
        tokens = min(Self.burst, tokens + Int(gained))
        refilledAt = at + gained * Self.refillMilliseconds
    }
}

/// An off or undecided build's per-sender watermark (the security review): the highest `pqkeys` version it kept of each
/// sender, in memory, bounded to the newest 1,024 senders, so a replay of an older version after the pool evicted the
/// frame is neither kept nor checked again.
internal struct PqKeysWatermarks {
    /// How many senders are remembered; the lowest version goes first.
    static let maxSenders = 1024

    private var versions: [NodeId: Int64] = [:]

    /// The highest version kept of `sender`'s, 0 for none.
    func highest(of sender: NodeId) -> Int64 {
        versions[sender] ?? 0
    }

    /// Notes that `sender`'s frame at `version` was kept.
    mutating func note(_ sender: NodeId, version: Int64) {
        versions[sender] = max(version, highest(of: sender))
        if versions.count > Self.maxSenders, let lowest = versions.min(by: { $0.value < $1.value })?.key {
            versions[lowest] = nil
        }
    }
}
