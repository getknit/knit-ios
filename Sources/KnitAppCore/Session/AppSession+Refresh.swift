// A background refresh's part in the session (ADR 2026-11.adrq, G3a): the hand-on it waits for and the content filter's
// model it readies and lets go.
extension AppSession {
    /// How often ``handedOn(within:)`` looks again, in milliseconds.
    private static let handOnPollMilliseconds: Int64 = 20

    /// Waits until the session has handled every event the mesh published before this call, a screened message's
    /// notification among them, or until `milliseconds` pass: what a background refresh waits on before it ends, since
    /// iOS may suspend Knit as soon as it does (ADR 2026-11.adrq, G3a). Answers whether every one was handled in time.
    @discardableResult
    public func handedOn(within milliseconds: Int64) async -> Bool {
        let published = await mesh.eventsPublished
        let deadline = ContinuousClock.now + .milliseconds(milliseconds)
        while eventsHandled < published, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(Self.handOnPollMilliseconds))
        }
        return eventsHandled >= published
    }

    /// Readies the content filter's model for `seconds`, so a message a background refresh brings is screened without a
    /// cold load inside the refresh's time (ADR 2026-11.adrq, G3a).
    public func prepareScreening(holdingFor seconds: Int) async {
        await textScreening?.prepare(holdingFor: seconds)
    }

    /// Ends the hold ``prepareScreening(holdingFor:)`` took, as the refresh ends: Knit is suspended without the model.
    public func endScreeningHold() async {
        await textScreening?.endHold()
    }
}
