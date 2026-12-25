import PhotosUI
import SwiftUI

/// Name and face of one Profile. Without a Profile it makes a new one.
struct ProfileEditView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    let profileID: UUID?

    @State private var name = ""
    @State private var picture: ProfilePicture?
    @State private var ownPhoto: ProfilePicture?
    @State private var photoItem: PhotosPickerItem?
    @State private var faces = ProfileFacesLoader()
    @State private var didLoad = false
    @State private var isSaving = false
    @State private var confirmsDelete = false
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool

    private var manager: ProfileManager { container.profileManager }
    private var profile: Profile? { manager.profiles.first { $0.id == profileID } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VesperPage(onBack: { router.goBack() }, topInset: 130) {
            VesperPageSaveButton(title: "Save", isBusy: isSaving, action: save)
                .disabled(trimmedName.isEmpty)
        } content: { layout, _ in
            if layout == .landscape {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        VesperProfileAvatar(picture: picture, size: 220)
                        nameField.frame(width: 360).padding(.top, 40)
                        deleteBlock.padding(.top, 44)
                    }
                    .frame(width: 512, alignment: .leading)
                    grid.frame(maxWidth: 586, alignment: .leading)
                    Spacer(minLength: 0)
                }
                .padding(.top, 46)
                .padding(.horizontal, VesperLayout.landscapeMargin)
            } else {
                VStack(spacing: 0) {
                    VesperProfileAvatar(picture: picture, size: layout == .compact ? 160 : 220)
                    nameField.frame(maxWidth: 420).padding(.top, 30)
                    VStack(alignment: .leading, spacing: 0) {
                        grid
                        deleteBlock.padding(.top, 60)
                    }
                    .frame(maxWidth: 540, alignment: .leading)
                    .padding(.top, 84)
                }
                .padding(.horizontal, VesperLayout.compactMargin)
            }
        }
        .vesperConfirmationDialog(
            isPresented: $confirmsDelete,
            title: "Delete \(profile?.name ?? "this profile")?",
            message: "Its progress, Library and picks go for good. Downloads and sources stay.",
            destructiveTitle: "Delete",
            safeTitle: "Keep",
            onDestructive: delete
        )
        .task { await load() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await usePhoto(item) }
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Name")
                .font(VesperFont.fieldLabel)
                .foregroundStyle(VesperTheme.textSecondary)
            TextField("", text: $name, prompt: Text("Name").foregroundStyle(VesperTheme.textTertiary))
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .tint(VesperTheme.accent)
                .focused($isNameFocused)
                .submitLabel(.done)
                .onSubmit { isNameFocused = false }
                .padding(.horizontal, 20)
                .frame(minHeight: 60)
                .background(
                    RoundedRectangle(cornerRadius: VesperRadius.field, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                )
                .accessibilityLabel("Name")
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VesperTheme.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var deleteBlock: some View {
        if profile != nil {
            VStack(alignment: .leading, spacing: 2) {
                if manager.profiles.count > 1 {
                    Button { confirmsDelete = true } label: {
                        Text("Delete this profile")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(VesperTheme.danger)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    note("Deletes its progress and Library. Downloads stay.")
                } else {
                    note("This is the only profile, so it can’t be deleted.")
                }
            }
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 0) {
            VesperSectionHeading(title: "Someone you’ve met in a film")
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 112, maximum: 112), spacing: 28)],
                alignment: .leading,
                spacing: 28
            ) {
                ForEach(choices, id: \.self) { choice in
                    Button { picture = choice } label: {
                        VesperProfileAvatar(picture: choice, size: 112)
                            .overlay {
                                if choice == picture {
                                    Circle().strokeBorder(.white, lineWidth: 3).padding(-7)
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(for: choice))
                    .accessibilityAddTraits(choice == picture ? .isSelected : [])
                }
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Image(systemName: "plus")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.white)
                        .frame(width: 112, height: 112)
                        .background(Circle().fill(VesperTheme.fieldFill))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Use a photo")
            }
            .padding(.top, 24)
            note("New faces turn up here as you watch.").padding(.top, 32)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(VesperFont.listSub)
            .lineSpacing(4)
            .foregroundStyle(VesperTheme.onDarkBody)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var choices: [ProfilePicture] {
        var result = ProfilePicture.builtInNames.map(ProfilePicture.builtIn)
        result += faces.people.compactMap { person in
            person.profilePath.map { .person(path: $0, name: person.name) }
        }
        if let ownPhoto { result.append(ownPhoto) }
        if let saved = profile?.picture, !result.contains(saved) { result.append(saved) }
        return result
    }

    private func label(for choice: ProfilePicture) -> String {
        switch choice {
        case .builtIn(let name): return "Picture, \(name.capitalized)"
        case .person(_, let name): return "Picture, \(name)"
        case .photo: return "Your photo"
        }
    }

    // MARK: - Actions

    private func load() async {
        guard !didLoad else { return }
        didLoad = true
        if let profile {
            name = profile.name
            picture = manager.picture(for: profile)
        } else {
            picture = ProfilePicture.suggestion(among: manager.profiles)
        }
        let watchedBy = profileID ?? manager.activeProfileID
        guard let watchedBy else { return }
        await faces.load(
            watched: manager.watchProgress(for: watchedBy),
            library: manager.library(for: watchedBy),
            tmdb: container.tmdbClient
        )
    }

    private func usePhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let small = await Task.detached(operation: { ProfilePhoto.small(from: data) }).value else {
            errorMessage = "That photo couldn’t be opened. Try another one."
            return
        }
        errorMessage = nil
        ownPhoto = .photo(small)
        picture = .photo(small)
    }

    private func save() {
        guard !isSaving, !trimmedName.isEmpty else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if var profile {
                    profile.name = trimmedName
                    profile.picture = picture
                    try await manager.updateProfile(profile)
                } else {
                    try await manager.createProfile(name: trimmedName, picture: picture)
                }
                router.goBack()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func delete() {
        guard let profileID else { return }
        Task {
            do {
                try await manager.deleteProfile(id: profileID)
                router.goBack()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// 48 pt white pill in the top corner of a page.
struct VesperPageSaveButton: View {
    let title: String
    var isBusy = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(VesperFont.glassButton)
                .foregroundStyle(.black)
                .padding(.horizontal, 28)
                .frame(minHeight: 48)
                .background(Capsule(style: .continuous).fill(.white))
                .contentShape(Capsule(style: .continuous))
                .opacity(isEnabled && !isBusy ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

enum ProfilePhoto {
    /// A square JPEG small enough to live inside the Profile and its backup.
    static func small(from data: Data, side: CGFloat = 440) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: square, format: format)
            .jpegData(withCompressionQuality: 0.8) { _ in
                image.draw(in: CGRect(
                    x: (side - size.width) / 2,
                    y: (side - size.height) / 2,
                    width: size.width,
                    height: size.height
                ))
            }
    }
}
