#if os(iOS)
    import AVFAudio
    import KnitAppCore

    /// The microphone's permission, as the recorder asks it (knit-next ADR 034's `MicGate`): read on the press that needs
    /// it, and asked without recording, since the finger has gone by the time the answer comes.
    internal struct DeviceMicrophone: MicrophoneAccess {
        var authorization: MicrophoneAuthorization {
            switch AVAudioApplication.shared.recordPermission {
            case .undetermined:
                .notDetermined
            case .granted:
                .allowed
            case .denied:
                .denied
            @unknown default:
                .denied
            }
        }

        func request() async -> MicrophoneAuthorization {
            await AVAudioApplication.requestRecordPermission() ? .allowed : .denied
        }
    }
#endif
