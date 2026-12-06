import Foundation
import Testing

/// Post-quantum is off by default in a store build until a later order turns releases on (the `pqxdh` contract, §2, revision
/// 43). `LaunchOptions.postQuantumDefault` is a Bool the compiler inlines, so `check_release_app` reads the compiled default
/// by the line logged beside it: the release arm's line must be in a Release binary and the debug arm's must not. This pins,
/// on Linux, that each line sits in its own arm of one `#if DEBUG` beside its value, that no other source holds either, that
/// the app logs it, and that the gate greps for both.
@Suite struct PostQuantumDefaultGateTests {
    private static let home = "Sources/KnitAppCore/Demo/LaunchOptions.swift"
    private static let debugLine = "post-quantum is on by default in this debug build"
    private static let releaseLine = "post-quantum is off by default in this release build"

    @Test func eachArmOfTheDefaultHoldsItsValueAndItsLine() throws {
        let lines = try RepoFiles.text(Self.home).components(separatedBy: "\n")
        let debug = SpoolNetIsolationTests.debugOnly(lines)
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let value = { (literal: String) in trimmed.indices.filter { trimmed[$0] == "public static let postQuantumDefault = \(literal)" } }
        let line = { (text: String) in trimmed.indices.filter { trimmed[$0].hasSuffix("= \"\(text)\"") } }
        let (on, off, onLine, offLine) = (value("true"), value("false"), line(Self.debugLine), line(Self.releaseLine))
        try #require(on.count == 1 && off.count == 1 && onLine.count == 1 && offLine.count == 1, "one of each in \(Self.home)")
        #expect(debug[on[0]] && debug[onLine[0]], "on and its line compile only under DEBUG")
        #expect(!debug[off[0]] && !debug[offLine[0]], "off and its line compile only outside it")
        let arm = { (index: Int) in trimmed[..<index].lastIndex { $0.hasPrefix("#if") || $0.hasPrefix("#else") } }
        let opening = try #require(arm(on[0]))
        #expect(trimmed[opening] == "#if DEBUG" && arm(onLine[0]) == opening, "on and its line share the #if DEBUG arm")
        let other = try #require(arm(off[0]))
        #expect(trimmed[other] == "#else" && arm(offLine[0]) == other && other > opening, "off and its line share its #else")
        #expect(!trimmed[opening..<other].contains { $0.hasPrefix("#if") && $0 != "#if DEBUG" }, "no arm nested between them")
    }

    @Test func theAppLogsTheLineAndTheReleaseGateGrepsForBoth() throws {
        #expect(Self.debugLine.utf8.count > 15 && Self.releaseLine.utf8.count > 15, "stored whole, not inside the instructions")
        #expect(try RepoFiles.text("Sources/Knit/App/AppEnvironment.swift").contains("LaunchOptions.postQuantumDefaultLine)"))
        let gate = try RepoFiles.text("scripts/check.sh")
        let release = try #require(gate.range(of: "check_release_app() {"))
        for text in [Self.debugLine, Self.releaseLine] {
            #expect(gate[release.upperBound...].contains("\"\(text)\""), "check_release_app greps a store build for \(text)")
        }
        let sources = try PackageManifest.swiftFiles(under: RepoFiles.root.appendingPathComponent("Sources"))
        #expect(sources.contains(Self.home), "the walk found the sources")
        for path in sources where path != Self.home {
            let text = try RepoFiles.text(path)
            #expect(!text.contains(Self.debugLine) && !text.contains(Self.releaseLine), "\(path) holds a default's line")
        }
    }
}
