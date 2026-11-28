public import KnitStore

/// Where a voice note's sound is decoded: AudioToolbox in the app, a stand-in in tests. Its samples give the waveform, and
/// a container's stated length times audio that has no ADTS headers to count, such as a file someone picked on Android
/// (`VoiceAudio.containerDurationMs`).
public protocol VoiceDecoder: Sendable {
    /// Files the decoded sound of `bytes` into `waveform` as it is read, each decoder output as it comes, and answers
    /// whether any of it decoded (`decodeChunks`).
    func decode(_ bytes: [UInt8], into waveform: inout VoicePeaks.Waveform) -> Bool
    /// How long the first audio track in `bytes` says it plays, in milliseconds, or `nil` when it says nothing.
    func containerMilliseconds(of bytes: [UInt8]) -> Int?
}

extension VoiceDecoder {
    /// What `bytes` say about themselves (`VoiceAudio.describe`): the length from their ADTS headers, or else from their
    /// container, and the waveform over that length. Either half may be missing, as on Android. Bytes in no container
    /// this phone opens say nothing, and reach no decoder (``VoiceContainer``).
    public func describe(_ bytes: [UInt8]) -> VoiceDescription {
        guard VoiceContainer.of(bytes) != nil else {
            return VoiceDescription(durationMs: nil, peaks: nil)
        }
        let length = VoiceAudio.durationMs(adts: bytes) ?? containerMilliseconds(of: bytes)
        guard var waveform = VoicePeaks.Waveform(totalMilliseconds: length), decode(bytes, into: &waveform) else {
            return VoiceDescription(durationMs: length, peaks: nil)
        }
        return VoiceDescription(durationMs: length, peaks: waveform.bars)
    }
}

/// What the app hands the session for voice notes: the microphone, its permission, the one player and the decoder. Every
/// build of the app hands one since voice notes were approved for the store (ADR 2026-11.9847). A session handed none,
/// as in a test, has no mic, keeps the tile that says it can't play a voice message, and describes nothing.
@preconcurrency
@MainActor
public struct VoiceNotes {
    /// Where a note is recorded.
    public let capture: any VoiceCapture
    /// Whether the microphone may be used.
    public let access: any MicrophoneAccess
    /// The app's one player.
    public let playback: VoicePlayback
    /// Where a note's sound is decoded.
    public let decoder: any VoiceDecoder
    /// The monotonic clock, in milliseconds, that times a recording.
    public let now: () -> Int64

    /// Voice notes recorded by `capture` once `access` allows, played by `playback`, decoded by `decoder`, timed by `now`.
    public init(
        capture: any VoiceCapture, access: any MicrophoneAccess, playback: VoicePlayback, decoder: any VoiceDecoder,
        now: @escaping () -> Int64
    ) {
        self.capture = capture
        self.access = access
        self.playback = playback
        self.decoder = decoder
        self.now = now
    }

    /// A recorder for one thread's composer.
    public func recorder() -> VoiceRecorder {
        VoiceRecorder(capture: capture, access: access, decoder: decoder, now: now)
    }
}
