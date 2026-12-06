import KnitAppCore
import Testing

/// `-pq on` and `-pq off`, a debug build's post-quantum switch (the `pqxdh` contract, §2), kept for every launch after it
/// that names none, as `-ratchet`'s is. On with neither, as a release build always is since the paired change's interop
/// run passed (revision 35); the engine's gate keeps it off below iOS 26.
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

    @Test func withNeitherTheSwitchIsOnAndTheRatchetIsItsOwn() {
        #expect(LaunchOptions.postQuantumDefault)
        #expect(LaunchOptions(arguments: []).postQuantum && LaunchOptions(arguments: []).postQuantumChoice == nil, "a release build")
        #expect(LaunchOptions(arguments: ["Knit"]).postQuantum, "a debug build with nothing kept")
        let both = LaunchOptions(arguments: ["Knit", "-pq", "on", "-ratchet", "off"])
        #expect(both.postQuantum && !both.ratchet, "the engine turns post-quantum off without the ratchet, not the options")
    }

    @Test(arguments: [["Knit", "-pq"], ["Knit", "-pq", "yes"], ["Knit", "-pq", "-seedDemo"]])
    func aMalformedValueChoosesNothing(arguments: [String]) {
        let none = LaunchOptions(arguments: arguments)
        #expect(none.postQuantum && none.postQuantumChoice == nil, "the default")
        #expect(!LaunchOptions(arguments: arguments, storedPostQuantum: .off).postQuantum, "the kept choice")
    }
}
