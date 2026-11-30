/// The composer's location (ADR 2026-11.6rgb, P3): where Send Your Location shows. The composer itself is
/// ``ChatModel/location``.
extension ChatModel {
    /// Whether the thread's ⋯ menu offers Send Your Location: in a build that sends one, while the composer shows and holds
    /// none yet.
    public var offersLocation: Bool {
        guard let location, location.staged == nil else {
            return false
        }
        let thread = state
        return !thread.isRequest && !thread.isBlocked && !thread.nobodyElse && thread.exists
    }

    /// Send Your Location, from the ⋯ menu: the disclosure the first time, then the grant and the window.
    public func attachLocation() async {
        await location?.attach()
    }

    /// Knit is back in front: a location the leave froze opens a fresh window.
    public func returned() async {
        await location?.resume()
    }
}
