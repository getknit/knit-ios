/// The rules the composer's staged location refines a position by (`LocationFixPolicy.kt`, ADR 2026-11.6rgb): which of two
/// readings to keep, when one is good enough to stop listening, and how old a cached reading may be and still be shown.
/// The composer owns the window (``refineWindow``): nothing below it may be trusted to stop on its own.
public enum LocationFixPolicy {
    /// A radius at or under this ends the window early (`GOOD_ENOUGH_M`): GPS in the open settles here within seconds.
    public static let goodEnoughMetres = 8.0
    /// How long the composer listens before it freezes what it has (`REFINE_WINDOW_MS`): the bound on the location arrow.
    public static let refineWindow = Duration.seconds(refineSeconds)
    private static let refineSeconds = 60
    /// A cached reading older than this, in milliseconds, is not shown while a fresh one is sought (`MAX_LAST_KNOWN_AGE_MS`):
    /// the phone has probably moved.
    public static let maxLastKnownAge: Int64 = 120_000
    /// Two readings further apart than this, in milliseconds, are about different moments, and the newer wins on age alone
    /// (`STALE_AFTER_MS`).
    public static let staleAfter: Int64 = 10_000

    /// The reading to keep between `current` and `candidate` (`better`): a candidate clearly newer wins outright, since an
    /// old, tighter radius describes where the phone was; one clearly older loses the same way; and within one moment the
    /// tighter radius wins, a known radius beating none, and a tie going to the candidate.
    public static func better(_ current: LocationFix?, _ candidate: LocationFix) -> LocationFix {
        guard let current else {
            return candidate
        }
        let newerBy = candidate.elapsed - current.elapsed
        if newerBy > staleAfter {
            return candidate
        }
        if newerBy < -staleAfter {
            return current
        }
        let currentRadius = current.accuracyMetres ?? .greatestFiniteMagnitude
        let candidateRadius = candidate.accuracyMetres ?? .greatestFiniteMagnitude
        return candidateRadius <= currentRadius ? candidate : current
    }

    /// Whether `fix` is tight enough that listening on would only spend battery (`isGoodEnough`).
    public static func isGoodEnough(_ fix: LocationFix) -> Bool {
        fix.accuracyMetres.map { $0 <= goodEnoughMetres } ?? false
    }

    /// `fix` when it is recent enough, by the monotonic clock `now`, to seed the composer while a fresh reading is sought,
    /// or `nil` (`usableLastKnown`). One from the future is a clock fault, not a position.
    public static func usableLastKnown(_ fix: LocationFix?, now: Int64) -> LocationFix? {
        guard let fix, (0...maxLastKnownAge).contains(now - fix.elapsed) else {
            return nil
        }
        return fix
    }
}
