import Testing

@testable import KnitAppCore

/// A voice note's waveform from what its decoder read (knit-next ADR 034): Android's buckets, its scale with the
/// percentile and the silence floor, and the clock its bubble shows. Android's `VoiceAudioTest` cases for the scale, ported.
@Suite struct VoicePeaksTests {
    /// A knock several times louder than the speech fills one bar, and the speech fills the rest.
    @Test func oneTransientDoesNotFlattenTheSpeech() {
        var speech = [Int64](repeating: 1000, count: VoicePeaks.count)
        speech[0] = 20_000
        let scale = VoicePeaks.scale(for: speech)
        #expect(scale == 1000)
        #expect(1000 * 255 / scale > 120)
    }

    /// A dead room isn't drawn as a confident waveform of nothing: its one click shows, and the rest stays flat.
    @Test func silenceIsNotAmplified() {
        var silence = [Int64](repeating: 4, count: VoicePeaks.count)
        silence[3] = 900
        let scale = VoicePeaks.scale(for: silence)
        #expect(scale == 900)
        #expect(4 * 255 / scale < 30)
    }

    @Test func anOrdinaryEnvelopeReachesTheTop() throws {
        let envelope = (0..<VoicePeaks.count).map { Int64(3000 + ($0 % 8) * 500) }
        let scale = VoicePeaks.scale(for: envelope)
        let loudest = try #require(envelope.max())
        #expect(loudest * 255 / scale >= 240)
        #expect(VoicePeaks.scale(for: [Int64](repeating: 0, count: VoicePeaks.count)) == 1, "never below 1")
    }

    /// knit-next's `every bar of a short note gets the samples of its own time, even where a buffer is wider than a bar`
    /// (`VoiceAudioTest.kt:97` at `main`): a 2,944 ms note at 16 kHz decodes to 46 buffers of 1024 samples, 64 ms each, over
    /// 64 bars 46 ms wide. Filing each buffer whole under its start time left every third or fourth bar empty.
    @Test func everyBarOfAShortNoteGetsTheSamplesOfItsOwnTime() throws {
        let rate = 16_000
        let frames = 46
        var waveform = try #require(VoicePeaks.Waveform(totalMilliseconds: frames * 1024 * 1000 / rate))
        for buffer in 0..<frames {
            let start = Int64(buffer * 1024) * 1_000_000 / Int64(rate)
            let filed = waveform.file([Int16](repeating: 1000, count: 1024), startMicroseconds: start, rate: rate, channels: 1)
            #expect(filed)
        }
        #expect(waveform.buckets.allSatisfy { $0 == 1000 }, "bars \(waveform.buckets)")
        #expect(waveform.bars == [UInt8](repeating: 255, count: VoicePeaks.count))
    }

    /// knit-next's `stereo buckets by frame, and a ragged or hostile buffer files in range without throwing`
    /// (`VoiceAudioTest.kt:112`): a peer writes these numbers.
    @Test func stereoBucketsByFrameAndAStrayBufferFilesInRange() throws {
        var ragged = try #require(VoicePeaks.Waveform(totalMilliseconds: 1000))
        // Five samples over two channels: two whole frames and a last one cut short.
        let filed = ragged.file([1, Int16.min, 3, 4, 5], startMicroseconds: 0, rate: 48_000, channels: 2)
        #expect(filed)
        #expect(ragged.buckets[0] == 32_768, "Int16.min's magnitude, without overflow")
        // A buffer stamped past the note's end, at 1 Hz and with no channels, lands in the last bar; one stamped before its
        // start lands in the first.
        var late = try #require(VoicePeaks.Waveform(totalMilliseconds: 1000))
        late.file([Int16](repeating: 7, count: 8), startMicroseconds: 10_000_000, rate: 1, channels: 0)
        #expect(late.buckets.filter { $0 != 0 } == [7] && late.buckets[VoicePeaks.count - 1] == 7, "late \(late.buckets)")
        var early = try #require(VoicePeaks.Waveform(totalMilliseconds: 1000))
        early.file([Int16](repeating: 9, count: 8), startMicroseconds: -5_000_000, rate: 16_000, channels: 1)
        #expect(early.buckets[0] == 9)
        let none = ragged.file([Int16](), startMicroseconds: 0, rate: 16_000, channels: 1)
        #expect(!none, "an empty buffer holds no sample")
        // A sample far past the note's end at a fast rate still lands inside the bars.
        var long = try #require(VoicePeaks.Waveform(totalMilliseconds: 1))
        long.file([Int16](repeating: 5, count: 4096), startMicroseconds: Int64.max, rate: 96_000, channels: 8)
        #expect(long.buckets[VoicePeaks.count - 1] == 5)
    }

    /// Louder runs make taller bars, and the bars scale to the 95th percentile, as Android's do.
    @Test func louderRunsMakeTallerBars() throws {
        // 64 runs of 100 ms over a 6.4 s note: one a bar, each louder than the last.
        var waveform = try #require(VoicePeaks.Waveform(totalMilliseconds: 6400))
        for run in 0..<64 {
            let loudness = Int16(400 + run * 100)
            waveform.file([Int16](repeating: loudness, count: 1600), startMicroseconds: Int64(run) * 100_000, rate: 16_000, channels: 1)
        }
        let bars = try #require(waveform.bars)
        #expect(bars.count == VoicePeaks.count)
        // The 95th percentile is the 60th quietest, 6300, so the four loudest clip at the top.
        #expect(bars[0] == UInt8(400 * 255 / 6300))
        #expect(bars[59] == 255 && bars[63] == 255)
        #expect(bars == bars.sorted(), "louder runs make taller bars")
    }

    @Test func aNoteWithNoLengthOrNoSoundHasNoBars() throws {
        #expect(VoicePeaks.Waveform(totalMilliseconds: nil) == nil)
        #expect(VoicePeaks.Waveform(totalMilliseconds: 0) == nil)
        #expect(VoicePeaks.Waveform(totalMilliseconds: -1) == nil)
        #expect(VoicePeaks.Waveform(totalMilliseconds: .max) == nil, "a length no bar arithmetic can hold")
        #expect(try #require(VoicePeaks.Waveform(totalMilliseconds: 1000)).bars == nil, "nothing filed")
    }

    /// Stored bars read back as fractions, 255 at full height; a note with none draws Android's flat bars.
    @Test func barsReadBackAsHeights() {
        let heights = VoicePeaks.heights([0, 64, 128, 255])
        #expect(heights.count == 4)
        #expect(heights[0] == 0 && heights[3] == 1)
        #expect(heights[2] > heights[1])
        #expect(VoicePeaks.heights(nil) == Array(repeating: 0.12, count: 64))
        #expect(VoicePeaks.heights([]) == Array(repeating: 0.12, count: 64))
    }

    /// `m:ss` rounded to the nearest second, as Android's `formatDuration` writes it.
    @Test func theClockRoundsToTheSecond() {
        #expect(VoicePeaks.clock(milliseconds: 0) == "0:00")
        #expect(VoicePeaks.clock(milliseconds: 499) == "0:00")
        #expect(VoicePeaks.clock(milliseconds: 500) == "0:01")
        #expect(VoicePeaks.clock(milliseconds: 42_400) == "0:42")
        #expect(VoicePeaks.clock(milliseconds: 299_600) == "5:00")
        #expect(VoicePeaks.clock(milliseconds: 4_500_000) == "75:00")
        #expect(VoicePeaks.clock(milliseconds: -1) == "0:00")
        #expect(!VoicePeaks.clock(milliseconds: .max).isEmpty)
    }
}
