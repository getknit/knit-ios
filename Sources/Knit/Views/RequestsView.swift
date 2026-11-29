#if os(iOS)
    import KnitAppCore
    import SwiftUI

    /// Message requests: strangers' DMs and the people who added us, each with Accept, or Add for someone who added us,
    /// and Delete (Dismiss for an add with no thread), Block and Report a swipe away (ADR 2026-10.u7cq, ADR 2026-10.f6kf,
    /// ADR 2026-11.a25p). A row opens the thread to read it first, where Block also waits under Accept.
    internal struct RequestsView: View {
        @State private var model: RequestsModel
        /// The request whose sender Block is asking about.
        @State private var blocking: RequestRow?
        /// The request whose Delete is asking first.
        @State private var deleting: RequestRow?
        /// The report asking first.
        @State private var reporting: AbuseReport?
        @Environment(\.dynamicTypeSize) private var typeSize

        init(session: AppSession) {
            _model = State(initialValue: RequestsModel(session: session))
        }

        var body: some View {
            List {
                Section {
                    if model.rows.isEmpty {
                        Text(Copy.Requests.empty)
                            .foregroundStyle(Palette.secondaryText)
                    }
                    ForEach(model.rows) { row in
                        // At the accessibility sizes, Accept goes under the request rather than squeezing it.
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                        layout {
                            NavigationLink(value: Route.chat(row.id)) {
                                RequestLabel(row: row)
                            }
                            .accessibilityIdentifier(AccessibilityID.requestRow(row.id))
                            Button(row.addedUs ? Copy.Requests.add : Copy.Requests.accept) {
                                Task { await model.accept(row.id) }
                            }
                            .accessibilityLabel(row.addedUs ? Copy.Requests.addBack(row.title) : Copy.Requests.accept)
                            .secondaryButton()
                            .accessibilityIdentifier(AccessibilityID.requestAccept(row.id))
                        }
                        .swipeActions { swipes(for: row) }
                    }
                } footer: {
                    SectionNote(Copy.Requests.explanation)
                }
            }
            .navigationTitle(Copy.Requests.title)
            .confirmsBlock(of: blocking?.title ?? "", isPresented: confirmsBlock) {
                if let row = blocking {
                    Task { await model.block(row.id) }
                }
            }
            .confirmsDelete($deleting, asking: DeleteQuestion.request) { row in
                Task { await model.delete(row.id) }
            }
            .confirmsReport($reporting) { report in
                await model.report(report)
            }
        }

        /// A request's swipe: Delete, or Dismiss for someone who added us and wrote nothing, which deletes nothing and asks
        /// nothing first, and Block and Report for a stranger, since a group's request has nobody to block. Delete, Block and
        /// Report take no destructive role: the row stays until the alert's Delete, Block or Report, which takes it.
        @ViewBuilder
        private func swipes(for row: RequestRow) -> some View {
            if row.hasThread {
                Button(Copy.Delete.delete) { deleting = row }
                    .tint(Palette.critical)
                    .accessibilityIdentifier(AccessibilityID.requestDelete(row.id))
            } else {
                Button(Copy.Requests.dismiss) {
                    Task { await model.dismiss(row.id) }
                }
                .accessibilityIdentifier(AccessibilityID.requestDismiss(row.id))
            }
            if !row.isGroup {
                Button(Copy.Block.block) { blocking = row }
                    .tint(Palette.critical)
                    .accessibilityIdentifier(AccessibilityID.requestBlock(row.id))
            }
            if let report = model.reporting(row) {
                Button(Copy.Report.report) { reporting = report }
                    .tint(Palette.critical)
                    .accessibilityIdentifier(AccessibilityID.requestReport(row.id))
            }
        }

        private var confirmsBlock: Binding<Bool> {
            Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } })
        }
    }

    /// A request's face, title and newest message.
    private struct RequestLabel: View {
        let row: RequestRow
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            HStack(spacing: Layout.medium) {
                // At the accessibility sizes the face would squeeze the request; its title says who.
                if !typeSize.isAccessibilitySize {
                    AvatarView(face: row.face, size: Layout.faceRequest)
                }
                VStack(alignment: .leading, spacing: Layout.hairline) {
                    Text(row.title)
                        .font(.headline)
                    // Someone who added us says so, above what they wrote, if anything (ADR 2026-11.a25p).
                    if row.addedUs {
                        Text(Copy.Requests.addedYou)
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondaryText)
                    }
                    if row.preview != nil || !row.addedUs {
                        Text(row.preview ?? Copy.ChatList.noMessages)
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : Layout.previewLines)
                    }
                }
            }
        }
    }
#endif
