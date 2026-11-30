// The scene of shared locations, apart from `DemoScene.swift` only to keep that file under the lint's length.

extension DemoCast {
    /// The room with two shared locations (ADR 2026-11.6rgb), each at a public landmark, never anyone's real place. Sam's
    /// mentions Priya before its token and hides a link in the token's query, so the walk checks that the mention lights
    /// where the bubble shows it and the link stays out of sight; Priya's is a location alone, with no radius.
    static let location = Self(
        people: [
            Person(slot: .sam, name: "Sam", status: "At the north gate"),
            Person(slot: .priya, name: "Priya", status: ""),
        ],
        lines: [
            Line(id: "location-1", from: .me, to: nil, body: "Where is everyone?", delivered: true, then: .moment),
            Line(
                id: "location-2",
                from: .sam,
                to: nil,
                body: "@Priya meet us here\ngeo:37.421998,-122.084000;u=12?q=https://example.com/elsewhere",
                then: .moment,
                mentions: [.priya]
            ),
            Line(id: "location-3", from: .priya, to: nil, body: "geo:37.426900,-122.080300"),
        ],
        accepted: [],
        linked: [.sam]
    )
}
