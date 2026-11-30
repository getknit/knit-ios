#if os(iOS)
    import Foundation
    import KnitAppCore
    import SwiftUI
    import UIKit

    /// The location the composer holds for Send (`StagedLocationTile` in knit-next, ADR 2026-11.6rgb, P3): what it found so
    /// far, how sure it is, and who will see it, with the way out of each state that is not a reading: Try Again after a
    /// failure, Refresh once it froze, Open Settings while Location Services are off. The cross sends without it and stops
    /// listening. The one spinner is the finding state, which the window bounds, so a settled composer never animates.
    internal struct LocationTile: View {
        let location: LocationComposer
        let inRoom: Bool
        @Environment(\.openURL) private var openURL

        var body: some View {
            if let staged = location.staged {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: Layout.small) {
                        summary(staged)
                        Button(action: location.clear) {
                            Label(Copy.Location.remove, systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                                .font(.title3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Palette.viewerCaption)
                                .frame(width: Layout.hitTarget, height: Layout.hitTarget)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(AccessibilityID.chatRemoveLocation)
                    }
                    if let action = action(for: staged) {
                        Button(action: action.run) {
                            // The frame inside the label, so the hit area is the audit's 44 points, not the text's height.
                            Text(action.title)
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: Layout.hitTarget, minHeight: Layout.hitTarget, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .accessibilityIdentifier(AccessibilityID.chatLocationAction)
                    }
                }
                .frame(maxWidth: Layout.stagedCardWidth, alignment: .leading)
            }
        }

        private var scope: String {
            inRoom ? Copy.Location.scopeRoom : Copy.Location.scopeChat
        }

        /// The glyph, the coordinates left to right whatever the reader's language, the state, the hint and the scope, read
        /// by VoiceOver as one sentence.
        private func summary(_ staged: StagedLocation) -> some View {
            HStack(alignment: .top, spacing: Layout.medium) {
                glyph(staged)
                VStack(alignment: .leading, spacing: Layout.hairline) {
                    if let point = staged.point {
                        Text(LocationLines.coordinates(point))
                            .font(.subheadline.monospacedDigit())
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    Group {
                        Text(LocationLines.detail(of: staged, time: Self.time))
                        if let hint = LocationLines.preciseHint(of: staged) {
                            Text(hint)
                        }
                        Text(scope)
                    }
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, Layout.tight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LocationLines.description(of: staged, scope: scope, time: Self.time))
            .accessibilityIdentifier(AccessibilityID.chatLocationStaged)
        }

        /// A spinner while the first reading is sought, a struck-through arrow while Location Services are off, and the
        /// arrow in the tint otherwise.
        private func glyph(_ staged: StagedLocation) -> some View {
            ZStack {
                Palette.incomingBubble
                switch staged.status {
                case .acquiring:
                    ProgressView()
                case .servicesOff:
                    Image(systemName: "location.slash")
                        .foregroundStyle(Palette.secondaryText)
                        .accessibilityHidden(true)
                default:
                    Image(systemName: "location.fill")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: Layout.stagedCardPicture, height: Layout.stagedCardPicture)
            .clipShape(.rect(cornerRadius: Layout.small))
        }

        /// The way on from `staged`, or `nil` while it is still looking.
        private func action(for staged: StagedLocation) -> (title: String, run: () -> Void)? {
            switch staged.status {
            case .failed:
                (Copy.Location.tryAgain, { Task { await location.refresh() } })
            case .ready:
                (Copy.Location.refresh, { Task { await location.refresh() } })
            case .servicesOff:
                // iOS has no public link to Location Services, so the line names the way and this opens Settings.
                (
                    Copy.Common.openSettings,
                    {
                        if let settings = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settings)
                        }
                    }
                )
            case .acquiring, .refining:
                nil
            }
        }

        /// A reading's wall clock as the time of day, in the reader's own format.
        private static func time(_ milliseconds: Int64) -> String {
            Date(timeIntervalSince1970: Double(milliseconds) / millisecondsPerSecond).formatted(date: .omitted, time: .shortened)
        }

        private static let millisecondsPerSecond = 1000.0
    }
#endif
