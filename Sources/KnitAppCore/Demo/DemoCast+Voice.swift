// The scene of voice notes and a line's note, apart from `DemoScene.swift` only to keep that file under the lint's length.

/// A voice note the sample chats play, spoken by a synthetic voice so that nobody's own voice is in it, and bundled in
/// `App/SampleMedia/`, which every build carries (ADR 2026-11.9847). Each is a clip of its own, since the player knows a
/// note by its bytes and two notes sharing a clip would play together.
public enum DemoSpeech: String, Sendable, CaseIterable {
    /// Sam, in his DM, about the water bottle he found.
    case bottle = "voice-bottle"
    /// Dani, in the group, about the sunrise hike.
    case headlamp = "voice-headlamp"
}

extension DemoCast {
    /// A line's voice note.
    enum Voice {
        /// Its bytes are here, so it plays: the demo's clip.
        case held
        /// Its bytes are here, so it plays: the clip that `speech` names.
        case spoken(DemoSpeech)
        /// Its bytes are owed, from someone not in range.
        case owed
    }

    /// How much of Sam's last note is in, of the size its header declared: a ring part full.
    private static let notesBytes = 9000
    private static let notesTotal = 27_289

    /// A DM with Sam: a note of Sam's that plays, one of ours, one streaming in and one still owed (knit-next ADR 034).
    /// River, a stranger, sends a request naming as a voice note the bytes of their own profile photo, already on this
    /// phone: the shape of a modified client (ADR 2026-11.9847). The note waits for accept like a request's photo, with
    /// nothing read, and plays once accepted.
    static let voice = Self(
        people: [
            Person(slot: .sam, name: "Sam", status: "At the north gate", portrait: .sam),
            Person(slot: .river, name: "River", status: "Just got here", photoSpeech: .bottle),
        ],
        lines: [
            Line(id: "voice-1", from: .sam, to: .me, body: "", then: .minutes, voice: .held),
            Line(id: "voice-2", from: .me, to: .sam, body: "On my way up.", delivered: true, then: .minutes, voice: .held),
            Line(
                id: "voice-3",
                from: .sam,
                to: .me,
                body: "",
                then: .moment,
                arriving: Arriving(bytes: notesBytes, total: notesTotal),
                voice: .owed
            ),
            Line(id: "voice-4", from: .sam, to: .me, body: "From the gate.", voice: .owed),
            Line(id: "voice-request", from: .river, to: .me, body: "", unread: true, voice: .spoken(.bottle)),
        ],
        accepted: [.sam],
        linked: [.sam]
    )
}
