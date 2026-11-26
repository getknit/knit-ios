import KnitStore
import Testing

@testable import KnitAppCore

/// The containers a note's bytes open as before any of Apple's parsers sees them (ADR 2026-11.9847): ADTS, as both apps
/// record a note, and MPEG-4 audio, as a picked `.m4a`. Everything else reaches no decoder and no player.
@Suite struct VoiceContainerTests {
    /// An `ftyp` box naming `brand`, as an MPEG-4 file opens.
    static func ftyp(_ brand: String) -> [UInt8] {
        [0, 0, 0, 0x20] + Array("ftyp".utf8) + Array(brand.utf8) + [0, 0, 0, 0]
    }

    @Test func anADTSStreamIsADTS() {
        #expect(VoiceContainer.of(VoiceAudioTests.adts(2)) == .adts)
        #expect(VoiceContainer.of([0xFF, 0xF9]) == .adts, "MPEG-2's ID bit and a CRC still sync")
    }

    @Test(arguments: ["M4A ", "M4B ", "mp42", "isom"])
    func anMPEG4AudioFileIsMPEG4(brand: String) {
        #expect(VoiceContainer.of(Self.ftyp(brand)) == .mpeg4)
    }

    /// Every other container AudioToolbox would have guessed at, and bytes too short to say.
    @Test(arguments: [
        Array("RIFF\0\0\0\0WAVE".utf8),
        Array("caff\0\u{1}\0\0desc".utf8),
        Array("FORM\0\0\0\0AIFF".utf8),
        Array("ID3\u{4}\0\0\0\0\0\0".utf8),
        Array("#!AMR\n".utf8),
        Array("fLaC\0\0\0\"".utf8),
        [0xFF, 0xFB, 0x90, 0x64],
        [0xFF, 0xD8, 0xFF, 0xE0],
        ftyp("qt  "),
        ftyp("3gp4"),
        [0xFF],
        [],
    ])
    func anythingElseIsNone(bytes: [UInt8]) {
        #expect(VoiceContainer.of(bytes) == nil)
    }

    /// Bytes in no container say nothing, and the decoder is never asked.
    @Test func describingBytesInNoContainerAsksNoDecoder() {
        let decoder = SessionVoiceTests.FakeDecoder()
        #expect(decoder.describe(Array("RIFF\0\0\0\0WAVE".utf8)).isEmpty)
        #expect(decoder.asked.isEmpty)
    }
}
