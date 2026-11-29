import KnitSync
public import KnitWire

/// One intro of ours still waiting for its session to confirm (`IntroSync.pending`, knit-next `IntroSync.kt:24-39`; ADR
/// 2026-11.a25p): the peer we added, when the add registered it, and when a copy last went, both on our wall clock. It
/// shows when alone, and mirrors nothing.
public struct PendingIntro: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// The peer we added.
    public let peer: NodeId
    /// When the add registered it: the oldest goes first past ``IntroBounds/maxPending``.
    public let registeredAt: Int64
    /// When a copy last went, or `nil` before the first.
    public let sentAt: Int64?

    /// An intro to `peer`, registered at `registeredAt`, last sent at `sentAt`.
    public init(peer: NodeId, registeredAt: Int64, sentAt: Int64?) {
        self.peer = peer
        self.registeredAt = registeredAt
        self.sentAt = sentAt
    }

    public var description: String { "intro registered at \(registeredAt), sent at \(sentAt.map(String.init) ?? "never")" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The bound of the pending intros (`MAX_PENDING`, `IntroSync.kt:357-358`), kept on every write.
public enum IntroBounds {
    /// Intros pending at once, the oldest registered dropped past it.
    public static let maxPending = 8
}

/// The intro driver's durable state (`IntroStore`, `IntroSync.kt:24-39`; ADR 2026-11.a25p): the intros pending, at most
/// ``IntroBounds/maxPending``, the oldest registered dropped first, a tie by the node id's text, and never the row just
/// registered. This port keeps no pair scope's grace (it has no pair scope), and keeps each intro's last send, which
/// Kotlin holds in memory (`lastSentAt`, `:97-98`): an iPhone relaunches for Bluetooth far more often, and each relaunch
/// would send every pending intro again.
///
/// Synchronous and never throwing (ADR 2026-09.nyya), as every store here.
public protocol IntroStore: AnyObject, Sendable {
    /// Every intro pending, the oldest registered first, a tie by the node id's text.
    func pending() -> [PendingIntro]

    /// The intro pending to `peer`, or `nil`.
    func intro(to peer: NodeId) -> PendingIntro?

    /// Registers an intro to `peer` at `now` unless one is pending, then drops the oldest past the bound. Answers whether it
    /// registered one.
    @discardableResult
    func register(_ peer: NodeId, at now: Int64) -> Bool

    /// Records that a copy of the intro to `peer` went at `now`, if one is pending.
    func markSent(_ peer: NodeId, at now: Int64)

    /// Drops the intro to `peer`, if one is pending.
    func remove(_ peer: NodeId)
}

/// An ``IntroStore`` in memory, for knit-peer, the tests and the demo, with the database's rules. It is ``Checkpointing``,
/// so a ``MemoryTransactor`` over it undoes a unit's writes.
public final class MemoryIntroStore: IntroStore {
    private let held = Lock([NodeId: PendingIntro]())

    /// An empty store.
    public init() {
        // Nothing to set up.
    }

    public func pending() -> [PendingIntro] {
        held.withLock { $0.values.sorted { ($0.registeredAt, $0.peer) < ($1.registeredAt, $1.peer) } }
    }

    public func intro(to peer: NodeId) -> PendingIntro? {
        held.withLock { $0[peer] }
    }

    @discardableResult
    public func register(_ peer: NodeId, at now: Int64) -> Bool {
        held.withLock { held in
            guard held[peer] == nil else {
                return false
            }
            held[peer] = PendingIntro(peer: peer, registeredAt: now, sentAt: nil)
            while held.count > IntroBounds.maxPending, let oldest = Self.oldest(of: held, sparing: peer) {
                held[oldest] = nil
            }
            return true
        }
    }

    /// The intro the cap drops first among `intros` but `sparing`'s: the oldest registered, a tie by the node id's text.
    private static func oldest(of intros: [NodeId: PendingIntro], sparing: NodeId) -> NodeId? {
        intros.values.filter { $0.peer != sparing }.min { ($0.registeredAt, $0.peer) < ($1.registeredAt, $1.peer) }?.peer
    }

    public func markSent(_ peer: NodeId, at now: Int64) {
        held.withLock { held in
            if let intro = held[peer] {
                held[peer] = PendingIntro(peer: peer, registeredAt: intro.registeredAt, sentAt: now)
            }
        }
    }

    public func remove(_ peer: NodeId) {
        held.withLock { $0[peer] = nil }
    }
}

extension MemoryIntroStore: Checkpointing {
    /// Every intro pending.
    public func checkpoint() -> StoreCheckpoint {
        let saved = held.withLock { $0 }
        return StoreCheckpoint { [self] in held.withLock { $0 = saved } }
    }
}
