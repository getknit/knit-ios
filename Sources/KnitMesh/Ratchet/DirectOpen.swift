import KnitWire

/// One DM ratchet frame's open, as the work after it reads it: the frame, its header, its verified sender, the route it
/// came by, and the wall clock the open ran at.
internal struct DirectOpen {
    let envelope: RelayEnvelope
    let header: RatchetHeader
    let sender: NodeId
    let route: RatchetInbound.Route
    let now: Int64
    /// The peer's root generation read before the open (``RatchetSessions/rootGeneration(of:)``): a root change committed
    /// after it can only make a floored reset's hold stale, never let one outlive its era (`InboundPipeline.kt:1809`,
    /// `:2818-2820` at `f018bc8ce`).
    let generation: Int
    /// The facade's scope generation read before the open (``RatchetSessions/generation``): when the commit moved it, a
    /// session's scopes may have moved, its answer among them.
    let scopes: Int

    /// The open of `envelope` from `sender` along `route` at `now`, with both generations read off `ratchet` before it.
    init(
        envelope: RelayEnvelope, header: RatchetHeader, sender: NodeId, route: RatchetInbound.Route, now: Int64,
        before ratchet: RatchetSessions
    ) {
        self.envelope = envelope
        self.header = header
        self.sender = sender
        self.route = route
        self.now = now
        generation = ratchet.rootGeneration(of: sender)
        scopes = ratchet.generation
    }
}
