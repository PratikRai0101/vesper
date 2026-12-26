import SwiftUI

// MARK: - Watching

struct WatchingSettings: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(
                title: "When you press Play",
                note: "For something new. Anything you’ve started keeps its stream.",
                showsDivider: false
            ) {
                VesperSegmentedChoice(
                    options: [(StreamStartMode.autoPlay, "Start"), (.picker, "Let me choose")],
                    selection: container.playbackBinding(\.streamStartMode)
                )
            }
            SettingsSwitchRow(
                title: "Next episode",
                note: "Offered as the credits start.",
                isOn: container.playbackBinding(\.autoPlayNextEpisode)
            )
            SettingsSwitchRow(title: "Skip intros", isOn: container.playbackBinding(\.autoSkipIntro))
            SettingsSwitchRow(title: "Skip recaps", isOn: container.playbackBinding(\.autoSkipRecap))
            SettingsSwitchRow(title: "Skip credits", isOn: container.playbackBinding(\.autoSkipOutro))
            SettingsRow(title: "Audio") {
                let choice = container.playbackBinding(\.audioLanguage)
                VesperMenuValue(value: LanguageChoice.audioName(choice.wrappedValue), accessibilityLabel: "Audio") {
                    Picker("Audio", selection: choice) {
                        Text("Original").tag(String?.none)
                        languages
                    }
                }
            }
            SettingsRow(title: "Subtitles") {
                let choice = container.playbackBinding(\.subtitleLanguage)
                VesperMenuValue(value: LanguageChoice.subtitleName(choice.wrappedValue), accessibilityLabel: "Subtitles") {
                    Picker("Subtitles", selection: choice) {
                        Text("Off").tag(String?.some(SubtitleTrackMatcher.offPreference))
                        Text("Same as this iPad").tag(String?.none)
                        languages
                    }
                }
            }
        }
    }

    private var languages: some View {
        ForEach(LanguageChoice.common, id: \.code) { language in
            Text(language.name).tag(String?.some(language.code))
        }
    }
}

// MARK: - Suggestions

struct SuggestionSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Binding var dialog: SettingsDialog?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSwitchRow(
                title: "Suggest things to watch",
                note: "Worked out on this iPad from what you finish, save and skip.",
                showsDivider: false,
                isOn: Binding(
                    get: { container.profileManager.recommendationState.onboarding.isEnabled },
                    set: { isOn in
                        Task { try? await container.profileManager.setRecommendationsEnabled(isOn) }
                    }
                )
            )
            SettingsRow(
                title: "Start again",
                note: "Forgets your likes and skips. Your Library and progress stay."
            ) {
                VesperRowButton(title: "Forget") { dialog = .forget }
            }
            SettingsRow(title: "Picks from YouTube", note: "How much of what, and which channels.") {
                VesperRowButton(title: "Tune") { router.path.append(.tunePicks) }
            }
            SettingsRow(title: "What Vesper knows", note: "Everything Picks learned from you, line by line.") {
                VesperRowButton(title: "See") { router.path.append(.picksKnowledge) }
            }
        }
    }
}

// MARK: - VPN and torrents

struct TorrentSettings: View {
    @Environment(AppContainer.self) private var container
    @State private var network = P2PNetworkSnapshot()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                Image(systemName: network.isVPNActive ? "checkmark" : "lock.open")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(network.isVPNActive ? VesperTheme.accentForeground : .white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(network.isVPNActive ? VesperTheme.accent : VesperTheme.secondaryFill))
                VStack(alignment: .leading, spacing: 3) {
                    Text(network.isVPNActive ? "VPN is on" : "VPN is off")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                    Text(status)
                        .font(VesperFont.listSub)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 20)
            .padding(.horizontal, 24)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.08)))
            .accessibilityElement(children: .combine)
            .padding(.bottom, 14)

            SettingsSwitchRow(
                title: "Only use torrents with a VPN on",
                note: "Direct streams and downloads still play without one.",
                showsDivider: false,
                isOn: container.settingsBinding(\.vpnOnlyP2P)
            )
            SettingsSwitchRow(
                title: "Only use torrents on Wi-Fi",
                isOn: container.settingsBinding(\.wifiOnlyP2P)
            )
            Text("These two apply to every profile.")
                .font(VesperFont.listSub)
                .foregroundStyle(VesperTheme.onDarkBody)
                .padding(.top, 20)
        }
        .task {
            while !Task.isCancelled {
                network = container.p2pGuard.currentSnapshot()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var status: String {
        TorrentStatusCopy.text(for: container.p2pGuard.decision(settings: container.profileManager.settings), network: network)
    }
}

enum TorrentStatusCopy {
    static func text(for decision: P2PGuardDecision, network: P2PNetworkSnapshot) -> String {
        guard network.isConnected else { return "This iPad is offline." }
        switch decision {
        case .blocked(.vpnRequired): return "Torrents wait until it’s on."
        case .blocked(.wifiRequired): return "Torrents wait until you’re on Wi-Fi."
        case .allowed: break
        }
        return network.isVPNActive ? "Torrents are going through it." : "Torrents use your own connection."
    }
}

// MARK: - Space

struct SpaceSettings: View {
    @Environment(AppContainer.self) private var container
    @Binding var dialog: SettingsDialog?
    @State private var freeBytes: Int64 = 0

    private var space: SpaceSummary {
        SpaceSummary(
            downloadsBytes: container.profileManager.downloads.reduce(0) { $0 + $1.downloadedBytes },
            cacheBytes: container.streamCacheManager.totalCacheBytes(),
            freeBytes: freeBytes
        )
    }

    var body: some View {
        let space = space
        let limit = container.profileManager.settings.streamCacheLimitGB
        VStack(alignment: .leading, spacing: 0) {
            VesperStorageBar(downloadsFraction: space.downloadsFraction, cacheFraction: space.cacheFraction)
                .accessibilityHidden(true)
                .padding(.top, 8)
            VStack(spacing: 16) {
                VesperStorageLegendRow(color: .white, title: "Downloads", value: VesperFormat.bytes(space.downloadsBytes))
                VesperStorageLegendRow(color: VesperTheme.accent, title: "Stream cache", value: VesperFormat.bytes(space.cacheBytes))
                VesperStorageLegendRow(color: .white.opacity(0.3), title: "Free", value: VesperFormat.bytes(space.freeBytes))
            }
            .padding(.top, 16)
            .padding(.bottom, 26)

            SettingsRow(
                title: "Stream cache limit",
                note: "Older streams make room for newer ones. Downloads are never touched."
            ) {
                VesperMenuValue(value: "\(limit) GB", accessibilityLabel: "Stream cache limit") {
                    Picker("Stream cache limit", selection: container.settingsBinding(\.streamCacheLimitGB)) {
                        ForEach(SpaceSummary.limitChoices(current: limit), id: \.self) { Text("\($0) GB").tag($0) }
                    }
                }
            }
            SettingsSwitchRow(
                title: "Keep downloading in the background",
                note: "Full speed while you use other apps. Uses a little more battery.",
                isOn: container.settingsBinding(\.backgroundDownloadKeepAlive)
            )
            SettingsRow(title: "Clear the stream cache") {
                if space.cacheBytes > 0 {
                    VesperRowButton(title: "Clear \(VesperFormat.bytes(space.cacheBytes))") {
                        dialog = .clearCache(space.cacheBytes)
                    }
                } else {
                    Text("Empty").font(.system(size: 16)).foregroundStyle(VesperTheme.textSecondary)
                }
            }
        }
        .task(id: space.cacheBytes) {
            freeBytes = DirectDownloadRules.availableDiskBytes(at: URL.documentsDirectory) ?? 0
        }
    }
}

// MARK: - Film information

struct FilmInformationSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.openURL) private var openURL
    @State private var asksForAddress = false
    @State private var address = ""

    private var usesOwnAddress: Bool {
        container.profileManager.settings.tmdbBaseURL != AppSettings.defaultTMDBBaseURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsIntro(text: "Posters, descriptions and episode lists come from TMDB. It needs a free key.")
                .padding(.bottom, 22)
            TMDBKeyField().padding(.bottom, 12)
            SettingsRow(title: "Get a free key", note: "Opens themoviedb.org in Safari.", showsDivider: false) {
                Button {
                    openURL(TMDBKeyField.signUpURL)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Get a free key in Safari")
                .padding(.trailing, -10)
            }
            SettingsRow(title: "Server address", note: "Only for networks that block TMDB.") {
                VesperMenuValue(value: usesOwnAddress ? "Your own" : "Automatic", accessibilityLabel: "Server address") {
                    Button {
                        asksForAddress = false
                        save(address: AppSettings.defaultTMDBBaseURL)
                    } label: {
                        Label("Automatic", systemImage: usesOwnAddress ? "" : "checkmark")
                    }
                    Button {
                        address = usesOwnAddress ? container.profileManager.settings.tmdbBaseURL : ""
                        asksForAddress = true
                    } label: {
                        Label("Your own…", systemImage: usesOwnAddress ? "checkmark" : "")
                    }
                }
            }
            if asksForAddress || usesOwnAddress {
                HStack(alignment: .bottom, spacing: 12) {
                    VesperTextField(label: "Address", placeholder: "https://…/3", text: $address, keyboardType: .URL)
                    VesperRowButton(title: "Use it", look: .white) { save(address: address) }
                        .padding(.bottom, 6)
                        .disabled(URL(string: address)?.host == nil)
                }
                .padding(.top, 8)
            }
        }
        .onAppear {
            if usesOwnAddress { address = container.profileManager.settings.tmdbBaseURL }
        }
    }

    private func save(address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { try? await container.updateSettings { $0.tmdbBaseURL = trimmed } }
    }
}

/// The key, whether it works, and Show. Saves as soon as the key changes.
struct TMDBKeyField: View {
    static let signUpURL = URL(string: "https://www.themoviedb.org/settings/api")!

    @Environment(AppContainer.self) private var container
    /// First launch offers Paste; Settings offers Show.
    var offersPaste = false
    var onResult: (TMDBKeyValidation) -> Void = { _ in }

    @State private var key = ""
    @State private var isShown = false
    @State private var didLoad = false
    @State private var result: TMDBKeyValidation = .empty

    private struct Check: Equatable {
        let key: String
        let address: String
        let ready: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Group {
                    if isShown || offersPaste {
                        TextField("", text: $key, prompt: prompt)
                    } else {
                        SecureField("", text: $key, prompt: prompt)
                    }
                }
                .font(.system(size: 18))
                .foregroundStyle(.white)
                .tint(VesperTheme.accent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("TMDB key")
                state
                if offersPaste {
                    if key.isEmpty {
                        VesperPasteButton(shape: .roundedRectangle(radius: 14)) {
                            key = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(VesperTheme.secondaryFill))
                    }
                } else if !key.isEmpty {
                    smallButton(isShown ? "Hide" : "Show") { isShown.toggle() }
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 8)
            .frame(minHeight: 64)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(offersPaste ? 0.12 : 0.10))
            )
            if let problem {
                Text(problem)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VesperTheme.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            guard !didLoad else { return }
            key = container.profileManager.settings.tmdbAPIKey
            didLoad = true
        }
        .task(id: Check(key: key, address: container.profileManager.settings.tmdbBaseURL, ready: didLoad)) {
            await check()
        }
    }

    private var prompt: Text { Text("Your TMDB key").foregroundStyle(VesperTheme.textSecondary) }

    @ViewBuilder
    private var state: some View {
        switch result {
        case .checking:
            ProgressView().controlSize(.small).tint(VesperTheme.accent)
        case .valid:
            HStack(spacing: 7) {
                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                Text("Working").font(VesperFont.quietButton)
            }
            .foregroundStyle(VesperTheme.accent)
            .padding(.trailing, offersPaste ? 14 : 0)
        default:
            EmptyView()
        }
    }

    private var problem: String? {
        switch result {
        case .invalid: return "TMDB doesn’t know this key. Check that you copied all of it."
        case .unreachable: return "TMDB can’t be reached right now, so the key isn’t checked yet."
        default: return nil
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: offersPaste ? .bold : .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, offersPaste ? 22 : 18)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func check() async {
        guard didLoad else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNew = trimmed != container.profileManager.settings.tmdbAPIKey
        if isNew {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            try? await container.updateSettings { $0.tmdbAPIKey = trimmed }
        }
        guard !trimmed.isEmpty else { return finish(.empty) }
        result = .checking
        let checked = await container.validateTMDBKey(trimmed)
        guard !Task.isCancelled else { return }
        finish(checked)
    }

    private func finish(_ outcome: TMDBKeyValidation) {
        result = outcome
        onResult(outcome)
    }
}

// MARK: - Trakt and Simkl

struct TrackerSettings: View {
    @Environment(AppContainer.self) private var container
    @Binding var dialog: SettingsDialog?
    @State private var isSyncing = false
    @State private var notice: (text: String, isProblem: Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsIntro(text: "Keeps your progress and watchlist the same everywhere. Each profile signs in on its own.")
                .padding(.bottom, 18)
            row(.trakt)
            row(.simkl)
            if let notice {
                SettingsNotice(text: notice.text, isProblem: notice.isProblem)
            }
        }
    }

    private func row(_ service: TrackerService) -> some View {
        let profile = container.profileManager.activeProfile
        let isSignedIn = service.isSignedIn(profile)
        return SettingsRow(
            title: service.name,
            note: TrackerCopy.status(isSignedIn: isSignedIn, lastSyncedAt: profile?.lastSyncedAt)
        ) {
            if isSignedIn {
                HStack(spacing: 10) {
                    VesperRowButton(title: "Sync now", isBusy: isSyncing, action: sync)
                    VesperRowButton(title: "Sign out") { dialog = .signOut(service) }
                }
            } else {
                VesperRowButton(title: "Sign in", look: .white) { dialog = .signIn(service) }
            }
        }
    }

    private func sync() {
        guard !isSyncing else { return }
        isSyncing = true
        notice = nil
        Task {
            defer { isSyncing = false }
            do {
                let summary = try await container.syncCoordinator.syncActiveProfile(using: container.profileManager)
                if !summary.errors.isEmpty {
                    notice = (summary.errors.joined(separator: "\n"), true)
                }
            } catch {
                notice = (error.localizedDescription, true)
            }
        }
    }
}
