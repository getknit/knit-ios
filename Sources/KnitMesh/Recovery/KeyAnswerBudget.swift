import KnitWire

/// A byte bucket per link peer for the frames ``KeyExchange`` serves (ADR 2026-10.f5zs, rule 5), shared by a `keyreq`'s
/// answers and by the wanters served when a pin lands. Android serves every held id a request names, unbounded
/// (`KeyExchange.kt:126-141` at knit-next `e63f15f4`), and a profile has no byte cap yet (knit-ios #22), so one signed
/// request of 128 ids could queue about 64 MB on a link, as often as its asker mints request ids. This bound is this
/// port's own.
///
/// It runs on debt: a peer is served while its balance is above zero, each frame charged its encoded bytes, and the
/// balance may go negative. So a frame larger than the burst still goes out once, and nothing more until the debt is
/// repaid. The key is the link peer's HELLO id, as the digest meter's is, never a request's signer: a fork replaying
/// requests it captured from many signers must not earn a bucket for each. Shaped as ``AnswerBudget``: refilled
/// continuously, at most ``maxPeers`` remembered, the least recently charged dropped first, and one dropped comes back
/// full. Times are on the monotonic clock.
///
/// The profiles' budget is ``profiles``; `pqkeys` answers draw on buckets of their own (``PqKeyAnswerBudget``, the
/// `pqxdh` contract, §5), so they never starve a profile answer.
internal struct KeyAnswerBudget: Sendable {
    /// The profiles' budget: a 128-id request of 2 KiB profiles fits its burst.
    static let profiles = Self(burstBytes: profileBurstBytes, refillBytesPerSecond: profileRefillBytesPerSecond)
    /// The profiles' burst, in bytes.
    private static let profileBurstBytes = 262_144
    /// The bytes a second the profiles' balance refills by.
    private static let profileRefillBytesPerSecond = 8192
    /// The most peers whose balances are remembered.
    static let maxPeers = AnswerBudget.maxPeers
    private static let millisecondsPerSecond = 1000.0

    /// The bytes a peer may be served in a burst.
    let burstBytes: Double
    /// The bytes a second its balance refills by.
    let refillBytesPerSecond: Double

    /// One peer's balance, which may be negative, and when it was last counted.
    private struct Bucket {
        var peer: NodeId
        var balance: Double
        var at: Int64
    }

    private var buckets: [Bucket] = []

    /// A budget of `burstBytes` a peer, refilled by `refillBytesPerSecond`.
    init(burstBytes: Int, refillBytesPerSecond: Int) {
        self.burstBytes = Double(burstBytes)
        self.refillBytesPerSecond = Double(refillBytesPerSecond)
    }

    /// Whether `peer` would be served at `now`: its refilled balance is above zero. Charges nothing.
    func admits(_ peer: NodeId, now: Int64) -> Bool {
        guard let bucket = buckets.first(where: { $0.peer == peer }) else {
            return true
        }
        return bucket.balance + Double(max(0, now - bucket.at)) * refillBytesPerSecond / Self.millisecondsPerSecond > 0
    }

    /// Whether `peer` may be served `bytes` at `now`, charging them if so: it may while its refilled balance is above zero,
    /// however far the charge takes it below. The bucket moves to the back either way.
    mutating func charge(_ bytes: Int, to peer: NodeId, now: Int64) -> Bool {
        var balance = burstBytes
        if let index = buckets.firstIndex(where: { $0.peer == peer }) {
            let bucket = buckets.remove(at: index)
            balance = min(burstBytes, bucket.balance + Double(max(0, now - bucket.at)) * refillBytesPerSecond / Self.millisecondsPerSecond)
        }
        let admitted = balance > 0
        buckets.append(Bucket(peer: peer, balance: admitted ? balance - Double(bytes) : balance, at: now))
        if buckets.count > Self.maxPeers {
            buckets.removeFirst(buckets.count - Self.maxPeers)
        }
        return admitted
    }
}

/// What the `pqkeys` frames we serve on request may cost (the `pqxdh` contract, §5's budget; ADR 2026-12.w2fp, phase 2b):
/// an asker in our keep set is charged a bucket of its own, keyed on its HELLO id as ``KeyAnswerBudget`` keys; every other
/// asker is charged a bucket of its own and one they all share (revision 37), so a crowd of fresh identities, each free to
/// mint, buys no more than one honest asker's worth, never a keep-set asker's, and one noisy stranger cannot starve the
/// rest. Each bucket holds ``burstBytes`` and refills by ``refillBytesPerSecond``,
/// on debt as the profiles' does: about five 9 kB frames at once, then one about every 9 s. A `keyreq` carries at most 32
/// wants, so without it one request could buy about 300 kB, as often as its asker liked.
///
/// Android budgets keep-set askers per asker and the rest per asker and in an overall bucket (`PqAnswerGate`,
/// `KeyExchange.kt:653-740` on knit-next's `feat/pqxdh` at `9a0d88d2f`, eight frames a burst, refilled over 10 minutes);
/// the contract leaves each port its own numbers.
internal struct PqKeyAnswerBudget: Sendable {
    /// The bytes one bucket may serve in a burst: about five `pqkeys` frames, on debt.
    static let burstBytes = 40_960
    /// The bytes a second one bucket refills by.
    static let refillBytesPerSecond = 1024
    private static let millisecondsPerSecond = 1000.0

    private var keptAskers = KeyAnswerBudget(burstBytes: burstBytes, refillBytesPerSecond: refillBytesPerSecond)
    /// The bytes one stranger's own bucket may serve in a burst: about one `pqkeys` frame, on debt, a quarter of the shared
    /// bucket, so one noisy stranger leaves the rest of it to others.
    static let strangerBurstBytes = 10_240
    /// The bytes a second one stranger's own bucket refills by.
    static let strangerRefillBytesPerSecond = 256
    /// Each stranger's own bucket, beside the shared one.
    private var strangers = KeyAnswerBudget(burstBytes: strangerBurstBytes, refillBytesPerSecond: strangerRefillBytesPerSecond)
    /// The strangers' shared balance, on debt as a bucket's, and when it was last counted; `nil` before the first charge,
    /// which finds it full.
    private var shared: (balance: Double, at: Int64)?

    /// Whether `asker` may be served `bytes` at `now`, charging its own bucket when it is `kept`, in our keep set, and
    /// otherwise its own stranger's bucket and the strangers' shared one, only when both admit it.
    mutating func charge(_ bytes: Int, to asker: NodeId, kept: Bool, now: Int64) -> Bool {
        if kept {
            return keptAskers.charge(bytes, to: asker, now: now)
        }
        let burst = Double(Self.burstBytes)
        let balance =
            shared.map { held in
                min(burst, held.balance + Double(max(0, now - held.at)) * Double(Self.refillBytesPerSecond) / Self.millisecondsPerSecond)
            } ?? burst
        let admitted = balance > 0 && strangers.admits(asker, now: now)
        if admitted {
            _ = strangers.charge(bytes, to: asker, now: now)
        }
        shared = (admitted ? balance - Double(bytes) : balance, now)
        return admitted
    }
}
