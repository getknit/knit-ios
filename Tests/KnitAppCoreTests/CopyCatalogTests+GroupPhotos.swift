import KnitAppCore
import Testing

extension CopyCatalogTests {
    /// A group's photo's strings (ADR 2026-11.ra3t), apart so the suite stays under the lint's length.
    static var groupPhotoStrings: [String] {
        [
            Copy.Groups.setPhoto,
            Copy.Groups.changePhoto,
            Copy.Groups.cropSet,
            Copy.Groups.photoRefused,
            Copy.Groups.photoChanged(by: "Sam"),
        ]
    }
}
