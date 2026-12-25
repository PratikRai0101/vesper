import SwiftUI

/// Settings: the list of pages on the left, the chosen one on the right.
struct SettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var section: SettingsSection
    @State private var dialog: SettingsDialog?
    @State private var backup = BackupFlow()

    init(section: SettingsSection = .watching) {
        _section = State(initialValue: section)
    }

    var body: some View {
        VesperPage(onBack: { router.goBack() }) { layout, _ in
            switch layout {
            case .landscape:
                HStack(alignment: .top, spacing: 0) {
                    menu(titleSize: 44).frame(width: 270).padding(.trailing, 102)
                    page.frame(maxWidth: 726, alignment: .leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, VesperLayout.landscapeMargin)
            case .portrait:
                HStack(alignment: .top, spacing: 0) {
                    menu(titleSize: 44).frame(width: 216).padding(.trailing, 34)
                    page.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, VesperLayout.portraitMargin)
            case .compact:
                VStack(alignment: .leading, spacing: 28) {
                    heading(size: 38)
                    compactMenu
                    page
                }
                .padding(.horizontal, VesperLayout.compactMargin)
            }
        }
        .modifier(SettingsDialogs(dialog: $dialog, backup: backup))
        .modifier(BackupFilePanels(flow: backup))
    }

    // MARK: - List of pages

    private func heading(size: CGFloat) -> some View {
        Text("Settings")
            .font(.system(size: size, weight: .heavy))
            .tracking(-1.32)
            .foregroundStyle(.white)
            .accessibilityAddTraits(.isHeader)
    }

    private func menu(titleSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            heading(size: titleSize)
            VStack(spacing: 4) {
                ForEach(SettingsSection.allCases) { menuButton($0, fillsWidth: true) }
            }
            .padding(.leading, -8)
        }
    }

    private var compactMenu: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(SettingsSection.allCases) { menuButton($0, fillsWidth: false) }
            }
            .padding(.horizontal, VesperLayout.compactMargin)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -VesperLayout.compactMargin)
    }

    private func menuButton(_ item: SettingsSection, fillsWidth: Bool) -> some View {
        let isSelected = item == section
        return Button {
            section = item
        } label: {
            Text(item.title)
                .font(VesperFont.rowTitle)
                .foregroundStyle(isSelected ? Color.black : Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 20)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 52, alignment: .leading)
                .background(Capsule(style: .continuous).fill(isSelected ? Color.white : Color.clear))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Chosen page

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(section.title)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.6)
                .foregroundStyle(.white)
                .frame(minHeight: 46)
                .padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)
            switch section {
            case .watching: WatchingSettings()
            case .suggestions: SuggestionSettings(dialog: $dialog)
            case .torrents: TorrentSettings()
            case .space: SpaceSettings(dialog: $dialog)
            case .filmInformation: FilmInformationSettings()
            case .trackers: TrackerSettings(dialog: $dialog)
            case .backup: BackupSettings(flow: backup)
            }
        }
        .id(section)
    }
}

// MARK: - Row with anything at its end

struct SettingsRow<Trailing: View>: View {
    let title: String
    var note: String? = nil
    var showsDivider = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 24) {
                text.frame(minWidth: 190, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
                trailing
            }
            VStack(alignment: .leading, spacing: 14) {
                text
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .frame(minHeight: 78)
        .overlay(alignment: .top) {
            if showsDivider {
                Rectangle().fill(VesperTheme.divider).frame(height: 1)
            }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(VesperFont.listTitle)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            if let note {
                Text(note)
                    .font(VesperFont.listSub)
                    .lineSpacing(2)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 470, alignment: .leading)
            }
        }
    }
}

struct SettingsSwitchRow: View {
    let title: String
    var note: String? = nil
    var showsDivider = true
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, note: note, showsDivider: showsDivider) {
            VesperSwitch(isOn: $isOn, accessibilityLabel: title)
        }
    }
}

struct SettingsIntro: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 17))
            .lineSpacing(4)
            .foregroundStyle(VesperTheme.onDarkBody)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One line under a page that says what just happened or went wrong.
struct SettingsNotice: View {
    let text: String
    var isProblem = false

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isProblem ? VesperTheme.destructiveText : VesperTheme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
            .transition(.opacity)
    }
}

// MARK: - Bindings

extension AppContainer {
    func settingsBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.profileManager.settings[keyPath: keyPath] },
            set: { value in
                Task { try? await self.updateSettings { $0[keyPath: keyPath] = value } }
            }
        )
    }

    func playbackBinding<Value>(_ keyPath: WritableKeyPath<PlaybackPreferences, Value>) -> Binding<Value> {
        Binding(
            get: {
                (self.profileManager.activeProfile?.playbackPreferences ?? PlaybackPreferences())[keyPath: keyPath]
            },
            set: { value in
                Task { try? await self.updatePlaybackPreferences { $0[keyPath: keyPath] = value } }
            }
        )
    }
}
