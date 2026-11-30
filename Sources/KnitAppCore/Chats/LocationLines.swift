public import KnitWire

/// What a shared location's card says (`LocationCard` in knit-next, ADR 2026-11.6rgb): its coordinates, always left to
/// right, and how accurate its sender's phone said they were, when it said.
public enum LocationLines {
    /// The metres in a kilometre: a radius under it reads in whole metres, one at or past it in kilometres to a decimal
    /// (`distanceLabel`, `METRES_PER_KM`).
    static let metresPerKilometre = 1000

    /// The coordinates as the card prints them (``GeoUri/coordinates(_:)``): `37.421998, -122.084000`.
    public static func coordinates(_ point: GeoPoint) -> String {
        GeoUri.coordinates(point)
    }

    /// How accurate `point` is, "Accurate to 12 m" or "Accurate to 1.2 km", or `nil` when its token gave no radius.
    public static func accuracy(_ point: GeoPoint) -> String? {
        point.accuracyMetres.map { Copy.Location.accuracy(distance($0)) }
    }

    /// What VoiceOver reads for the card: "Location: 37.421998, -122.084000, Accurate to 12 m" (`chat_location_card_desc`).
    public static func description(_ point: GeoPoint) -> String {
        [Copy.Location.card(coordinates(point)), accuracy(point)].compactMap(\.self).joined(separator: ", ")
    }

    /// `metres` in metres under a kilometre, else in kilometres to one decimal.
    static func distance(_ metres: Int) -> String {
        metres < metresPerKilometre
            ? Copy.Location.metres(metres) : Copy.Location.kilometres(Double(metres) / Double(metresPerKilometre))
    }
}
