#if os(iOS)
    import KnitAppCore
    import KnitWire
    import SwiftUI

    /// A shared location in a bubble, drawn in place of the `geo:` token its words carried (`LocationCard` in knit-next,
    /// ADR 2026-11.6rgb): a pin, the coordinates and how accurate the sender's phone said they were. A tap opens Maps; the
    /// button beside it copies the coordinates. No map is drawn and nothing is fetched: the phone that shows it has, as a
    /// rule, no Internet. VoiceOver reads it as part of its row, whose actions open and copy it (``LocationActions``).
    internal struct LocationCardView: View {
        let point: GeoPoint
        /// The location Maps did not open, whose alert offers its coordinates instead.
        @State private var unopened: GeoPoint?

        var body: some View {
            HStack(spacing: 0) {
                Button {
                    Task {
                        if await !SharedLocation.open(point) {
                            unopened = point
                        }
                    }
                } label: {
                    face
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LocationLines.description(point))
                .accessibilityIdentifier(AccessibilityID.chatLocationCard)
                Button {
                    SharedLocation.copy(point)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(Palette.secondaryText)
                        .frame(width: Layout.hitTarget, height: Layout.hitTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Copy.Location.copyCoordinates)
                // The row's actions copy it for VoiceOver, which reads the row as one element.
                .accessibilityHidden(true)
                .accessibilityIdentifier(AccessibilityID.chatLocationCopy)
            }
            .frame(width: Layout.linkCardWidth)
            .background(Palette.incomingBubble, in: .rect(cornerRadius: Layout.photoCorner))
            .mapsDidNotOpen($unopened)
        }

        /// The pin and the title, the coordinates under them, left to right whatever the reader's language, then how
        /// accurate they are.
        private var face: some View {
            VStack(alignment: .leading, spacing: Layout.hairline) {
                Label(Copy.Location.title, systemImage: "mappin.and.ellipse")
                    .font(.subheadline.weight(.semibold))
                    .labelStyle(PinLabelStyle())
                Text(LocationLines.coordinates(point))
                    .font(.subheadline.monospacedDigit())
                    .environment(\.layoutDirection, .leftToRight)
                if let accuracy = LocationLines.accuracy(point) {
                    Text(accuracy)
                        .font(.caption)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(Layout.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
    }

    /// The card's title with its pin in the tint, as Android draws the pin in `primary`.
    private struct PinLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: Layout.hairline) {
                configuration.icon
                    .foregroundStyle(.tint)
                configuration.title
            }
        }
    }
#endif
