#if os(iOS)
    import KnitAppCore
    import KnitMesh

    extension AppEnvironment {
        /// Voice notes, in every build since they were approved for the store (ADR 2026-11.9847). Under `-demoVoice`, which
        /// only a debug build reads, the mic records `demoClip`, the microphone allowed.
        static func voiceNotes(log: any KnitLog, demoClip: [UInt8]?) -> VoiceNotes? {
            let clock = SystemClock()
            return VoiceNotes(
                capture: demoClip.map { DemoVoiceCapture(clip: $0) } ?? EngineVoiceCapture(log: log),
                access: demoClip == nil ? DeviceMicrophone() : DemoMicrophone(),
                playback: VoicePlayback(output: PlayerVoiceOutput(log: log)),
                decoder: ToolboxVoiceDecoder()
            ) { clock.monotonicMilliseconds() }
        }
    }
#endif
