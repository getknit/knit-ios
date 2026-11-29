import KnitSync
public import KnitWire

/// Someone who added us and whom we have not added back, as their marked intro raised it (ADR 2026-11.a25p; the
/// `one-sided-adds` contract §5): one per sender, keyed by node id, with when it was first seen on our wall clock and the
/// X3DH init ephemeral of the intro that raised it. It shows when and whom alone, and mirrors nothing: the ephemeral is
/// public, but it names a session.
public struct ContactRequest: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// Who added us.
    public let peer: NodeId
    /// When the intro that raised it opened here, our wall clock.
    public let firstSeenAt: Int64
    /// The init ephemeral of that intro: a re-send carries the same one and changes nothing; a new one (a reinstall, a
    /// reset) replaces it, keeping ``firstSeenAt``.
    public let initEph: [UInt8]
    /// Whether a new init replaced the one that raised it (Android's `replaced`): the cap drops such requests first, so
    /// senders that keep minting inits cannot push out honest ones, whose re-sends carry the same init.
    public let replaced: Bool

    /// A request from `peer`, first seen at `firstSeenAt`, now under the init ephemeral `initEph`, `replaced` when a new
    /// init replaced the one that raised it.
    public init(peer: NodeId, firstSeenAt: Int64, initEph: [UInt8], replaced: Bool = false) {
        self.peer = peer
        self.firstSeenAt = firstSeenAt
        self.initEph = initEph
        self.replaced = replaced
    }

    public var description: String { "contact request from \(peer) at \(firstSeenAt)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The bounds of the contact requests (the `one-sided-adds` contract §5), each kept on every write.
public enum ContactRequestBounds {
    /// Requests held at once, the oldest first seen dropped past it.
    public static let maxRequests = 32
    /// Dismissals remembered at once, the oldest dropped past it.
    public static let maxDismissals = 32
}

/// The contact requests and the dismissals (ADR 2026-11.a25p; the `one-sided-adds` contract §5; Android's
/// `ContactRequests`), kept apart from the messages, persisted across a restart.
///
/// Like every store here it is synchronous and never throws (ADR 2026-09.nyya). The engine reads and writes it inside a
/// store unit of its own (``StoreTransactor``), where any error fails the unit, so a record decided on a failed read of
/// who is accepted, blocked or dismissed never lands.
///
/// Bounds, kept on every write: at most ``ContactRequestBounds/maxRequests`` requests and
/// ``ContactRequestBounds/maxDismissals`` dismissals, the oldest by its stamp dropped first, a tie by the node id's text,
/// and never the row just written. Past the request cap a replaced request goes before any other (ADR 2026-11.a25p, as
/// Android's store does). Every ephemeral compares as bytes.
public protocol ContactRequestStore: AnyObject, Sendable {
    /// Every request standing, in no promised order.
    func requests() -> [ContactRequest]

    /// The request standing from `peer`, or `nil`.
    func request(of peer: NodeId) -> ContactRequest?

    /// Stores `request`, replacing any from its peer, then drops the oldest past the bound, replaced requests first.
    func record(_ request: ContactRequest)

    /// Removes the request from `peer`, if one stands; the dismissals stay.
    func clear(_ peer: NodeId)

    /// Removes the request from `peer` and remembers its sender and init at `now`, so the same init never raises it again,
    /// then drops the oldest dismissal past the bound. Answers whether a request stood; with none, nothing is written.
    @discardableResult
    func dismiss(_ peer: NodeId, at now: Int64) -> Bool

    /// Whether the user dismissed the request `peer`'s init `initEph` raised.
    func isDismissed(_ peer: NodeId, initEph: [UInt8]) -> Bool
}

/// A ``ContactRequestStore`` in memory, for knit-peer, the tests and the demo, with the database's rules. It is
/// ``Checkpointing``, so a ``MemoryTransactor`` over it undoes a unit's writes.
public final class MemoryContactRequestStore: ContactRequestStore {
    private struct Dismissal: Hashable {
        let peer: NodeId
        let initEph: [UInt8]
    }

    private struct Held: Sendable {
        var requests: [NodeId: ContactRequest] = [:]
        var dismissals: [Dismissal: Int64] = [:]
    }

    private let held = Lock(Held())

    /// An empty store.
    public init() {
        // Nothing to set up.
    }

    public func requests() -> [ContactRequest] {
        held.withLock { Array($0.requests.values) }
    }

    public func request(of peer: NodeId) -> ContactRequest? {
        held.withLock { $0.requests[peer] }
    }

    public func record(_ request: ContactRequest) {
        held.withLock { held in
            held.requests[request.peer] = request
            let cap = ContactRequestBounds.maxRequests
            while held.requests.count > cap, let oldest = Self.evicted(from: held.requests, sparing: request.peer) {
                held.requests[oldest] = nil
            }
        }
    }

    public func clear(_ peer: NodeId) {
        held.withLock { $0.requests[peer] = nil }
    }

    @discardableResult
    public func dismiss(_ peer: NodeId, at now: Int64) -> Bool {
        held.withLock { held in
            guard let request = held.requests.removeValue(forKey: peer) else {
                return false
            }
            let kept = Dismissal(peer: peer, initEph: request.initEph)
            held.dismissals[kept] = now
            let cap = ContactRequestBounds.maxDismissals
            while held.dismissals.count > cap, let oldest = Self.oldest(of: held.dismissals, sparing: kept) {
                held.dismissals[oldest] = nil
            }
            return true
        }
    }

    public func isDismissed(_ peer: NodeId, initEph: [UInt8]) -> Bool {
        held.withLock { $0.dismissals[Dismissal(peer: peer, initEph: initEph)] != nil }
    }

    /// The dismissal the cap drops first among `dismissals` but `sparing`: the oldest, a tie by the node id's text.
    private static func oldest(of dismissals: [Dismissal: Int64], sparing: Dismissal) -> Dismissal? {
        dismissals.filter { $0.key != sparing }.min { ($0.value, $0.key.peer) < ($1.value, $1.key.peer) }?.key
    }

    /// The request the cap drops first among `requests` but `sparing`'s: the oldest replaced one, else the oldest.
    private static func evicted(from requests: [NodeId: ContactRequest], sparing: NodeId) -> NodeId? {
        let others = requests.values.filter { $0.peer != sparing }
        let replaced = others.filter(\.replaced)
        return (replaced.isEmpty ? others : replaced).min { ($0.firstSeenAt, $0.peer) < ($1.firstSeenAt, $1.peer) }?.peer
    }
}

extension MemoryContactRequestStore: Checkpointing {
    /// Every request and dismissal, together.
    public func checkpoint() -> StoreCheckpoint {
        let saved = held.withLock { $0 }
        return StoreCheckpoint { [self] in held.withLock { $0 = saved } }
    }
}
