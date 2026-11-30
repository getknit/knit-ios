// Every file that reads this phone's position compiles into a debug build alone while sending a location is
// (`AppEnvironment.locationSharing`, ADR 2026-11.6rgb, P3): `scripts/check.sh release` fails a release binary that asks for
// the location or opens a service session.
#if os(iOS) && DEBUG
    import CoreLocation
    import Foundation
    import KnitAppCore

    /// The app's ``LocationSource``: CoreLocation's grant, asked for once while Knit is in use, and its live updates under a
    /// service session that lasts exactly as long as the composer listens (`AndroidLocationSource.kt`).
    ///
    /// It never runs in the background: there is no `CLBackgroundActivitySession`, no Always key and no background mode for
    /// the location, and the composer stops listening when Knit leaves the screen. Nothing it logs or throws holds a
    /// position: only CoreLocation's error codes.
    @MainActor
    internal final class DeviceLocation: LocationSource {
        private let manager = CLLocationManager()
        private let watch = AuthorizationWatch()
        private let now: @Sendable () -> Int64
        private let log: @Sendable (String) -> Void

        /// A source aging readings by the monotonic clock `now`, noting failures in `log`.
        init(now: @escaping @Sendable () -> Int64, log: @escaping @Sendable (String) -> Void) {
            self.now = now
            self.log = log
            manager.delegate = watch
        }

        var access: LocationAccess {
            switch manager.authorizationStatus {
            case .notDetermined:
                .notDetermined
            case .authorizedWhenInUse, .authorizedAlways:
                .allowed(manager.accuracyAuthorization == .reducedAccuracy ? .coarse : .fine)
            default:
                .denied
            }
        }

        func requestAccess() async -> LocationAccess {
            guard manager.authorizationStatus == .notDetermined else {
                return access
            }
            await withCheckedContinuation { continuation in
                // A request already waiting answers now, with nothing decided: its start has been overtaken by this one.
                watch.waiting?.resume()
                watch.waiting = continuation
                manager.requestWhenInUseAuthorization()
            }
            return access
        }

        func servicesEnabled() async -> Bool {
            // The class method can block, so it is read off the main actor, as CoreLocation asks.
            await Task.detached { CLLocationManager.locationServicesEnabled() }.value
        }

        func lastKnown() -> LocationFix? {
            manager.location.flatMap { fix(of: $0, limited: manager.accuracyAuthorization == .reducedAccuracy) }
        }

        func readings() -> AsyncStream<LocationFix> {
            let (stream, continuation) = AsyncStream<LocationFix>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let note = log
            let updates = Task { [weak self] in
                let session = CLServiceSession(authorization: .whenInUse)
                defer { session.invalidate() }
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        // Nothing can answer once the grant or Location Services are gone: the listener sees the end.
                        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
                            break
                        }
                        if let location = update.location, let fix = self?.fix(of: location, limited: update.accuracyLimited) {
                            continuation.yield(fix)
                        }
                    }
                } catch {
                    note("location: updates failed, code \((error as? CLError)?.code.rawValue ?? -1)")
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                updates.cancel()
            }
            return stream
        }

        private static let millisecondsPerSecond = 1000.0

        /// `location` as a reading, aged on the monotonic clock, or `nil` for one CoreLocation marks invalid.
        private func fix(of location: CLLocation, limited: Bool) -> LocationFix? {
            guard location.horizontalAccuracy >= 0 else {
                return nil
            }
            let age = Int64((Date().timeIntervalSince(location.timestamp) * Self.millisecondsPerSecond).rounded())
            return LocationFix(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                accuracyMetres: location.horizontalAccuracy,
                takenAt: Int64((location.timestamp.timeIntervalSince1970 * Self.millisecondsPerSecond).rounded()),
                elapsed: now() - age,
                coarse: limited || manager.accuracyAuthorization == .reducedAccuracy
            )
        }
    }

    /// Hears the grant's answer. CoreLocation calls it once as the delegate is set and again on every change, on the main
    /// thread that made the manager; only a change away from not-yet-asked ends a wait.
    @MainActor
    private final class AuthorizationWatch: NSObject, CLLocationManagerDelegate {
        /// The request waiting for its answer, if any.
        var waiting: CheckedContinuation<Void, Never>?

        nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            let asked = manager.authorizationStatus != .notDetermined
            MainActor.assumeIsolated {
                guard asked, let waiting else {
                    return
                }
                self.waiting = nil
                waiting.resume()
            }
        }
    }
#endif
