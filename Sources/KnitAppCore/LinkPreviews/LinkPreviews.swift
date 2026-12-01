/// What a session with link previews holds (ADR 2026-11.hcvg): the app's live session, in every build since the maintainer
/// approved them for the store (ADR 2026-11.j45a). With it, a thread draws the card Android's sender fetched beside the link
/// it describes, the mesh's signed profile carries `CAP_LINK_PREVIEW`, so an Android phone attaches one to a DM or a group
/// toward this phone, and, with the setting on, the composer fetches a card for a link it holds. A session without it,
/// the sample chats' and knit-peer's, draws and sends no card, shows no setting, and signs no `CAP_LINK_PREVIEW`.
public struct LinkPreviews: Sendable {
    /// What fetches a card for the composer, or `nil` for a build that draws cards and sends none.
    public let service: LinkPreviewService?
    /// The route to the Internet the composer asks before it fetches, or `nil` for none.
    public let gate: (any InternetGate)?
    /// How the composer waits: the system's sleep in the app, an instant one in a test.
    public let sleep: @Sendable (Duration) async throws -> Void

    /// Link previews fetching with `service` over `gate`, waiting with `sleep`; with no service, cards are drawn and none
    /// is sent.
    @preconcurrency
    public init(
        service: LinkPreviewService? = nil, gate: (any InternetGate)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.service = service
        self.gate = gate
        self.sleep = sleep
    }
}
