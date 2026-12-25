import SwiftUI

/// "Who's watching?": pick a Profile, make a new one, or change one.
struct ProfilesView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var isEditing = false
    @State private var errorMessage: String?

    var body: some View {
        VesperPage(onBack: { router.goBack() }, topInset: 168) { layout, width in
            VStack(spacing: 0) {
                Text(isEditing ? "Who do you want to change?" : "Who’s watching?")
                    .font(.system(size: layout == .compact ? 38 : 52, weight: .heavy))
                    .tracking(-1.56)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                faces(layout: layout, width: width)
                    .padding(.top, layout == .compact ? 48 : 83)

                VStack(spacing: 26) {
                    Text(errorMessage ?? "Everyone gets their own progress, Library and picks. Downloads and sources are shared.")
                        .font(VesperFont.footnote)
                        .lineSpacing(4)
                        .foregroundStyle(errorMessage == nil ? VesperTheme.onDarkBody : VesperTheme.danger)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: layout == .landscape ? nil : 420)
                    VesperRowButton(title: isEditing ? "Done" : "Edit profiles") {
                        withAnimation(.easeOut(duration: 0.18)) { isEditing.toggle() }
                    }
                }
                .padding(.top, layout == .compact ? 48 : 88)
            }
            .padding(.horizontal, layout.horizontalMargin)
        }
    }

    private func faces(layout: VesperLayoutClass, width: CGFloat) -> some View {
        let size: CGFloat = layout == .landscape ? 196 : layout == .portrait ? 210 : 132
        let gap: CGFloat = layout == .landscape ? 52 : layout == .portrait ? 80 : 32
        let room = width - layout.horizontalMargin * 2
        let fitting = max(1, Int((room + gap) / (size + gap)))
        let count = container.profileManager.profiles.count + 1
        let perRow = layout == .landscape ? fitting : min(2, fitting)
        let rows = stride(from: 0, to: count, by: perRow).map { Array($0..<min($0 + perRow, count)) }
        return VStack(spacing: 52) {
            ForEach(rows, id: \.first) { row in
                HStack(alignment: .top, spacing: gap) {
                    ForEach(row, id: \.self) { index in
                        if index < container.profileManager.profiles.count {
                            face(container.profileManager.profiles[index], size: size)
                        } else {
                            newFace(size: size)
                        }
                    }
                }
            }
        }
    }

    private func face(_ profile: Profile, size: CGFloat) -> some View {
        Button {
            isEditing ? router.path.append(.editProfile(profile.id)) : choose(profile)
        } label: {
            VStack(spacing: 22) {
                VesperProfileAvatar(picture: container.profileManager.picture(for: profile), size: size)
                    .overlay {
                        if isEditing {
                            Circle().fill(.black.opacity(0.5))
                            Image(systemName: "pencil")
                                .font(.system(size: size * 0.22, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                name(profile.name)
            }
            .frame(width: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isEditing ? "Change \(profile.name)" : profile.name)
        .accessibilityAddTraits(
            !isEditing && container.profileManager.activeProfileID == profile.id ? .isSelected : []
        )
        .contextMenu {
            Button("Change", systemImage: "pencil") { router.path.append(.editProfile(profile.id)) }
        }
    }

    private func newFace(size: CGFloat) -> some View {
        Button {
            router.path.append(.editProfile(nil))
        } label: {
            VStack(spacing: 22) {
                Image(systemName: "plus")
                    .font(.system(size: size * 0.24, weight: .light))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Circle().fill(VesperTheme.fieldFill))
                name("New")
            }
            .frame(width: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New profile")
    }

    private func name(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    private func choose(_ profile: Profile) {
        Task {
            do {
                if container.profileManager.activeProfileID != profile.id {
                    try await container.profileManager.switchProfile(to: profile.id)
                }
                router.path.removeAll()
                router.open(.home)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
