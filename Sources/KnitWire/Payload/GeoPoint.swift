/// A position as a message carries it (`GeoPoint`, knit-next `GeoUri.kt:10-14`): WGS-84 degrees, and the sender's stated
/// accuracy radius in whole metres when the fix had one.
///
/// Its descriptions print no coordinates, so a log line, an error or a crash text that interpolates one leaks no place.
public struct GeoPoint: Sendable, Hashable {
    /// Degrees north, within ±90 once parsed.
    public var latitude: Double
    /// Degrees east, within ±180 once parsed.
    public var longitude: Double
    /// The radius the fix is good to, in metres, at least 1; `nil` when the fix had none.
    public var accuracyMetres: Int?

    /// A position at `latitude`, `longitude`, good to `accuracyMetres` when it says.
    public init(latitude: Double, longitude: Double, accuracyMetres: Int? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMetres = accuracyMetres
    }
}

extension GeoPoint: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Never the coordinates.
    public var description: String { "GeoPoint(redacted)" }
    /// Never the coordinates.
    public var debugDescription: String { description }
    /// No children, so `dump` prints no coordinates either.
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
