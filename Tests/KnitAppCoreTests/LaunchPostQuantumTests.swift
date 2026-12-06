import KnitAppCore
import Testing

/// `-pq on` and `-pq off`, a debug build's post-quantum switch (the `pqxdh` contract, §2), kept for every launch after it
/// that names none, as `-ratchet`'s is. With neither it is the build's default (revision 43): on in a Debug build, which
/// `swift test` builds, and off in a Release one, which `scripts/check.sh release` pins in the binary; the engine's gate
/// keeps it off below iOS 26.
@Suite struct LaunchPostQuantumTests {
    @Test func theArgumentDecidesAndIsTheChoiceToKeep() {
        for stored in [nil, .off, .on] as [LaunchOptions.Choice?] {
            let on = LaunchOptions(arguments: ["Knit", "-pq", "on"], storedPostQuantum: stored)
            let off = LaunchOptions(arguments: ["Knit", "-pq", "off"], storedPostQuantum: stored)
            #expect(on.postQuantum && on.postQuantumChoice == .on, "on, over \(String(describing: stored))")
            #expect(!off.postQuantum && off.postQuantumChoice == .off, "off, over \(String(describing: stored))")
        }
    }

    @Test func aLaunchThatNamesNoChoiceTakesTheKeptOne() {
        let kept = LaunchOptions(arguments: ["Knit"], storedPostQuantum: .on)
        #expect(kept.postQuantum && kept.postQuantumChoice == nil)
        #expect(!LaunchOptions(arguments: ["Knit"], storedPostQuantum: .off).postQuantum)
    }

    @Test func withNeitherTheSwitchIsTheBuildsDefaultAndTheRatchetIsItsOwn() {
        #if DEBUG
            #expect(LaunchOptions.postQuantumDefault, "on in a debug build")
            #expect(LaunchOptions.postQuantumDefaultLine == "post-quantum is on by default in this debug build")
        #else
            #expect(!LaunchOptions.postQuantumDefault, "off in a release build until a later order turns releases on")
            #expect(LaunchOptions.postQuantumDefaultLine == "post-quantum is off by default in this release build")
        #endif
        let release = LaunchOptions(arguments: [])
        #expect(release.postQuantum == LaunchOptions.postQuantumDefault && release.postQuantumChoice == nil, "what a release build reads")
        #expect(LaunchOptions(arguments: ["Knit"]).postQuantum == LaunchOptions.postQuantumDefault, "a debug build with nothing kept")
        let both = LaunchOptions(arguments: ["Knit", "-pq", "on", "-ratchet", "off"])
        #expect(both.postQuantum && !both.ratchet, "the engine turns post-quantum off without the ratchet, not the options")
    }

    @Test(arguments: [["Knit", "-pq"], ["Knit", "-pq", "yes"], ["Knit", "-pq", "-seedDemo"]])
    func aMalformedValueChoosesNothing(arguments: [String]) {
        let none = LaunchOptions(arguments: arguments)
        #expect(none.postQuantum == LaunchOptions.postQuantumDefault && none.postQuantumChoice == nil, "the default")
        #expect(!LaunchOptions(arguments: arguments, storedPostQuantum: .off).postQuantum, "the kept choice")
    }
}
