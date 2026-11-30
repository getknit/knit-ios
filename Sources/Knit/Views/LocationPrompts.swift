#if os(iOS)
    import KnitAppCore
    import SwiftUI
    import UIKit

    extension View {
        /// A thread's prompts for Send Your Location (ADR 2026-11.6rgb, P3): the one-time disclosure, the grant refused with
        /// the way to Settings, and a Send that waits for a first reading.
        func locationPrompts(of model: ChatModel) -> some View {
            modifier(LocationPrompts(location: model.location, inRoom: model.state.isRoom))
        }
    }

    private struct LocationPrompts: ViewModifier {
        let location: LocationComposer?
        let inRoom: Bool
        @Environment(\.openURL) private var openURL

        func body(content: Content) -> some View {
            content
                .sheet(isPresented: asksConsent) {
                    LocationConsentView(inRoom: inRoom) {
                        Task { await location?.acceptConsent() }
                    } decline: {
                        location?.declineConsent()
                    }
                }
                .alert(Copy.Location.refusedTitle, isPresented: refused) {
                    Button(Copy.Common.openSettings) {
                        if let settings = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settings)
                        }
                    }
                    Button(Copy.Common.cancel, role: .cancel) {
                        // The alert closes itself.
                    }
                } message: {
                    Text(Copy.Location.refusedBody)
                }
                .alert(Copy.Location.notReadyTitle, isPresented: notReady) {
                    Button(Copy.Common.done, role: .cancel) {
                        // The alert closes itself, and the draft and the location stay.
                    }
                } message: {
                    Text(Copy.Location.notReadyBody)
                }
        }

        /// The disclosure; swiping it away is Not now.
        private var asksConsent: Binding<Bool> {
            Binding {
                location?.asksConsent ?? false
            } set: { shown in
                if !shown, location?.asksConsent == true {
                    location?.declineConsent()
                }
            }
        }

        private var refused: Binding<Bool> {
            Binding {
                location?.refused ?? false
            } set: { shown in
                location?.refused = shown
            }
        }

        private var notReady: Binding<Bool> {
            Binding {
                location?.notReady ?? false
            } set: { shown in
                location?.notReady = shown
            }
        }
    }

    /// The disclosure Send Your Location opens with, the first time on this install (`LocationConsentBody` in knit-next): what
    /// goes out, when Knit reads it, and who sees it in this thread. Continue records it and goes on to the grant; Not now
    /// records nothing.
    private struct LocationConsentView: View {
        let inRoom: Bool
        let accept: () -> Void
        let decline: () -> Void

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.large) {
                    Text(Copy.LocationConsent.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    section(Copy.LocationConsent.whatTitle, Copy.LocationConsent.whatBody)
                    section(Copy.LocationConsent.whenTitle, Copy.LocationConsent.whenBody)
                    Text(inRoom ? Copy.LocationConsent.scopeRoom : Copy.LocationConsent.scopeChat)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Layout.page)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.chatLocationConsent)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Layout.medium) {
                    Button(Copy.LocationConsent.accept, action: accept)
                        .prominentButton()
                        .accessibilityIdentifier(AccessibilityID.chatLocationConsentAccept)
                    Button(Copy.LocationConsent.notNow, action: decline)
                        .secondaryButton()
                        .accessibilityIdentifier(AccessibilityID.chatLocationConsentDecline)
                }
                .padding(Layout.page)
                .background(.background)
            }
            // Opaque, as an info sheet is: text over the glass sheet took its contrast from whatever was behind it.
            .presentationBackground(.background)
        }

        private func section(_ title: String, _ body: String) -> some View {
            VStack(alignment: .leading, spacing: Layout.tight) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(body)
            }
        }
    }
#endif
