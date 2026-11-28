#if os(iOS)
    import KnitAppCore
    import SwiftUI

    /// When a message was sent, a globe when someone else's reached this phone over an Internet relay, and its tick when
    /// it is ours (ADR 2026-11.adrq, G4). The globe never carries its meaning alone: its label says the words.
    internal struct MessageStamp: View {
        let message: ChatMessage

        var body: some View {
            HStack(spacing: Layout.tight) {
                Text(Date(milliseconds: message.sentAt), style: .time)
                if message.arrivedOverInternet {
                    Image(systemName: "globe")
                        .accessibilityLabel(Copy.Delivery.arrivedOverInternet)
                }
                if let status = message.status {
                    DeliveryTick(status: status)
                        .accessibilityIdentifier(AccessibilityID.chatTick(message.id))
                }
            }
            .font(.caption2)
            .foregroundStyle(Palette.secondaryText)
        }
    }
#endif
