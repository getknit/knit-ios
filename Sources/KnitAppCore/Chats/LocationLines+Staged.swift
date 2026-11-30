import KnitWire

// What the composer's staged location says (`StagedLocationTile` in knit-next, ADR 2026-11.6rgb, P3).
extension LocationLines {
    /// The line under the staged location's coordinates: what it is doing, or how sure it is, and when it was read once the
    /// window closed, with the reading's wall clock `takenAt` written by `time`.
    public static func detail(of staged: StagedLocation, time: (Int64) -> String) -> String {
        switch staged.status {
        case .acquiring:
            return Copy.Location.finding
        case .failed:
            return Copy.Location.failed
        case .servicesOff:
            return Copy.Location.servicesOff
        case .refining, .ready:
            let sureness = sureness(of: staged)
            guard staged.status == .ready, let fix = staged.fix else {
                return sureness
            }
            return Copy.Location.asOf(sureness, time(fix.takenAt))
        }
    }

    /// The line that says how to sharpen an approximate location, on its own so the time stays with the radius, or `nil`.
    public static func preciseHint(of staged: StagedLocation) -> String? {
        let fixed = staged.status == .refining || staged.status == .ready
        guard fixed, staged.precision == .coarse, staged.point?.accuracyMetres != nil else {
            return nil
        }
        return Copy.Location.preciseHint
    }

    /// What VoiceOver reads for the staged location: its coordinates, its state, the hint and who it reaches, in one
    /// sentence (`chat_location_staged_desc`).
    public static func description(of staged: StagedLocation, scope: String, time: (Int64) -> String) -> String {
        let parts = [staged.point.map(coordinates), detail(of: staged, time: time), preciseHint(of: staged), scope]
        return Copy.Location.staged(parts.compactMap(\.self).joined(separator: ", "))
    }

    /// "Accurate to 12 m", or the honest form for an approximate grant; a reading with no radius says only "Location"
    /// (`accuracyLine`).
    private static func sureness(of staged: StagedLocation) -> String {
        guard let metres = staged.point?.accuracyMetres else {
            return Copy.Location.title
        }
        return staged.precision == .coarse ? Copy.Location.approximate(distance(metres)) : Copy.Location.accuracy(distance(metres))
    }
}
