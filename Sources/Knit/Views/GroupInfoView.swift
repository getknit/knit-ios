#if os(iOS)
    import Foundation
    import KnitAppCore
    import SwiftUI

    /// Group info: who is in the group, its photo, Rename and Leave (`GroupDetailsScreen` in knit-next).
    internal struct GroupInfoView: View {
        @State private var model: GroupInfoModel
        @State private var renaming = false
        @State private var confirmsLeave = false
        @State private var viewing = false
        private let demoPhoto: Data?
        private let left: () -> Void

        /// Group `groupId`'s info over `session`, cropping photos through `codec` and checking them with `screening`.
        /// `demoPhoto` stands in for the photo library. `left` runs once the group is gone, so its screens close.
        init(
            groupId: String, session: AppSession, codec: any ImageCodec, screening: PhotoScreening, demoPhoto: Data?,
            left: @escaping () -> Void
        ) {
            _model = State(initialValue: GroupInfoModel(groupId: groupId, session: session, codec: codec, screening: screening))
            self.demoPhoto = demoPhoto
            self.left = left
        }

        var body: some View {
            let state = model.state
            Form {
                HeaderSection(state: state, refused: model.photoRefused) { viewing = true }
                Section {
                    ForEach(state.members) { member in
                        MemberRow(member: member)
                            .accessibilityIdentifier(AccessibilityID.groupMember(member.id))
                    }
                } header: {
                    SectionNote(Copy.Groups.members)
                }
                Section {
                    if state.canSetPhoto {
                        PhotoPickerButton(demo: demoPhoto, picked: choose) {
                            Text(state.face.photo == nil ? Copy.Groups.setPhoto : Copy.Groups.changePhoto)
                        }
                        .accessibilityIdentifier(AccessibilityID.groupSetPhoto)
                    }
                    Button(Copy.Groups.rename) {
                        model.beginRename()
                        renaming = true
                    }
                    .accessibilityIdentifier(AccessibilityID.groupRename)
                    Button(Copy.Groups.leave, role: .destructive) {
                        confirmsLeave = true
                    }
                    .foregroundStyle(Palette.critical)
                    .accessibilityIdentifier(AccessibilityID.groupLeave)
                }
            }
            .navigationTitle(Copy.Groups.info)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier(AccessibilityID.groupInfoScreen)
            .sheet(isPresented: $renaming) {
                RenameSheet(model: model)
            }
            // Pushed, not presented: the system's picker may still be closing as the photo decodes, and SwiftUI drops a
            // presentation that starts while another is going (ADR 2026-10.sepc).
            .navigationDestination(isPresented: $model.isCropping) {
                if let source = model.cropSource as? DeviceImage {
                    AvatarCropView(source: source, confirm: Copy.Groups.cropSet, cancel: model.cancelCrop) { framing in
                        Task { await model.cropPhoto(framing) }
                    }
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationBarBackButtonHidden()
                }
            }
            .alert(Copy.Photo.unreadable, isPresented: $model.photoFailed) {
                Button(Copy.Common.done, role: .cancel) {
                    // The alert closes itself.
                }
            }
            .fullScreenCover(isPresented: $viewing) {
                // A group's photo goes full screen as a face does, behind the content filter, with no Save.
                if let photo = state.face.photo {
                    PhotoViewer(photo: .profile(photo, title: state.title))
                }
            }
            .confirmationDialog(Copy.Groups.leaveTitle, isPresented: $confirmsLeave, titleVisibility: .visible) {
                Button(Copy.Groups.leaveAction, role: .destructive) {
                    Task { await model.leave() }
                }
            } message: {
                Text(Copy.Groups.leaveBody)
            }
            // However the group went, here or from somewhere else, its screens close.
            .onChange(of: state.exists) { _, exists in
                if !exists {
                    left()
                }
            }
        }

        private func choose(_ data: Data?) {
            Task { await model.choosePhoto(data) }
        }
    }

    /// The group's header, and under it the note that an explicit photo was refused. The note sits here rather than in an
    /// alert: it lands as the cropper closes, and SwiftUI drops an alert that starts while the cropper's page is still
    /// going (ADR 2026-10.spcy).
    private struct HeaderSection: View {
        let state: GroupInfoState
        let refused: Bool
        let viewPhoto: () -> Void

        var body: some View {
            Section {
                GroupHeader(state: state, viewPhoto: viewPhoto)
                    .listRowBackground(Color.clear)
            } footer: {
                if refused {
                    Text(Copy.Groups.photoRefused)
                        .font(.footnote)
                        .foregroundStyle(Palette.critical)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier(AccessibilityID.groupPhotoRefused)
                }
            }
        }
    }

    /// The group's face, its title and how many are in it, centered on the page as Signal heads a group.
    private struct GroupHeader: View {
        let state: GroupInfoState
        let viewPhoto: () -> Void

        var body: some View {
            VStack(spacing: Layout.tight) {
                GroupFace(face: state.face, viewPhoto: viewPhoto)
                    .padding(.bottom, Layout.small)
                Text(state.title)
                    .font(.title2.bold())
                Text(Copy.Groups.memberCount(state.memberCount))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
    }

    /// The group's face, which opens its photo full screen when it shows one the content filter does not hide, as a
    /// profile's does.
    private struct GroupFace: View {
        let face: Face
        let viewPhoto: () -> Void
        @Environment(PhotoScreening.self) private var screening: PhotoScreening?

        var body: some View {
            if let photo = face.photo, screening?.isHidingFace(photo) != true {
                Button(action: viewPhoto) {
                    AvatarView(face: face, size: Layout.faceProfile)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Copy.Profile.viewPhoto)
                .accessibilityIdentifier(AccessibilityID.groupPhoto)
            } else {
                AvatarView(face: face, size: Layout.faceProfile)
            }
        }
    }

    /// One member: their face and name, whether they are verified and in range, and the way to their profile.
    private struct MemberRow: View {
        let member: GroupMemberRow

        var body: some View {
            if let peer = member.peer {
                NavigationLink(value: Route.peer(peer)) {
                    MemberLabel(member: member)
                }
            } else {
                MemberLabel(member: member)
            }
        }
    }

    private struct MemberLabel: View {
        let member: GroupMemberRow
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            HStack(spacing: Layout.small) {
                // At the accessibility sizes the face would squeeze the name, which says who.
                if !typeSize.isAccessibilitySize {
                    AvatarView(face: member.face, size: Layout.faceRow)
                        .padding(.trailing, Layout.tight)
                }
                Text(member.label)
                if member.isVerified {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.tint)
                        .accessibilityLabel(Copy.Profile.verified)
                }
                Spacer()
                if member.isLinked {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.caption)
                        .foregroundStyle(Palette.positive)
                        .accessibilityLabel(Copy.ChatList.inRange)
                }
            }
        }
    }

    /// The new name, from the title the group shows now, cut at the limit as it is typed.
    private struct RenameSheet: View {
        @Bindable var model: GroupInfoModel
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                Form {
                    TextField(Copy.Groups.nameLabel, text: $model.draftName)
                }
                .navigationTitle(Copy.Groups.rename)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(Copy.Common.cancel) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(Copy.Groups.renameAction) {
                            Task {
                                if await model.rename() {
                                    dismiss()
                                }
                            }
                        }
                        .disabled(!model.canRename)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            // Opaque, as the encryption sheet is: text over the glass took its contrast from the screen behind.
            .presentationBackground(.background)
        }
    }
#endif
