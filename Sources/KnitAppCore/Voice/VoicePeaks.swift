/// A voice note's waveform: 64 bar heights, from 0 to 255, read from its decoded sound on each phone and kept on its
/// messages, never carried (knit-next ADR 034). Knit for Android's `VoiceAudio.peaks`, whose rules this ports, so the
/// same note draws the same shape on both. The decoding is the app's (`Sources/Knit/Voice/`); this takes what it read.
public enum VoicePeaks {
    /// Bars in a waveform (`VoiceAudio.PEAK_COUNT`).
    public static let count = 64

    /// The height a bar is drawn at, as a fraction, when a note has no waveform: Android's `FLAT_WAVEFORM`
    /// (`VoiceNote.kt:84`).
    public static let flatBar = 0.12

    /// The percentile a waveform is scaled to, so one knock or click doesn't flatten the speech around it
    /// (`NORMALISE_PERCENTILE`).
    static let percentile = 95

    /// A 16-bit magnitude below which the scale's percentile means a silent room rather than quiet speech, about 1% of
    /// full scale (`SILENCE_FLOOR`).
    static let silenceFloor: Int64 = 328

    /// The tallest bar.
    private static let fullBar: Int64 = 255

    /// Microseconds in a millisecond.
    private static let microsecondsPerMillisecond: Int64 = 1000

    /// Milliseconds in a second, and half of one, which rounds a clock to the nearest second.
    private static let millisecondsPerSecond = 1000
    private static let halfSecond = 500

    /// Seconds in a minute, and the first that takes a single digit after the colon.
    private static let secondsPerMinute = 60
    private static let tenSeconds = 10

    /// Microseconds in a second, which places a sample in time by its frame and rate.
    private static let microsecondsPerSecond: Int64 = 1_000_000

    /// A note's bars as its sound is decoded (`fillBuckets`, `VoiceAudio.kt:164-196` at knit-next `main`, `f0192416a`): every
    /// 16-bit sample raises the bar of its own time, and a bar keeps the loudest it was handed. One AAC frame is 1024
    /// samples, 64 ms at the recorder's 16 kHz, wider than a bar of any note under about four seconds, so a run filed whole
    /// under its start left every third or fourth bar of a short note empty, on both phones, until Android filed by sample.
    public struct Waveform: Sendable {
        /// The note's length, in microseconds.
        private let total: Int64
        /// Each bar's loudest sample so far, readable to the tests (`VoiceAudioTest` reads Kotlin's array).
        private(set) var buckets = [Int64](repeating: 0, count: VoicePeaks.count)
        private var heard = false

        /// A waveform for a note `totalMilliseconds` long, or `nil` when the length is unknown, not positive, or more than
        /// a bar's arithmetic can hold.
        public init?(totalMilliseconds: Int?) {
            guard let totalMilliseconds, totalMilliseconds > 0,
                !Int64(totalMilliseconds).multipliedReportingOverflow(by: microsecondsPerMillisecond * Int64(count)).overflow
            else {
                return nil
            }
            total = Int64(totalMilliseconds) * microsecondsPerMillisecond
        }

        /// Files `samples`, 16-bit with `channels` interleaved at `rate` Hz, the first of them `startMicroseconds` into the
        /// note, each frame under the bar of its own time. A peer's bytes set these numbers, so a rate or channel count
        /// below 1, a time outside the note and a ragged last frame all file in range, and `Int16.min` counts as 32768.
        /// Answers whether `samples` held any sample.
        @discardableResult
        public mutating func file(_ samples: [Int16], startMicroseconds: Int64, rate: Int, channels: Int) -> Bool {
            file(samples[...], startMicroseconds: startMicroseconds, rate: rate, channels: channels)
        }

        /// ``file(_:startMicroseconds:rate:channels:)`` over a decoder's buffer as it lies: a concrete slice, so the loop over
        /// every sample of a note is compiled for it rather than reached through a generic's witnesses.
        @discardableResult
        public mutating func file(_ samples: ArraySlice<Int16>, startMicroseconds: Int64, rate: Int, channels: Int) -> Bool {
            guard !samples.isEmpty else {
                return false
            }
            heard = true
            let width = max(channels, 1)
            let start = min(max(startMicroseconds, 0), total)
            var frame: Int64 = 0
            var index = samples.startIndex
            while index != samples.endIndex {
                let offset = rate > 0 ? frame * VoicePeaks.microsecondsPerSecond / Int64(rate) : 0
                let time = min(start + min(offset, total), total)
                let bucket = min(Int(time * Int64(VoicePeaks.count) / total), VoicePeaks.count - 1)
                var filed = 0
                while filed < width, index != samples.endIndex {
                    buckets[bucket] = max(buckets[bucket], abs(Int64(samples[index])))
                    index = samples.index(after: index)
                    filed += 1
                }
                frame += 1
            }
            return true
        }

        /// The bars, or `nil` when nothing was filed.
        public var bars: [UInt8]? {
            guard heard else {
                return nil
            }
            let scale = VoicePeaks.scale(for: buckets)
            return buckets.map { UInt8(min($0 * VoicePeaks.fullBar / scale, VoicePeaks.fullBar)) }
        }
    }

    /// What the bars divide by (`scaleFor`, `VoiceAudio.kt:232-237`): the 95th percentile, so a transient fills one bar
    /// and the speech the rest, unless that percentile is below ``silenceFloor``. A room that quiet is shown by its true
    /// peak, so the one click shows and the rest stays flat. Never below 1.
    static func scale(for buckets: [Int64]) -> Int64 {
        let sorted = buckets.sorted()
        guard let loudest = sorted.last else {
            return 1
        }
        let middle = sorted[(sorted.count - 1) * percentile / 100]
        return max(middle >= silenceFloor ? middle : loudest, 1)
    }

    /// The heights to draw, as fractions from 0 to 1: `bars` read back (`decodePeaks`), or ``count`` flat bars when a note
    /// has none.
    public static func heights(_ bars: [UInt8]?) -> [Double] {
        guard let bars, !bars.isEmpty else {
            return Array(repeating: flatBar, count: count)
        }
        return bars.map { Double($0) / Double(fullBar) }
    }

    /// A length as a voice bubble shows it, `m:ss` rounded to the nearest second, with no hours (`formatDuration`,
    /// `VoiceNote.kt:695-700`): 0:00, 0:42, 4:59, 75:00.
    public static func clock(milliseconds: Int) -> String {
        let seconds = (min(max(milliseconds, 0), Int.max - halfSecond) + halfSecond) / millisecondsPerSecond
        let past = seconds % secondsPerMinute
        return "\(seconds / secondsPerMinute):\(past < tenSeconds ? "0" : "")\(past)"
    }
}
