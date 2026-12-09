import Foundation

// The language a walk or a store shot runs Knit in, shared by `KnitUITests` and `KnitShots`, which XcodeGen compiles
// this file into by path. Both bundles also carry the app's own tables (App/Localizations and App/Pseudo, written by
// scripts/strings.py), so a test finds a control by its label in whichever language Knit is showing (ADR 2026-12.48ge).

/// English, or one of Android's two pseudolocales, which a Debug build ships for checking a layout in every language.
enum Language: String, CaseIterable {
    case english = "en"
    /// en-XA: every letter accented and each string about 40 % longer, in brackets.
    case longText = "en-XA"
    /// ar-XB: every word mirrored, and the whole layout right to left.
    case rightToLeft = "ar-XB"

    /// What makes Knit run in this language: its own language and region, whatever the Simulator's are.
    var arguments: [String] {
        switch self {
        case .english:
            []
        case .longText, .rightToLeft:
            ["-AppleLanguages", "(\(rawValue))", "-AppleLocale", rawValue.replacingOccurrences(of: "-", with: "_")]
        }
    }

    /// The languages an environment variable names, space-separated tags such as `en-XA ar-XB`. One it does not know
    /// is left out.
    static func named(_ variable: String) -> [Self] {
        let tags = ProcessInfo.processInfo.environment[variable] ?? ""
        return tags.split(separator: " ").compactMap { Self(rawValue: String($0)) }
    }

    /// Knit's words for `key` in this language, as the app's table holds them, or the key itself when no table does,
    /// which no control's label matches.
    func word(_ key: String) -> String {
        guard
            let path = Bundle(for: LanguageTables.self).path(forResource: rawValue, ofType: "lproj"),
            let table = Bundle(path: path)
        else {
            return key
        }
        return table.localizedString(forKey: key, value: key, table: nil)
    }
}

/// A class in the test bundle, for finding the bundle the tables are copied into.
private final class LanguageTables {}
