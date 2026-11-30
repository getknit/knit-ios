public import KnitWire

/// One reading of this phone's position, as a ``LocationSource`` hands it over (`LocationFix.kt`, ADR 2026-11.6rgb).
///
/// Its descriptions print no coordinates, as ``GeoPoint``'s don't, so a log line, an error or a crash text that
/// interpolates one leaks no place.
public struct LocationFix: Sendable, Equatable {
    /// Degrees north.
    public var latitude: Double
    /// Degrees east.
    public var longitude: Double
    /// The radius the reading is good to, in metres, or `nil` when it gave none.
    public var accuracyMetres: Double?
    /// The wall clock it was taken at, in milliseconds, for the tile's "as of".
    public var takenAt: Int64
    /// The monotonic clock it was taken at, in milliseconds, which the freshness rules compare: the wall clock can jump.
    public var elapsed: Int64
    /// Whether the grant was approximate only, so the reading is fuzzed by design and the tile says so.
    public var coarse: Bool

    /// A reading at `latitude`, `longitude`, good to `accuracyMetres` when it says, taken at `takenAt` on the wall clock and
    /// `elapsed` on the monotonic one, under an approximate grant when `coarse`.
    public init(
        latitude: Double, longitude: Double, accuracyMetres: Double?, takenAt: Int64, elapsed: Int64, coarse: Bool = false
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMetres = accuracyMetres
        self.takenAt = takenAt
        self.elapsed = elapsed
        self.coarse = coarse
    }

    /// The message form (`toPoint`): the radius rounded up to whole metres, so a stated radius is never optimistic, and at
    /// least 1. A radius past Kotlin's `Int` saturates there, as `Double.toInt()` does, where Swift's `Int(_:)` would trap.
    public var point: GeoPoint {
        GeoPoint(latitude: latitude, longitude: longitude, accuracyMetres: accuracyMetres.flatMap(Self.wholeMetres))
    }

    /// `metres` rounded up and kept within 1 and `Int.MAX_VALUE`, or `nil` for a radius that is not a number.
    private static func wholeMetres(_ metres: Double) -> Int? {
        guard !metres.isNaN else {
            return nil
        }
        return max(1, Int(min(metres.rounded(.up), Double(Int32.max))))
    }
}

extension LocationFix: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Never the coordinates.
    public var description: String { "LocationFix(redacted)" }
    /// Never the coordinates.
    public var debugDescription: String { description }
    /// No children, so `dump` prints no coordinates either.
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// What the location grant allows (`LocationPrecision`): Precise Location, or an approximate position only.
public enum LocationPrecision: Sendable, Equatable {
    /// An approximate position: iOS's reduced accuracy, fuzzed to a few kilometres.
    case coarse
    /// A precise position.
    case fine
}
