#if os(iOS)
    import Foundation
    import KnitAppCore

    /// ``AppPreferences`` in UserDefaults, which goes with the app when it is deleted: a reinstall onboards again.
    internal final class DefaultsPreferences: AppPreferences {
        private static let onboardedKey = "hasOnboarded"
        private static let filtersKey = "filtersContent"
        private static let termsKey = "acceptedTerms"
        private static let linkPreviewsKey = "linkPreviews"
        private static let locationConsentKey = "locationConsented"
        private static let locationRoomConsentKey = "locationRoomConsented"

        // UserDefaults is thread-safe, as its documentation says; its declaration just isn't Sendable.
        nonisolated(unsafe) private let defaults = UserDefaults.standard

        var hasOnboarded: Bool {
            get { defaults.bool(forKey: Self.onboardedKey) }
            set { defaults.set(newValue, forKey: Self.onboardedKey) }
        }

        /// On until someone turns it off, as Android's `contentFilteringEnabled` is: a key never written reads as on.
        var filtersContent: Bool {
            get { defaults.object(forKey: Self.filtersKey) as? Bool ?? true }
            set { defaults.set(newValue, forKey: Self.filtersKey) }
        }

        /// 0, a key never written, until the user agrees to the terms (ADR 2026-10.cgm3).
        var acceptedTerms: Int {
            get { defaults.integer(forKey: Self.termsKey) }
            set { defaults.set(newValue, forKey: Self.termsKey) }
        }

        /// Off, a key never written, until someone turns it on, as Android's `linkPreviewsEnabled` is (ADR 2026-11.hcvg).
        var linkPreviews: Bool {
            get { defaults.bool(forKey: Self.linkPreviewsKey) }
            set { defaults.set(newValue, forKey: Self.linkPreviewsKey) }
        }

        /// Whether Send Your Location's disclosure was accepted for direct messages and groups (ADR 2026-11.6rgb, P3): off, a
        /// key never written, until the user taps Continue. Debug builds kept it under `debug.location.consented` before it
        /// shipped (ADR 2026-11.j45a); that key is left unread, so such an install sees the disclosure once more.
        var locationConsented: Bool {
            get { defaults.bool(forKey: Self.locationConsentKey) }
            set { defaults.set(newValue, forKey: Self.locationConsentKey) }
        }

        /// Whether Nearby's disclosure was accepted, kept apart from ``locationConsented`` as the composer asks for it.
        var locationRoomConsented: Bool {
            get { defaults.bool(forKey: Self.locationRoomConsentKey) }
            set { defaults.set(newValue, forKey: Self.locationRoomConsentKey) }
        }

        /// Internet relays' list as the bytes kept, in a build that carries relays alone (`KNIT_RELAYS`, ADR 2026-11.adrq, P6
        /// and G6b): a build without them reads and keeps none. Bytes that do not read as a list are left as they are
        /// (``StoredRelayBook/unreadable``), never written over.
        var relayBookData: Data? {
            get {
                #if KNIT_RELAYS
                    defaults.data(forKey: Self.relayBookKey)
                #else
                    nil
                #endif
            }
            set {
                #if KNIT_RELAYS
                    defaults.set(newValue, forKey: Self.relayBookKey)
                #endif
            }
        }

        #if KNIT_RELAYS
            // `scripts/check.sh release` reads this key to learn that a Release build keeps the relay list. Its `debug.` prefix
            // is from when only a debug build had relays, kept so a lab phone's list survives.
            private static let relayBookKey = "debug.spool.relays"
        #endif
    }
#endif
