import KnitMesh
import KnitStore
import KnitSync

@testable import KnitAppCore

/// A ``LocationSource`` in memory (`FakeLocationSource.kt`): a test pushes readings with ``push(_:)`` and reads
/// ``listeners`` to prove the one rule the feature makes, that nothing listens but the composer's staged location, between
/// Send Your Location and the send.
@MainActor
final class FakeLocationSource: LocationSource {
    var access: LocationAccess = .allowed(.fine)
    /// What ``requestAccess()`` answers, and leaves as ``access``.
    var answer: LocationAccess = .allowed(.fine)
    var enabled = true
    var cached: LocationFix?
    /// When true, ``readings()`` ends at once with nothing, as the phone does with nothing to ask.
    var noProvider = false
    /// How many times the grant was asked for.
    private(set) var requests = 0
    /// Listeners alive now: the updates this stands in for.
    private(set) var listeners = 0
    /// Every listener ever started, so a test can tell a fresh window from one that never stopped.
    private(set) var subscriptions = 0
    private var continuations: [Int: AsyncStream<LocationFix>.Continuation] = [:]

    // swiftlint:disable:next async_without_await - the source's requirement is async; this one answers at once
    func requestAccess() async -> LocationAccess {
        requests += 1
        access = answer
        return access
    }

    // swiftlint:disable:next async_without_await - the source's requirement is async; this one answers at once
    func servicesEnabled() async -> Bool {
        enabled
    }

    func lastKnown() -> LocationFix? {
        cached
    }

    func readings() -> AsyncStream<LocationFix> {
        subscriptions += 1
        let (stream, continuation) = AsyncStream<LocationFix>.makeStream()
        if noProvider {
            continuation.finish()
            return stream
        }
        let id = subscriptions
        listeners += 1
        continuations[id] = continuation
        continuation.onTermination = { _ in
            Task { @MainActor in
                self.ended(id)
            }
        }
        return stream
    }

    /// Hands `fix` to every listener.
    func push(_ fix: LocationFix) {
        for continuation in continuations.values {
            continuation.yield(fix)
        }
    }

    private func ended(_ id: Int) {
        if continuations.removeValue(forKey: id) != nil {
            listeners -= 1
        }
    }
}

/// The composer's window, closed by hand: ``sleep(_:)`` waits until ``close()``, or until its task is cancelled, as
/// `Task.sleep` does.
final class HandWindow: Sendable {
    private let waiting = Lock<[Int: CheckedContinuation<Void, any Error>]>([:])
    private let next = Lock(0)

    /// How many windows are open.
    var open: Int { waiting.withLock(\.count) }

    @Sendable
    func sleep(_: Duration) async throws {
        let id = next.withLock { count in
            count += 1
            return count
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.withLock { $0[id] = continuation }
            }
        } onCancel: {
            waiting.withLock { $0.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    /// Closes every open window.
    func close() {
        let all = waiting.withLock { waiting in
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        for continuation in all {
            continuation.resume()
        }
    }
}

/// A composer's surroundings: the source it reads, the window it waits out, the consent it keeps, the monotonic clock, and
/// what it noted.
@MainActor
struct LocationRig {
    let source = FakeLocationSource()
    let window = HandWindow()
    let preferences: MemoryPreferences
    let lines = Lock<[String]>([])
    let clock = Lock<Int64>(1000)

    init(consented: Bool = true) {
        preferences = MemoryPreferences()
        preferences.locationConsented = consented
    }

    var sharing: LocationSharing {
        let fake = source
        let ticks = clock
        let noted = lines
        let note: @Sendable (String) -> Void = { line in noted.withLock { $0.append(line) } }
        return LocationSharing(source: { fake }, now: { ticks.withLock(\.self) }, sleep: window.sleep, log: note)
    }

    func composer() -> LocationComposer {
        let kept = preferences
        return LocationComposer(
            sharing: sharing,
            consented: { kept.locationConsented },
            consent: { kept.locationConsented = true }
        )
    }

    /// A reading at Android's demo point, good to `accuracy` metres, taken at `at` on the monotonic clock.
    static func reading(accuracy: Double?, at: Int64 = 1000, coarse: Bool = false) -> LocationFix {
        LocationFix(
            latitude: 37.421998,
            longitude: -122.084,
            accuracyMetres: accuracy,
            takenAt: 1_700_000_000_000 + at,
            elapsed: at,
            coarse: coarse
        )
    }
}

extension AppRig {
    /// A rig whose session sends locations from `location`, as the app's does (ADR 2026-11.6rgb, ADR 2026-11.j45a), keeping the
    /// disclosure's answer in `preferences`.
    init(location: LocationSharing, preferences: MemoryPreferences) {
        stores = MeshStores.inMemory()
        mesh = FakeMesh(nodeId: Self.me.nodeId, stores: stores, radio: nil, keys: Self.me.keys)
        notifier = RecordingNotifier()
        session = AppSession(
            identity: OwnIdentity(bundle: Self.me.bundle),
            stores: stores,
            mesh: mesh,
            notifier: notifier,
            location: location,
            preferences: preferences
        )
    }
}
