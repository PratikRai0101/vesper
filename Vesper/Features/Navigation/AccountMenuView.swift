import SwiftUI

// MARK: - Account menu model

/// Pure summary of what the account menu shows: profiles, how many sources
/// are on, and the live VPN state. Tested without views.
struct AccountMenuModel: Equatable {
    struct ProfileItem: Identifiable, Equatable {
        let id: UUID
        let name: String
        let picture: ProfilePicture
        let subtitle: String
        let isActive: Bool
    }

    let profiles: [ProfileItem]
    let sourcesOnCount: Int
    let vpnIsOn: Bool

    var sourcesValue: String { "\(sourcesOnCount) on" }
    var vpnValue: String { vpnIsOn ? "On" : "Off" }

    init(
        profiles: [Profile],
        activeProfileID: UUID?,
        addons: [Addon],
        plugins: [Plugin],
        vpnSnapshot: P2PNetworkSnapshot
    ) {
        self.profiles = profiles.map { profile in
            let isActive = profile.id == activeProfileID
            return ProfileItem(
                id: profile.id,
                name: profile.name,
                picture: ProfilePicture.shown(for: profile, among: profiles),
                subtitle: Self.profileSubtitle(for: profile, isActive: isActive),
                isActive: isActive
            )
        }
        self.sourcesOnCount = Self.sourcesOnCount(addons: addons, plugins: plugins)
        self.vpnIsOn = vpnSnapshot.isVPNActive
    }

    /// Enabled Addons plus enabled Plugins; the shared Sources screen lists both.
    static func sourcesOnCount(addons: [Addon], plugins: [Plugin]) -> Int {
        addons.filter(\.isEnabled).count + plugins.filter(\.isEnabled).count
    }

    static func profileSubtitle(
        for profile: Profile,
        isActive: Bool,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        if isActive { return "Watching now" }
        return "Last here \(lastHere(profile.updatedAt, now: now, calendar: calendar))"
    }

    /// "today", "yesterday", "on Friday" within the past week, then "on 3 Dec".
    static func lastHere(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        if days < 7 {
            let index = calendar.component(.weekday, from: date) - 1
            let names = [
                "Sunday", "Monday", "Tuesday", "Wednesday",
                "Thursday", "Friday", "Saturday"
            ]
            return "on \(names.indices.contains(index) ? names[index] : "Sunday")"
        }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        let month = months[min(max((parts.month ?? 1) - 1, 0), 11)]
        let year = parts.year == calendar.component(.year, from: now) ? "" : " \(parts.year ?? 0)"
        return "on \(parts.day ?? 1) \(month)\(year)"
    }
}

// MARK: - Menu

/// Dropdown account menu opened from the profile picture: profile switching,
/// Profiles, Sources (with the count on), Settings and VPN state.
struct AccountMenuView: View {
    @Environment(AppContainer.self) private var container

    let model: AccountMenuModel
    let width: CGFloat
    let onClose: () -> Void
    /// After another profile took over: its Home, not the last one's page.
    let onSwitched: () -> Void
    let onShowProfiles: () -> Void
    let onOpenSources: () -> Void
    let onOpenSettings: () -> Void
    let onOpenVPN: () -> Void

    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.profiles) { item in
                profileRow(item)
            }

            Rectangle()
                .fill(VesperTheme.divider)
                .frame(height: 1)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)

            actionRow(
                systemImage: "person",
                title: "Profiles",
                value: nil
            ) {
                onClose()
                onShowProfiles()
            }
            actionRow(
                systemImage: "rectangle.stack",
                title: "Sources",
                value: model.sourcesValue
            ) {
                onClose()
                onOpenSources()
            }
            actionRow(
                systemImage: "slider.horizontal.3",
                title: "Settings",
                value: nil
            ) {
                onClose()
                onOpenSettings()
            }
            actionRow(
                systemImage: "lock",
                title: "VPN",
                value: model.vpnValue
            ) {
                onClose()
                onOpenVPN()
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(VesperFont.captionSmall)
                    .foregroundStyle(VesperTheme.danger)
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
            }
        }
        .padding(12)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(VesperTheme.accountMenuFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.6), radius: 40, x: 0, y: 30)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profile menu")
    }

    // MARK: - Rows

    private func profileRow(_ item: AccountMenuModel.ProfileItem) -> some View {
        Button {
            selectProfile(item)
        } label: {
            HStack(spacing: 14) {
                VesperProfileAvatar(
                    picture: item.picture,
                    size: 44
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(VesperFont.rowTitle)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(VesperFont.rowSub)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if item.isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 68)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(item.isActive ? Color.white.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.name), \(item.subtitle)")
        .accessibilityAddTraits(item.isActive ? [.isSelected] : [])
    }

    private func actionRow(
        systemImage: String,
        title: String,
        value: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 24)
                Text(title)
                    .font(VesperFont.rowTitle)
                    .foregroundStyle(VesperTheme.textPrimary)
                Spacer(minLength: 8)
                if let value {
                    Text(value)
                        .font(.system(size: 15))
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.56))
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Actions

    private func selectProfile(_ item: AccountMenuModel.ProfileItem) {
        guard !item.isActive else {
            onClose()
            return
        }
        Task {
            do {
                try await container.profileManager.switchProfile(to: item.id)
                errorMessage = nil
                onSwitched()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

#Preview("Account menu") {
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    let active = Profile(
        name: "Main",
        avatarSymbol: "person.crop.circle.fill",
        createdAt: now,
        updatedAt: now
    )
    let family = Profile(
        name: "Family",
        avatarSymbol: "star.circle",
        createdAt: now.addingTimeInterval(-86400 * 6),
        updatedAt: now.addingTimeInterval(-86400 * 2)
    )
    let model = AccountMenuModel(
        profiles: [active, family],
        activeProfileID: active.id,
        addons: [
            Addon(id: "a", name: "Cinemeta", manifestURL: URL(string: "https://example.com")!, isEnabled: true),
            Addon(id: "b", name: "Off", manifestURL: URL(string: "https://example.com")!, isEnabled: false)
        ],
        plugins: [
            Plugin(id: "p", name: "Open films", scriptURL: URL(string: "https://example.com")!, isEnabled: true)
        ],
        vpnSnapshot: P2PNetworkSnapshot(isVPNActive: true)
    )
    ZStack(alignment: .topTrailing) {
        VesperTheme.pageBackground.ignoresSafeArea()
        AccountMenuView(
            model: model,
            width: 368,
            onClose: {},
            onSwitched: {},
            onShowProfiles: {},
            onOpenSources: {},
            onOpenSettings: {},
            onOpenVPN: {}
        )
        .padding(.top, 84)
        .padding(.trailing, 32)
    }
    .frame(width: 640, height: 520)
}
