#if os(iOS)
    import KnitAppCore
    import KnitWire
    import MapKit
    import SwiftUI
    import UIKit

    /// What a shared location's card does with it (ADR 2026-11.6rgb): hands it to Maps, or copies its coordinates. Both
    /// take the parsed numbers alone, never the token, so nothing a sender put in its query or label reaches Maps or the
    /// clipboard.
    @MainActor
    internal enum SharedLocation {
        /// How long copied coordinates stay on the clipboard, in seconds: long enough to paste them into another app.
        private static let clipboardLifetime: TimeInterval = 600
        /// Plain text's type on the clipboard (`UTType.utf8PlainText`), spelled out so this file needs no photo framework.
        private static let plainText = "public.utf8-plain-text"

        /// Opens `point` in Maps, under a pin named ``Copy/Location/pinName`` with no directions asked for. The sender's
        /// name stays out: Maps keeps a history, which iCloud syncs, and a pin named for a contact would put them and the
        /// place in it together. Answers whether Maps opened.
        static func open(_ point: GeoPoint) async -> Bool {
            let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let item: MKMapItem
            if #available(iOS 26, *) {
                item = MKMapItem(location: location, address: nil)
            } else {
                item = MKMapItem(placemark: MKPlacemark(coordinate: location.coordinate))
            }
            item.name = Copy.Location.pinName
            return await item.openInMaps(launchOptions: nil, from: nil)
        }

        /// Copies `point`'s coordinates as the card prints them.
        static func copy(_ point: GeoPoint) {
            copyLocally(LocationLines.coordinates(point))
        }

        /// Copies `text` to this iPhone's clipboard alone, for ``clipboardLifetime``: a place stays off Universal Clipboard,
        /// and off the clipboard once the paste it was copied for is long done.
        static func copyLocally(_ text: String) {
            UIPasteboard.general.setItems(
                [[plainText: text]],
                options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(clipboardLifetime)]
            )
        }
    }

    /// VoiceOver's actions for a shared location in a row that reads as one element, as a link's are (ADR 2026-11.w5ew):
    /// open it in Maps, or copy its coordinates. Nothing while the location hides with the words.
    internal struct LocationActions: ViewModifier {
        /// The location the row shows, or `nil`.
        let point: GeoPoint?
        /// The location Maps did not open, whose alert offers its coordinates instead.
        @State private var unopened: GeoPoint?

        func body(content: Content) -> some View {
            content
                .accessibilityActions {
                    if let point {
                        Button(Copy.Location.openInMaps) {
                            Task {
                                if await !SharedLocation.open(point) {
                                    unopened = point
                                }
                            }
                        }
                        Button(Copy.Location.copyCoordinates) { SharedLocation.copy(point) }
                    }
                }
                .mapsDidNotOpen($unopened)
        }
    }

    extension View {
        /// The alert when Maps did not open `unopened`: it says so and offers to copy the coordinates, and copies nothing
        /// unasked (Android copies them at once).
        func mapsDidNotOpen(_ unopened: Binding<GeoPoint?>) -> some View {
            alert(
                Copy.Location.mapsFailedTitle,
                isPresented: Binding(get: { unopened.wrappedValue != nil }, set: { if !$0 { unopened.wrappedValue = nil } }),
                presenting: unopened.wrappedValue
            ) { point in
                Button(Copy.Location.copyCoordinates) { SharedLocation.copy(point) }
                Button(Copy.Common.cancel, role: .cancel) { unopened.wrappedValue = nil }
            } message: { _ in
                Text(Copy.Location.mapsFailedBody)
            }
        }
    }
#endif
