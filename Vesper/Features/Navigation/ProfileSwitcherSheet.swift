import SwiftUI

struct ProfileSwitcherSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss

    @State private var editingProfile: Profile?
    @State private var showCreateSheet = false
    @State private var pendingDelete: Profile?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Each Profile keeps its own Watch Progress, Library, tracker connections, and playback preferences. Addons, Plugins, Downloads, and Stream Cache are shared on this iPad.")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let errorMessage {
                        VesperMessageBanner(tone: .error, message: errorMessage)
                    }

                    ForEach(container.profileManager.profiles) { profile in
                        profileRow(profile)
                    }

                    Button {
                        showCreateSheet = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus")
                            Text("New Profile")
                        }
                    }
                    .buttonStyle(VesperSecondaryButtonStyle(fullWidth: true))
                    .padding(.top, 4)
                }
                .padding(22)
            }
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle("Profiles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(VesperTheme.accent)
                }
            }
            .sheet(isPresented: $showCreateSheet) {
                ProfileEditorSheet(profile: nil)
            }
            .sheet(item: $editingProfile) { profile in
                ProfileEditorSheet(profile: profile)
            }
            .confirmationDialog(
                "Delete Profile?",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                presenting: pendingDelete
            ) { profile in
                Button("Delete \(profile.name)", role: .destructive) {
                    delete(profile)
                }
                Button("Cancel", role: .cancel) {}
            } message: { profile in
                Text("This removes \(profile.name)'s Watch Progress, Library, and tracker connections. Addons, Plugins, Downloads, and Stream Cache stay on this iPad.")
            }
        }
        .preferredColorScheme(.dark)
    }

    private func profileRow(_ profile: Profile) -> some View {
        let isActive = container.profileManager.activeProfileID == profile.id
        return HStack(spacing: 12) {
            Button {
                switchTo(profile)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(isActive ? VesperTheme.accent.opacity(0.18) : VesperTheme.surfaceElevated)
                        Image(systemName: profile.avatarSymbol)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(isActive ? VesperTheme.accent : VesperTheme.textSecondary)
                    }
                    .frame(width: 44, height: 44)
                    .overlay(
                        Circle().strokeBorder(
                            isActive ? VesperTheme.accent.opacity(0.5) : VesperTheme.border,
                            lineWidth: 1
                        )
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name)
                            .font(VesperFont.headline)
                            .foregroundStyle(VesperTheme.textPrimary)
                            .lineLimit(1)
                        Text(isActive ? "Active Profile" : "Tap to switch")
                            .font(VesperFont.caption)
                            .foregroundStyle(isActive ? VesperTheme.accent : VesperTheme.textTertiary)
                    }

                    Spacer(minLength: 6)

                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(VesperTheme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                editingProfile = profile
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(VesperIconButtonStyle(tint: VesperTheme.textSecondary))
            .accessibilityLabel("Edit \(profile.name)")

            Button {
                pendingDelete = profile
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(
                VesperIconButtonStyle(
                    tint: container.profileManager.profiles.count > 1
                        ? VesperTheme.danger
                        : VesperTheme.textTertiary.opacity(0.5)
                )
            )
            .disabled(container.profileManager.profiles.count <= 1)
            .accessibilityLabel("Delete \(profile.name)")
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .fill(isActive ? VesperTheme.surfaceElevated : VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .strokeBorder(
                    isActive ? VesperTheme.accent.opacity(0.4) : VesperTheme.border,
                    lineWidth: 1
                )
        )
    }

    private func switchTo(_ profile: Profile) {
        guard container.profileManager.activeProfileID != profile.id else {
            dismiss()
            return
        }
        Task {
            do {
                try await container.profileManager.switchProfile(to: profile.id)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func delete(_ profile: Profile) {
        pendingDelete = nil
        Task {
            do {
                try await container.profileManager.deleteProfile(id: profile.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Create / Edit Profile

struct ProfileEditorSheet: View {
    let profile: Profile?

    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var avatarSymbol: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    private let avatarSymbols: [String] = [
        "person.crop.circle",
        "person.crop.circle.fill",
        "star.circle",
        "moon.stars",
        "film.circle",
        "headphones",
        "gamecontroller",
        "airplane",
        "leaf",
        "flame",
        "bolt",
        "eye",
        "heart",
        "book",
        "music.note",
        "sparkles",
        "trophy",
        "globe"
    ]

    init(profile: Profile?) {
        self.profile = profile
        _name = State(initialValue: profile?.name ?? "")
        _avatarSymbol = State(initialValue: profile?.avatarSymbol ?? "person.crop.circle")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let errorMessage {
                        VesperMessageBanner(tone: .error, message: errorMessage)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Profile Name")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textSecondary)
                        TextField("e.g. Living Room, Kids, Movies", text: $name)
                            .font(VesperFont.body)
                            .foregroundStyle(VesperTheme.textPrimary)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(VesperTheme.surfaceElevated)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(VesperTheme.border, lineWidth: 1)
                            )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Avatar")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textSecondary)

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 52), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(avatarSymbols, id: \.self) { symbol in
                                Button {
                                    avatarSymbol = symbol
                                } label: {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(
                                                avatarSymbol == symbol
                                                    ? VesperTheme.accent.opacity(0.18)
                                                    : VesperTheme.surfaceElevated
                                            )
                                        Image(systemName: symbol)
                                            .font(.system(size: 20, weight: .medium))
                                            .foregroundStyle(
                                                avatarSymbol == symbol
                                                    ? VesperTheme.accent
                                                    : VesperTheme.textSecondary
                                            )
                                    }
                                    .frame(height: 50)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(
                                                avatarSymbol == symbol
                                                    ? VesperTheme.accent
                                                    : VesperTheme.border,
                                                lineWidth: avatarSymbol == symbol ? 1.5 : 1
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(symbol)
                            }
                        }
                    }
                }
                .padding(22)
            }
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle(profile == nil ? "New Profile" : "Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView().tint(VesperTheme.accent)
                        } else {
                            Text(profile == nil ? "Create" : "Save")
                                .fontWeight(.semibold)
                                .foregroundStyle(VesperTheme.accent)
                        }
                    }
                    .disabled(trimmedName.isEmpty || isSaving)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !trimmedName.isEmpty, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                if var existing = profile {
                    existing.name = trimmedName
                    existing.avatarSymbol = avatarSymbol
                    try await container.profileManager.updateProfile(existing)
                } else {
                    let created = try await container.profileManager.createProfile(
                        name: trimmedName,
                        avatarSymbol: avatarSymbol
                    )
                    try await container.profileManager.switchProfile(to: created.id)
                }
                isSaving = false
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
