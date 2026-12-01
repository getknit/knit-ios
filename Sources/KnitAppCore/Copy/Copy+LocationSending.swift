import Foundation

// Sending a location (knit-next's `chat_attach_location` and `chat_location_*` strings, ADR 2026-11.6rgb, P3), apart from
// `Copy+Location.swift` only to keep that file short. In every build since the send half shipped (ADR 2026-11.j45a).
extension Copy.Location {
    /// The thread's ⋯ menu, for VoiceOver. Android's overflow says "More options".
    public static var more: String {
        NSLocalizedString(
            "location.more",
            bundle: .main,
            value: "More",
            comment: "Chat: VoiceOver's name for the thread's ⋯ menu"
        )
    }

    /// The menu item that stages this phone's location in the composer (`chat_attach_location`).
    public static var send: String {
        NSLocalizedString(
            "location.send",
            bundle: .main,
            value: "Send Your Location",
            comment: "Chat: the ⋯ menu's item that adds your location to the message"
        )
    }

    /// The staged location while the first reading is sought (`chat_location_finding`).
    public static var finding: String {
        NSLocalizedString(
            "location.finding",
            bundle: .main,
            value: "Finding your location…",
            comment: "Chat: the composer's location before it has one"
        )
    }

    /// How rough a location is under Approximate Location (`chat_location_approximate`).
    public static func approximate(_ distance: String) -> String {
        Copy.format(
            NSLocalizedString(
                "location.approximate",
                bundle: .main,
                value: "Approximate, to about %@",
                comment: "Chat: under the composer's location when Knit may read only an approximate one; %@ is a distance"
            ),
            distance
        )
    }

    /// How to sharpen it (`chat_location_precise_hint`), on its own line under ``approximate(_:)``.
    public static var preciseHint: String {
        NSLocalizedString(
            "location.precise-hint",
            bundle: .main,
            value: "Turn on Precise Location for Knit in Settings to narrow it down.",
            comment: "Chat: under an approximate location in the composer"
        )
    }

    /// How sure a frozen location is and when it was read (`chat_location_as_of`).
    public static func asOf(_ accuracy: String, _ time: String) -> String {
        Copy.format(
            NSLocalizedString(
                "location.as-of",
                bundle: .main,
                value: "%1$@, as of %2$@",
                comment: "Chat: the composer's location once found; %1$@ is how accurate it is, %2$@ the time it was read"
            ),
            accuracy,
            time
        )
    }

    /// The window closed with nothing (`chat_location_failed`).
    public static var failed: String {
        NSLocalizedString(
            "location.failed",
            bundle: .main,
            value: "Couldn't find your location. Try somewhere with a clear view of the sky.",
            comment: "Chat: the composer's location when none was found in time"
        )
    }

    /// Another window after a failure (`chat_location_retry`).
    public static var tryAgain: String {
        NSLocalizedString(
            "location.try-again",
            bundle: .main,
            value: "Try Again",
            comment: "Chat: looks for your location again"
        )
    }

    /// A fresh reading for a frozen one (`chat_location_refresh`).
    public static var refresh: String {
        NSLocalizedString(
            "location.refresh",
            bundle: .main,
            value: "Refresh",
            comment: "Chat: reads your location again"
        )
    }

    /// Location Services off for the whole phone (`chat_location_off`). iOS has no public link to their switch, so the
    /// line names the way.
    public static var servicesOff: String {
        NSLocalizedString(
            "location.services-off",
            bundle: .main,
            value: "Location Services are off on this iPhone. Turn them on in Settings, under Privacy & Security.",
            comment: "Chat: the composer's location while Location Services are off"
        )
    }

    /// Who a location in a DM or a group reaches (`chat_location_scope_chat`).
    public static var scopeChat: String {
        NSLocalizedString(
            "location.scope.chat",
            bundle: .main,
            value: "Sent only to this chat",
            comment: "Chat: under the composer's location in a DM or a group"
        )
    }

    /// Who a location in Nearby reaches (`chat_location_scope_room`).
    public static var scopeRoom: String {
        NSLocalizedString(
            "location.scope.room",
            bundle: .main,
            value: "Everyone nearby will see your exact location",
            comment: "Chat: under the composer's location in Nearby"
        )
    }

    /// The composer's cross on the location (`chat_location_remove`).
    public static var remove: String {
        NSLocalizedString(
            "location.remove",
            bundle: .main,
            value: "Remove Location",
            comment: "Chat: takes the location out of the message"
        )
    }

    /// The staged location for VoiceOver: its coordinates, its state and who it reaches (`chat_location_staged_desc`).
    public static func staged(_ summary: String) -> String {
        Copy.format(
            NSLocalizedString(
                "location.staged",
                bundle: .main,
                value: "Your location: %@",
                comment: "Chat: VoiceOver's name for the location in the composer; %@ lists its coordinates, state and who sees it"
            ),
            summary
        )
    }

    /// Send before a first reading (`chat_location_not_ready`).
    public static var notReadyTitle: String {
        NSLocalizedString(
            "location.not-ready.title",
            bundle: .main,
            value: "Still Finding Your Location",
            comment: "Chat: alert when Send waits for a location"
        )
    }

    /// What the alert says the user can do.
    public static var notReadyBody: String {
        NSLocalizedString(
            "location.not-ready.body",
            bundle: .main,
            value: "Your message stays in the composer. Send it once your location shows, or remove the location to send it now.",
            comment: "Chat: alert body when Send waits for a location"
        )
    }

    /// The grant refused (`chat_location_denied_title`).
    public static var refusedTitle: String {
        NSLocalizedString(
            "location.refused.title",
            bundle: .main,
            value: "Location Access Is Off",
            comment: "Chat: alert when Knit may not read the location"
        )
    }

    /// The way back (`chat_location_denied_settings`).
    public static var refusedBody: String {
        NSLocalizedString(
            "location.refused.body",
            bundle: .main,
            value: "To send where you are, allow Location for Knit in Settings. Knit reads it only when you tap Send Your Location.",
            comment: "Chat: alert body when Knit may not read the location; an Open Settings button follows"
        )
    }
}

extension Copy {
    /// The disclosure Send Your Location opens with, the first time on this install (`chat_location_consent_*`, ADR
    /// 2026-11.6rgb, P3): what goes out, when Knit reads it, and who sees it in the thread.
    public enum LocationConsent {
        /// Its title (`chat_location_consent_title`).
        public static var title: String {
            NSLocalizedString(
                "location.consent.title",
                bundle: .main,
                value: "Send Your Location?",
                comment: "Chat: title of the first-use location disclosure"
            )
        }

        /// Its first heading (`chat_location_consent_can_title`).
        public static var whatTitle: String {
            NSLocalizedString(
                "location.consent.what.title",
                bundle: .main,
                value: "What goes out",
                comment: "Location disclosure: heading"
            )
        }

        /// What a location carries (`chat_location_consent_can_body`).
        public static var whatBody: String {
            NSLocalizedString(
                "location.consent.what.body",
                bundle: .main,
                value: "Your exact position and how accurate it is, in one message. Whoever gets it can open it in a maps app.",
                comment: "Location disclosure: what a shared location carries"
            )
        }

        /// Its second heading (`chat_location_consent_cannot_title`).
        public static var whenTitle: String {
            NSLocalizedString(
                "location.consent.when.title",
                bundle: .main,
                value: "When Knit reads it",
                comment: "Location disclosure: heading"
            )
        }

        /// When the location is read (`chat_location_consent_cannot_body`).
        public static var whenBody: String {
            NSLocalizedString(
                "location.consent.when.body",
                bundle: .main,
                value: "Only after you tap Send Your Location, until you send it or leave the chat. Never in the background.",
                comment: "Location disclosure: when Knit reads the location"
            )
        }

        /// Who a location in a DM or a group reaches (`chat_location_consent_scope_chat`).
        public static var scopeChat: String {
            NSLocalizedString(
                "location.consent.scope.chat",
                bundle: .main,
                value: """
                    It goes only to the people in this chat, end-to-end encrypted like every other message here. iOS may ask for \
                    permission next.
                    """,
                comment: "Location disclosure in a DM or a group: who sees it"
            )
        }

        /// Who a location in Nearby reaches (`chat_location_consent_scope_room`): Bluetooth range, the phones that carry the
        /// room's posts for 6 hours, a LoRa board past that, and a signature that ties it to the sender.
        public static var scopeRoom: String {
            NSLocalizedString(
                "location.consent.scope.room",
                bundle: .main,
                value: """
                    In Nearby, everyone in Bluetooth range sees it, unencrypted. Each phone that gets it keeps it and passes it on to \
                    people who arrive over the next 6 hours, and an Android phone with a LoRa radio can carry it farther. It's \
                    signed, so it's tied to you. iOS may ask for permission next.
                    """,
                comment: "Location disclosure in Nearby: who sees it"
            )
        }

        /// Its accept (`chat_location_consent_accept`).
        public static var accept: String {
            NSLocalizedString(
                "location.consent.continue",
                bundle: .main,
                value: "Continue",
                comment: "Location disclosure: goes on to send it"
            )
        }

        /// Its decline (`chat_location_consent_decline`), which records nothing.
        public static var notNow: String {
            NSLocalizedString(
                "location.consent.not-now",
                bundle: .main,
                value: "Not now",
                comment: "Location disclosure: closes it, sending nothing"
            )
        }
    }
}
