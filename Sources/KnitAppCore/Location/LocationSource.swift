/// Whether Knit may read this phone's position.
public enum LocationAccess: Sendable, Equatable {
    /// Not asked yet.
    case notDetermined
    /// Refused or restricted, or Location Services are off for the whole phone: only the Settings app can change it.
    case denied
    /// Allowed while Knit is in use, at `precision`.
    case allowed(LocationPrecision)
}

/// Where the composer reads this phone's position (`LocationSource.kt`, ADR 2026-11.6rgb): CoreLocation in the app, a fixed
/// point under a debug build's `-demoLocation`, a stand-in in tests.
///
/// Nothing here runs unless it is called. ``readings()`` starts updates only while the stream is iterated, and stops them
/// when the iteration ends, so the composer's one listener, between Send Your Location and the send, is the whole of
/// Knit's use of the location. No implementation may cache a listener, poll, or read a position on its own initiative,
/// and none may log, throw or describe a position.
@preconcurrency
@MainActor
public protocol LocationSource: AnyObject, Sendable {
    /// What the grant allows now, read again on every use, since the user can change it in Settings.
    var access: LocationAccess { get }
    /// Asks, when not asked yet, and answers the result.
    func requestAccess() async -> LocationAccess
    /// Whether Location Services are on for the whole phone. With them off, iOS reports Knit's own grant as denied.
    func servicesEnabled() async -> Bool
    /// The system's cached reading, or `nil`. It reads a cache and never starts updates.
    func lastKnown() -> LocationFix?
    /// Readings for as long as the stream is iterated. It ends on its own only when nothing can answer, so a listener that
    /// sees the end with no reading knows the phone had nothing to give.
    func readings() -> AsyncStream<LocationFix>
}

/// What a build that sends locations hands the session (ADR 2026-11.6rgb, P3): the app, in every build since the maintainer
/// approved it for the store (ADR 2026-11.j45a). With it, a thread's ⋯ menu offers Send Your Location and the composer
/// stages one. A session without it, as in knit-peer's rigs and most tests, has no menu, no tile, and reads no position.
@preconcurrency
@MainActor
public struct LocationSharing {
    /// Makes the source one composer reads from, on its first use: no composer that never sends a location makes one.
    public let source: () -> any LocationSource
    /// The monotonic clock, in milliseconds, a cached reading's age is measured by.
    public let now: @Sendable () -> Int64
    /// How the composer waits out its window: the system's sleep in the app, a hand-closed one in a test. It must end
    /// early when its task is cancelled, as `Task.sleep` does.
    public let sleep: @Sendable (Duration) async throws -> Void
    /// Where the composer notes its state changes, never a position, or `nil` for nowhere.
    public let log: (@Sendable (String) -> Void)?

    /// Locations read from what `source` makes, aged by `now`, the window waited out with `sleep`, state changes noted in
    /// `log`.
    @preconcurrency
    public init(
        source: @escaping () -> any LocationSource, now: @escaping @Sendable () -> Int64,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.source = source
        self.now = now
        self.sleep = sleep
        self.log = log
    }
}
