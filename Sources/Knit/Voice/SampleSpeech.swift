#if os(iOS)
    import Foundation
    import KnitAppCore

    /// The sample chats' voice notes, read from `SampleMedia` in the app's bundle, which every build carries (ADR
    /// 2026-11.9847): lines a synthetic voice spoke, so nobody's own voice is in them. AAC-LC in ADTS at 16 kHz mono, as
    /// the recorder makes a note.
    internal enum SampleSpeech {
        /// The bytes of `speech`'s clip, or `nil` without it.
        static func clip(_ speech: DemoSpeech) -> [UInt8]? {
            Bundle.main.url(forResource: speech.rawValue, withExtension: "aac", subdirectory: "SampleMedia")
                .flatMap { try? Data(contentsOf: $0) }
                .map { [UInt8]($0) }
        }
    }
#endif
