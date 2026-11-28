/// The frame ids this node has already handled, which is what ends a flood (`SeenSet.kt`).
///
/// An id is new again once its window has passed, and the set keeps at most `capacity` ids, dropping the
/// oldest-inserted first. Callers pass the time, in milliseconds on the monotonic clock, so the lab can drive
/// it.
public struct SeenSet: Sendable {
    /// An id counts as new again after 10 minutes.
    public static let defaultWindowMilliseconds: Int64 = 600_000
    /// The ids kept.
    public static let defaultCapacity = 4096
    private let window: Int64
    private var seen: StampedKeys

    /// A set with knit-next's capacity and window unless told otherwise.
    public init(capacity: Int = Self.defaultCapacity, windowMilliseconds: Int64 = Self.defaultWindowMilliseconds) {
        window = windowMilliseconds
        seen = StampedKeys(capacity: capacity)
    }

    /// The ids held. One whose window has passed stays until capacity evicts it, so this reaches `capacity` and
    /// stays there.
    public var count: Int { seen.count }

    /// Records `id` and answers whether it is new: never seen, or last seen a full window ago.
    public mutating func insert(_ id: String, now: Int64) -> Bool {
        if let last = seen[id], now - last < window {
            return false
        }
        seen.stamp(id, at: now)
        return true
    }

    /// Whether `id` was seen inside the window.
    public func contains(_ id: String, now: Int64) -> Bool {
        guard let last = seen[id] else {
            return false
        }
        return now - last < window
    }

    /// Forgets `id` whatever its window, for an insert its caller takes back in the same turn: the spool's door, whose
    /// delivery a failed store unit undid (``Router/reopenPulled(_:)``), and a reopen, which ``Router`` guards
    /// (``ReopenGuards``) until a copy of the id opens.
    mutating func forget(_ id: String) {
        seen.remove(id)
    }

    /// Stamps `id` seen at `now` whatever its last stamp: a guarded id that a copy has opened (`settle`'s `seen[id] = now`,
    /// knit-next `SeenSet.kt:145` at `main`).
    mutating func mark(_ id: String, now: Int64) {
        seen.stamp(id, at: now)
    }
}
