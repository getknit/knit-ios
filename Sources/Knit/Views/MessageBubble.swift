#if os(iOS)
    import KnitAppCore
    import SwiftUI
    import UIKit

    /// One message: ours on the right with its tick, theirs on the left, with the author's face and name in the room and
    /// a group. The author's face and name open their profile, which is how a DM starts (MVP item 5). A photo sits above
    /// the words, and opens full screen. The content filter can hide either until a tap: an explicit photo (ADR
    /// 2026-10.rpmq), and words it flagged or has yet to read (ADR 2026-10.e4kz). In a run from one author (`place`), the
    /// name tops the first bubble and the face sits by the last, as Signal clusters them (ADR 2026-10.5waw). A long press
    /// opens its menu, Copy and Delete, and Report on someone else's, and VoiceOver offers them among its actions (ADR
    /// 2026-10.u7cq, ADR 2026-10.f6kf). Where the thread
    /// takes reactions, the menu opens on the six, and VoiceOver offers each as an action (ADR 2026-10.ehe6). Where it takes
    /// replies, Reply leads the rest; a reply's quote sits above its photo and words, and takes the thread to the original
    /// when the thread shows it (ADR 2026-10.mn29). A web address in the words opens on a tap, as on Android, and
    /// VoiceOver offers each as an action of the row it is part of (ADR 2026-11.w5ew). In a build with link previews, the
    /// card the sender fetched for one of them sits where a photo would, and hides behind the same tap (ADR 2026-11.hcvg).
    /// A location the words carry draws as a card in its token's place, and hides with the words (ADR 2026-11.6rgb).
    internal struct MessageBubble: View {
        let message: ChatMessage
        /// Where it sits in its run.
        let place: MessagePlace
        /// Whether the message was tapped to show what the filter hid of it.
        let revealed: Bool
        /// Shows it.
        let reveal: () -> Void
        /// Opens the message's photo.
        let open: (ChatAttachment) -> Void
        /// Asks to delete the message.
        let delete: () -> Void
        /// Asks to report the message, or `nil` for one of ours.
        let report: (() -> Void)?
        /// Toggles our reaction with an emoji, or `nil` where the thread takes none.
        let react: ((String) -> Void)?
        /// Starts a reply to the message, or `nil` where the thread takes none.
        let reply: (() -> Void)?
        /// Takes the thread to the message its quote names, or `nil` when the thread does not show it.
        let showOriginal: (() -> Void)?
        /// Whether a quote's tap just brought the thread here, which the row shows for a moment.
        let highlighted: Bool
        @Environment(\.dynamicTypeSize) private var typeSize
        @Environment(PhotoScreening.self) private var screening: PhotoScreening?
        @Environment(\.voiceSession) var voiceSession
        @Environment(\.openRoute) private var openRoute
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.openURL) private var openURL

        var body: some View {
            HStack(alignment: .bottom, spacing: Layout.small) {
                if message.isMine {
                    Spacer(minLength: Layout.bubbleInset)
                }
                // At the accessibility sizes the face would take the bubble's room; the name above it says who. Within a run
                // the face waits for the last bubble, and its column stays.
                if let face = message.authorFace, !typeSize.isAccessibilitySize {
                    if place.joinsNext {
                        Color.clear
                            .frame(width: Layout.faceBubble)
                    } else {
                        Button {
                            openRoute(.peer(message.author))
                        } label: {
                            AvatarView(face: face, size: Layout.faceBubble)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                    }
                }
                column
                if !message.isMine {
                    Spacer(minLength: Layout.bubbleInset)
                }
            }
            // A message reads as one element. Its photo stays a button for a tap, and VoiceOver opens it by name: the
            // photo as an element of its own left the author's name its own element too, a hit area too small to audit.
            .accessibilityElement(children: .combine)
            // A quote's tap brings the thread here: the row's tint says where it landed, then fades.
            .background(
                highlighted ? Palette.accent.opacity(Self.highlight) : .clear,
                in: .rect(cornerRadius: Layout.bubbleCorner, style: .continuous)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: Self.fade), value: highlighted)
            .accessibilityActions {
                if let reply {
                    Button(Copy.Replies.reply, action: reply)
                }
                if let showOriginal, hidden == nil {
                    Button(Copy.Replies.showOriginal, action: showOriginal)
                }
                if hidden == .flagged {
                    Button(Copy.Moderation.showMessage, action: reveal)
                }
                linkActions
                if let photo {
                    if covered {
                        Button(Copy.Moderation.showPhoto, action: reveal)
                    } else {
                        Button(Copy.Attachments.viewPhoto) { open(photo) }
                    }
                }
                if cardCovered {
                    Button(Copy.LinkPreviews.show, action: reveal)
                }
                voiceActions
                if let react {
                    ForEach(ReactionChoices.six, id: \.self) { emoji in
                        Button(message.isOurReaction(emoji) ? Copy.Reactions.remove(emoji) : Copy.Reactions.react(emoji)) { react(emoji) }
                    }
                }
                Button(Copy.Delete.delete, action: delete)
                if let report {
                    Button(Copy.Report.report, action: report)
                }
            }
            .modifier(LocationActions(point: hidden == nil ? message.position : nil))
            .accessibilityValue(value)
            .accessibilityIdentifier(identifier)
        }

        /// How strongly the tint shows where a quote's tap landed (`ChatScreen.kt`'s 22% blend), and how long it takes to
        /// fade, in seconds (its 600 ms).
        private static let highlight = 0.22
        private static let fade = 0.6

        /// VoiceOver's action for each web address in the words while they show. The row reads as one element, which keeps
        /// VoiceOver from the links inside its words (ADR 2026-11.w5ew).
        @ViewBuilder private var linkActions: some View {
            if hidden == nil {
                ForEach(Array(message.links.enumerated()), id: \.offset) { _, link in
                    if let url = link.target {
                        Button(Copy.Chat.openLink(link.written(in: message.shownBody))) { openURL(url) }
                    }
                }
            }
        }

        /// The bubble's column, which a long press opens the menu over.
        private var column: some View {
            BubbleContent(
                message: message,
                place: place,
                covered: covered,
                cardCovered: cardCovered,
                hidden: hidden,
                reveal: reveal,
                open: open,
                react: react,
                showOriginal: showOriginal
            )
            .contextMenu {
                BubbleMenu(message: message, copies: hidden == nil, delete: delete, report: report, react: react, reply: reply)
            }
        }

        /// The message's photo, which opens full screen, or `nil` when it carries none.
        private var photo: ChatAttachment? {
            message.attachment.flatMap { $0.kind == .photo ? $0 : nil }
        }

        /// Whether the content filter hides the photo now: screened explicit, someone else's, and not tapped to show.
        private var covered: Bool {
            !revealed && photo.map { screening?.isHiding($0, isMine: message.isMine) == true } == true
        }

        /// Whether the content filter hides the link's card now: screened as flagged, someone else's, and not tapped to show.
        private var cardCovered: Bool {
            !revealed && message.card.map { screening?.isHiding(card: $0, isMine: message.isMine) == true } == true
        }

        /// Why the filter hides the words now, a quote's with the reply's, or `nil` while they show. Words it has yet to read
        /// never show on a tap.
        private var hidden: HiddenWords? {
            let wordless = message.position == nil && message.body.isEmpty && message.quote?.line == nil
            return wordless || (revealed && message.hiddenWords == .flagged) ? nil : message.hiddenWords
        }

        /// What VoiceOver adds after the message: its time and tick when the run's stamp under a later bubble says them,
        /// what the filter hides of it, and its reactions.
        private var value: String {
            let time = Date(milliseconds: message.sentAt).formatted(date: .omitted, time: .shortened)
            let arrival = message.arrivedOverInternet ? Copy.Delivery.arrivedOverInternet : nil
            let stamp = place.showsStamp ? [] : [time, arrival, message.status?.label]
            let hides = [
                hidden.map { _ in Copy.Moderation.hiddenMessage },
                covered ? Copy.Moderation.hiddenPhotoValue : nil,
                cardCovered ? Copy.LinkPreviews.hiddenValue : nil,
            ]
            return (stamp + hides + [message.reactionSummary])
                .compactMap(\.self)
                .joined(separator: ", ")
        }
    }

    /// A bubble's long-press menu: the six where the thread takes reactions, Reply where it takes replies, then Copy,
    /// Delete, and Report on someone else's (ADR 2026-10.u7cq, ADR 2026-10.f6kf, ADR 2026-10.mn29).
    private struct BubbleMenu: View {
        let message: ChatMessage
        /// Whether the words show, so Copy can take them.
        let copies: Bool
        let delete: () -> Void
        let report: (() -> Void)?
        let react: ((String) -> Void)?
        let reply: (() -> Void)?

        var body: some View {
            if let react {
                ReactionPicker(message: message, react: react)
            }
            // First under the six, as on Android (`ChatScreen.kt:2726-2731`).
            if let reply {
                Button(Copy.Replies.reply, systemImage: "arrowshape.turn.up.left", action: reply)
                    .accessibilityIdentifier(AccessibilityID.chatMessageReply)
            }
            // Copy takes the words only while they show, a location's token whole, which stays off other devices. The menu
            // replaces the text's own selection, which a long press on the words would otherwise open in its place.
            if copies, !message.body.isEmpty {
                Button(Copy.Chat.copy, systemImage: "doc.on.doc") {
                    if message.position == nil {
                        UIPasteboard.general.string = message.body
                    } else {
                        SharedLocation.copyLocally(message.body)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.chatMessageCopy)
            }
            Button(Copy.Delete.delete, systemImage: "trash", role: .destructive, action: delete)
                .accessibilityIdentifier(AccessibilityID.chatMessageDelete)
            if let report {
                Button(Copy.Report.report, systemImage: "exclamationmark.bubble", role: .destructive, action: report)
                    .accessibilityIdentifier(AccessibilityID.chatMessageReport)
            }
        }
    }

    /// The six at the top of a bubble's menu, in one row (ADR 2026-10.ehe6): toggles in a palette, so ours shows chosen and
    /// choosing it again takes it back. A palette keeps its menu open after a choice, as for a multiple choice; a reaction
    /// is one choice, so this one closes it.
    private struct ReactionPicker: View {
        let message: ChatMessage
        let react: (String) -> Void

        var body: some View {
            ControlGroup {
                ForEach(ReactionChoices.six, id: \.self) { emoji in
                    Toggle(isOn: Binding(get: { message.isOurReaction(emoji) }, set: { _ in react(emoji) })) {
                        Text(emoji)
                    }
                }
            }
            .controlGroupStyle(.palette)
            .menuActionDismissBehavior(.enabled)
        }
    }

    /// A message's column: the author's name in the room and a group, which opens their profile, the quote of the message
    /// it replies to, its photo or its link's card, its words or what stands in for them, its reactions, and its stamp.
    private struct BubbleContent: View {
        let message: ChatMessage
        let place: MessagePlace
        /// Whether the photo hides until a tap.
        let covered: Bool
        /// Whether the link's card hides until a tap.
        let cardCovered: Bool
        /// Why the words hide, or `nil` while they show.
        let hidden: HiddenWords?
        let reveal: () -> Void
        let open: (ChatAttachment) -> Void
        let react: ((String) -> Void)?
        let showOriginal: (() -> Void)?
        @Environment(\.openRoute) private var openRoute

        var body: some View {
            VStack(alignment: message.isMine ? .trailing : .leading, spacing: Layout.hairline) {
                if let author = message.authorLabel, !place.joinsPrevious {
                    Button {
                        openRoute(.peer(message.author))
                    } label: {
                        Text(author)
                            .font(.caption.bold())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }
                // A quote's words hide with the reply's, behind the same tap.
                QuoteButton(quote: hidden == nil ? message.quote : nil, isMine: message.isMine, showOriginal: showOriginal)
                carried
                if let hidden {
                    HiddenWordsView(hidden: hidden, shape: shape, reveal: reveal)
                } else if !message.shownBody.isEmpty {
                    Text(BubbleText.body(message))
                        .foregroundStyle(message.isMine ? AnyShapeStyle(Palette.onOwnBubble) : AnyShapeStyle(.primary))
                        // A link draws in the tint, which on our coral would vanish: it takes the mention's color.
                        .tint(BubbleText.linkColor(isMine: message.isMine))
                        .padding(.horizontal, Layout.medium)
                        .padding(.vertical, Layout.small)
                        .background(message.isMine ? Palette.ownBubble : Palette.incomingBubble, in: shape)
                }
                if !message.reactions.isEmpty {
                    ReactionStrip(message: message, react: react)
                }
                if place.showsStamp {
                    MessageStamp(message: message)
                }
            }
        }

        /// What the message carries above its words: its photo or voice note, or its link's card, never both, since a card
        /// is no attachment; then a location its words carry, while they show.
        @ViewBuilder private var carried: some View {
            if let attachment = message.attachment {
                AttachmentView(attachment: attachment, isMine: message.isMine, covered: covered, reveal: reveal) { open(attachment) }
            }
            if let card = message.card {
                LinkCardView(card: card, isMine: message.isMine, covered: cardCovered, reveal: reveal)
            }
            if let position = message.position, hidden == nil {
                LocationCardView(point: position)
            }
        }

        /// The bubble's outline: round, but tight on the author's side where it joins the bubble above, and at its foot,
        /// where Android draws its tail.
        private var shape: UnevenRoundedRectangle {
            let top = place.joinsPrevious ? Layout.bubbleJoin : Layout.bubbleCorner
            return message.isMine
                ? UnevenRoundedRectangle(
                    topLeadingRadius: Layout.bubbleCorner,
                    bottomLeadingRadius: Layout.bubbleCorner,
                    bottomTrailingRadius: Layout.bubbleJoin,
                    topTrailingRadius: top,
                    style: .continuous
                )
                : UnevenRoundedRectangle(
                    topLeadingRadius: top,
                    bottomLeadingRadius: Layout.bubbleJoin,
                    bottomTrailingRadius: Layout.bubbleCorner,
                    topTrailingRadius: Layout.bubbleCorner,
                    style: .continuous
                )
        }
    }

    /// A reply's quote, which takes the thread to the original when the thread shows it, and is no button otherwise; nothing
    /// for a message that quotes nothing, or whose words hide.
    private struct QuoteButton: View {
        let quote: ChatQuote?
        let isMine: Bool
        let showOriginal: (() -> Void)?

        var body: some View {
            if let quote, let showOriginal {
                Button(action: showOriginal) {
                    QuoteView(quote: quote, isMine: isMine)
                }
                .buttonStyle(.plain)
            } else if let quote {
                QuoteView(quote: quote, isMine: isMine)
            }
        }
    }

    /// What a bubble shows in place of words the filter hides: a line to tap for flagged words (`moderation_text_hidden`
    /// in knit-next), and a moment's wait for words it has yet to read. The line is decorative to VoiceOver, which hears
    /// the message's value and offers Show message instead.
    private struct HiddenWordsView: View {
        let hidden: HiddenWords
        let shape: UnevenRoundedRectangle
        let reveal: () -> Void

        var body: some View {
            Button(action: reveal) {
                Label {
                    Text(hidden == .flagged ? Copy.Moderation.hiddenWords : Copy.Moderation.checkingMessage)
                } icon: {
                    // The filter reads the words in a moment: Knit's stitches, while it does.
                    if hidden == .flagged {
                        Image(systemName: "eye.slash")
                    } else {
                        StitchIndicator()
                    }
                }
                .font(.subheadline.italic())
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, Layout.medium)
                .padding(.vertical, Layout.small)
                .background(Palette.incomingBubble, in: shape)
            }
            .buttonStyle(.plain)
            .disabled(hidden != .flagged)
            .accessibilityHidden(true)
        }
    }

#endif
