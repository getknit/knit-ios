/// Someone's face, which the demo gives them as their profile photo: a picture of a person who does not exist, which only a
/// debug build bundles, named its raw value (ADR 2026-10.2acj).
public enum DemoPortrait: String, Sendable, CaseIterable {
    case maya = "face-maya"
    case sam = "face-sam"
    case dani = "face-dani"
    case theo = "face-theo"
    case priya = "face-priya"
    case jonas = "face-jonas"
    case lena = "face-lena"
    case river = "face-river"
}
