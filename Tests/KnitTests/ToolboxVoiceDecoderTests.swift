#if canImport(AudioToolbox)
    import Foundation
    import KnitAppCore
    import KnitStore
    import Testing

    @testable import Knit

    /// The app's voice decoder on Apple's own AudioToolbox, on the Mac, against bytes a peer could send (ADR 2026-11.9847):
    /// a note decodes as recorded, and bytes that lie about themselves, are cut short, are mutated at random or are in a
    /// container no note opens as say nothing or something bounded, and never trap. A trap here would be a crash on
    /// arrival and again at every launch, since a note left undescribed is read again.
    @Suite struct ToolboxVoiceDecoderTests {
        let decoder = ToolboxVoiceDecoder()

        /// The repository's root, from this file's place in it.
        static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

        /// A sample chat's note, as `scripts/make-sample-voices.py` wrote it: ADTS at 16 kHz mono, 72 frames: 4,608 ms.
        static var adts: [UInt8] {
            get throws { try bytes("App/SampleMedia/voice-bottle.aac") }
        }

        /// The other sample note's speech in an MPEG-4 file, as a picked `.m4a` arrives: `ffmpeg -f ipod`, brand `M4A `.
        static var mpeg4: [UInt8] {
            get throws { try bytes("Tests/KnitTests/Fixtures/voice.m4a") }
        }

        /// The longest a note can say it lasts: the decoder's six-minute cap, with a second to spare for a container's
        /// own claim.
        static let longest = 361_000

        static func bytes(_ path: String) throws -> [UInt8] {
            [UInt8](try Data(contentsOf: root.appending(path: path)))
        }

        /// `bytes` with the `mp4a` sample entry's 16.16 rate set to `rate` Hz.
        static func mp4a(_ bytes: [UInt8], rate: UInt32) throws -> [UInt8] {
            let tag = Array("mp4a".utf8)
            let at = try #require((0..<(bytes.count - tag.count)).first { Array(bytes[$0..<$0 + tag.count]) == tag })
            var patched = bytes
            // The box opens four bytes before its type; the rate follows its header and 24 bytes of sample entry.
            let field = at - 4 + 8 + 24
            let fixed = rate << 16
            for byte in 0..<4 {
                patched[field + byte] = UInt8(truncatingIfNeeded: fixed >> (24 - 8 * byte))
            }
            return patched
        }

        /// Whether `description` is one a note could carry: no length, or one inside the cap, and bars only with a length.
        static func bounded(_ description: VoiceDescription) -> Bool {
            guard let length = description.durationMs else {
                return description.peaks == nil
            }
            return (0...longest).contains(length)
        }

        @Test func aRecordedNoteDecodesAsItPlays() throws {
            let described = decoder.describe(try Self.adts)
            let length = try #require(described.durationMs)
            #expect(length == 4608, "72 frames of 1024 at 16 kHz, read as \(length) ms")
            #expect(described.peaks?.count == VoicePeaks.count)
            var waveform = try #require(VoicePeaks.Waveform(totalMilliseconds: length))
            let decoded = decoder.decode(try Self.adts, into: &waveform)
            #expect(decoded, "the note's sound is read")
            #expect(waveform.bars == described.peaks, "and filed by sample, as describe files it")
        }

        @Test func aPickedMPEG4FileDecodesByItsContainer() throws {
            let bytes = try Self.mpeg4
            #expect(VoiceContainer.of(bytes) == .mpeg4)
            let length = try #require(decoder.containerMilliseconds(of: bytes))
            #expect((4400...4800).contains(length), "about as long as the ADTS note, read as \(length) ms")
            #expect(decoder.describe(bytes).peaks?.count == VoicePeaks.count)
        }

        /// Every container AudioToolbox parses that a note doesn't come in, opened with valid audio behind its signature
        /// where one is to hand, says nothing.
        @Test func otherContainersSayNothing() throws {
            let behind = try Self.adts
            let others: [[UInt8]] = [
                Array("RIFF".utf8) + [0x24, 0, 0, 0] + Array("WAVEfmt ".utf8) + behind,
                Array("caff".utf8) + [0, 1, 0, 0] + Array("desc".utf8) + behind,
                Array("FORM".utf8) + [0, 0, 0, 0] + Array("AIFF".utf8) + behind,
                Array("ID3".utf8) + [4, 0, 0, 0, 0, 0, 0] + behind,
                [0xFF, 0xFB, 0x90, 0x64] + behind,
                Array("#!AMR\n".utf8) + behind,
                [0, 0, 0, 0x1C] + Array("ftyp3gp4".utf8) + Array(try Self.mpeg4.dropFirst(12)),
            ]
            for bytes in others {
                #expect(decoder.describe(bytes).isEmpty)
                var waveform = try #require(VoicePeaks.Waveform(totalMilliseconds: 1000))
                let decoded = decoder.decode(bytes, into: &waveform)
                #expect(!decoded && waveform.bars == nil)
                #expect(decoder.containerMilliseconds(of: bytes) == nil)
            }
        }

        /// A note cut off anywhere, as a transfer that stopped would leave it.
        @Test func aNoteCutShortAnywhereNeverTraps() throws {
            for bytes in [try Self.adts, try Self.mpeg4] {
                for length in stride(from: 0, through: bytes.count, by: 97) {
                    #expect(Self.bounded(decoder.describe(Array(bytes.prefix(length)))))
                }
            }
        }

        /// An MPEG-4 file's sample entry claiming no rate, or one a second, never traps.
        @Test(arguments: [0, 1, 7349, 96_001, 65_535] as [UInt32])
        func aLyingSampleRateNeverTraps(rate: UInt32) throws {
            #expect(Self.bounded(decoder.describe(try Self.mp4a(try Self.mpeg4, rate: rate))))
        }

        /// Bytes mutated at random behind their signature, so each reaches AudioToolbox: a seeded run, so a failure
        /// repeats.
        @Test(arguments: ["adts", "mpeg4"])
        func mutatedNotesNeverTrap(source: String) throws {
            let original = source == "adts" ? try Self.adts : try Self.mpeg4
            var random = SplitMix(seed: 0x9847)
            for _ in 0..<1500 {
                var bytes = original
                for _ in 0..<Int.random(in: 1...16, using: &random) {
                    bytes[Int.random(in: 2..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
                }
                if Bool.random(using: &random) {
                    bytes = Array(bytes.prefix(Int.random(in: 12...bytes.count, using: &random)))
                }
                #expect(Self.bounded(decoder.describe(bytes)))
            }
        }
    }

    /// A seeded generator, so a mutation that traps traps again (Steele, Lea and Flood's SplitMix64).
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }
#endif
