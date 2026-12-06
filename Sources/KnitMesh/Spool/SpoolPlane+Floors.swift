/// The floors under a relay's next dial (ADR 2026-11.adrq, P6): the `Retry-After` its last refused dial named, kept by handle
/// across a removal and an add, and the rest of 30 s after a session that ended early.
extension SpoolPlane {
    // MARK: Asked-for floors

    /// Keeps `relay`'s `Retry-After` of `floor` milliseconds from `now` in ``askedFloors``, or forgets its last one when this
    /// refusal named none: the floor is the last refusal's word, never the longest of them. Answers the floor kept. Entries
    /// whose time has passed go first; past ``maxRelays`` entries, those of relays no longer carried go too, so the map
    /// stays bounded however often relays are removed and added.
    @discardableResult
    mutating func noteAskedFloor(_ relay: SpoolRelayHandle, _ floor: Int64?, now: Int64) -> Int64? {
        pruneAskedFloors(now: now)
        let asked = floor.map { SpoolSession.later(now, by: $0) }
        askedFloors[relay] = asked
        if askedFloors.count > Self.maxRelays {
            askedFloors = askedFloors.filter { relays[$0.key] != nil }
        }
        return asked
    }

    /// The earliest `relay` may be dialled from `at`: no sooner than the `Retry-After` its last refused dial named, nor the rest
    /// of 30 s after a session that ended early (P6).
    func dialFloor(_ relay: SpoolRelayHandle, _ at: Int64) -> Int64 {
        var due = at
        if let asked = askedFloors[relay] {
            due = max(due, asked)
        }
        if let early = relays[relay]?.link.earlyFloorAt {
            due = max(due, early)
        }
        return due
    }

    /// Drops every asked-for floor whose time has passed at `now`.
    mutating func pruneAskedFloors(now: Int64) {
        askedFloors = askedFloors.filter { $0.value > now }
    }
}
