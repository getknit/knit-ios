import Foundation

extension Copy {
    /// A location someone shared in a thread, as its card shows it (knit-next's `chat_location_*` strings, ADR
    /// 2026-11.6rgb). The card draws no map: the coordinates, how accurate the sender's phone said they were, and a tap
    /// that hands them to Maps.
    public enum Location {
        /// The card's title (`chat_location_card_label`).
        public static var title: String {
            NSLocalizedString(
                "location.card.title", bundle: .main, value: "Location", comment: "Chat: the title of a shared location's card")
        }

        /// How accurate the location is, by the distance its sender's phone gave (`chat_location_accuracy`).
        public static func accuracy(_ distance: String) -> String {
            format(
                NSLocalizedString(
                    "location.card.accuracy",
                    bundle: .main,
                    value: "Accurate to %@",
                    comment: "Chat: under a shared location's coordinates; %@ is a distance such as 12 m or 1.2 km"
                ),
                distance
            )
        }

        /// A distance under a kilometre, in whole metres (`distance_metres`).
        public static func metres(_ metres: Int) -> String {
            format(
                NSLocalizedString(
                    "location.distance.metres",
                    bundle: .main,
                    value: "%d m",
                    comment: "Chat: a distance in metres, under a shared location; %d is the number of metres"
                ),
                metres
            )
        }

        /// A distance of a kilometre or more, to one decimal (`distance_kilometres`).
        public static func kilometres(_ kilometres: Double) -> String {
            format(
                NSLocalizedString(
                    "location.distance.kilometres",
                    bundle: .main,
                    value: "%.1f km",
                    comment: "Chat: a distance in kilometres, under a shared location; %.1f is the number of kilometres"
                ),
                kilometres
            )
        }

        /// The card for VoiceOver: its coordinates, then how accurate they are when the sender said
        /// (`chat_location_card_desc`).
        public static func card(_ coordinates: String) -> String {
            format(
                NSLocalizedString(
                    "location.card",
                    bundle: .main,
                    value: "Location: %@",
                    comment: "Chat: VoiceOver's name for a shared location's card; %@ is its coordinates"
                ),
                coordinates
            )
        }

        /// What a tap on the card does, and its VoiceOver action (`chat_location_open_maps`).
        public static var openInMaps: String {
            NSLocalizedString(
                "location.open-maps",
                bundle: .main,
                value: "Open in Maps",
                comment: "Chat: opens a shared location in Apple Maps; the card's tap and its VoiceOver action"
            )
        }

        /// Copies the coordinates, from the bubble's menu and VoiceOver's actions (`chat_location_copy`).
        public static var copyCoordinates: String {
            NSLocalizedString(
                "location.copy",
                bundle: .main,
                value: "Copy Coordinates",
                comment: "Chat: menu item and VoiceOver action that copies a shared location's coordinates"
            )
        }

        /// The name the pin carries in Maps: the same for every location, never the sender's name, so Maps' history holds
        /// no contact beside the place.
        public static var pinName: String {
            NSLocalizedString(
                "location.pin",
                bundle: .main,
                value: "Shared Location",
                comment: "Apple Maps: the name of the pin for a location someone shared in a chat"
            )
        }

        /// The alert's title when Maps did not open the location (`chat_location_no_maps_app`, which copies unasked).
        public static var mapsFailedTitle: String {
            NSLocalizedString(
                "location.maps-failed.title",
                bundle: .main,
                value: "Maps Didn't Open",
                comment: "Chat: alert title when tapping a shared location could not open Apple Maps"
            )
        }

        /// What the alert offers instead.
        public static var mapsFailedBody: String {
            NSLocalizedString(
                "location.maps-failed.body",
                bundle: .main,
                value: "You can copy the coordinates and paste them into another maps app.",
                comment: "Chat: alert body when Apple Maps could not open a shared location; a Copy Coordinates button follows"
            )
        }
    }
}
