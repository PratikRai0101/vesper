import SwiftUI
import UniformTypeIdentifiers

private struct TMDBTaskKey: Equatable {
    let input: String
    let ready: Bool
}

private enum SettingsTrackerKind {
    case trakt
    case simkl
}

struct SettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.openURL) private var openURL

    @State private var showProfileSwitcher = false
    @State private var showTraktSheet = false
    @State private var showSimklSheet = false

    @State private var tmdbKeyInput = ""
    @State private var revealTMDBKey = false
    @State private var tmdbValidation: TMDBKeyValidation = .empty
    @State private var didLoadTMDBKey = false
    @State private var tmdbBaseURLInput = AppSettings.defaultTMDBBaseURL
    @State private var showAdvancedTMDB = false

    @State private var networkSnapshot = P2PNetworkSnapshot()

    @State private var showClearCacheConfirmation = false
    @State private var isClearingCache = false

    @State private var isSyncing = false
    @State private var syncMessage: String?
    @State private var syncError: String?

    @State private var backupDocument: BackupDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var showImportConfirmation = false
    @State private var backupMessage: String?
    @State private var backupError: String?

    private let languageOptions: [(code: String?, name: String)] = [
        (nil, "System Default"),
        ("en", "English"),
        ("es", "Spanish"),
        ("fr", "French"),
        ("de", "German"),
        ("it", "Italian"),
        ("pt", "Portuguese"),
        ("ja", "Japanese"),
        ("ko", "Korean"),
        ("zh", "Chinese"),
        ("hi", "Hindi"),
        ("ar", "Arabic"),
        ("ru", "Russian")
    ]

    private var subtitleLanguageOptions: [(code: String?, name: String)] {
        [languageOptions[0], ("off", "Off")] + languageOptions.dropFirst()
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                profileAndPlaybackSection
                RecommendationSettingsSection()
                tmdbSection
                p2pSection
                storageSection
                trackerSection
                backupSection
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !didLoadTMDBKey else { return }
            let settings = container.profileManager.settings
            tmdbKeyInput = settings.tmdbAPIKey
            tmdbBaseURLInput = settings.tmdbBaseURL
            didLoadTMDBKey = true
        }
        .task {
            while !Task.isCancelled {
                networkSnapshot = container.p2pGuard.currentSnapshot()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .task(id: TMDBTaskKey(input: tmdbKeyInput, ready: didLoadTMDBKey)) {
            guard didLoadTMDBKey else { return }
            await handleTMDBKeyChange(tmdbKeyInput)
        }
        .sheet(isPresented: $showProfileSwitcher) {
            ProfileSwitcherSheet()
        }
        .sheet(isPresented: $showTraktSheet) {
            TraktSignInSheet()
        }
        .sheet(isPresented: $showSimklSheet) {
            SimklSignInSheet()
        }
        .fileExporter(
            isPresented: $isExporting,
            document: backupDocument,
            contentType: .json,
            defaultFilename: backupFilename
        ) { result in
            switch result {
            case .success:
                backupError = nil
                backupMessage = "Backup exported as a portable JSON file."
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    backupError = error.localizedDescription
                }
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleImportResult(result)
        }
        .confirmationDialog(
            "Clear Stream Cache?",
            isPresented: $showClearCacheConfirmation
        ) {
            Button("Clear Stream Cache", role: .destructive) {
                clearStreamCache()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes temporary cached torrent data. Persistent Downloads are never touched.")
        }
        .confirmationDialog(
            "Import Backup?",
            isPresented: $showImportConfirmation
        ) {
            Button("Choose Backup File", role: .destructive) {
                isImporting = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Importing replaces all current Profiles, Watch Progress, Library, Addons, Plugins, Plugin Repositories, Downloads metadata, and Settings on this iPad.")
        }
    }

    // MARK: - Profile & Playback

    private var profileAndPlaybackSection: some View {
        settingsSection("Profile & Playback") {
            profileSummaryCard

            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Stream Start Mode")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Stream Picker lets you choose between Addon, Plugin, and Download Streams. Instant Auto-Play picks the highest-ranked allowed Stream automatically and falls back to the Stream Picker when none is playable. Either way, a Title you have already watched starts again with the same Stream.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("Stream Start Mode", selection: prefBinding(\.streamStartMode)) {
                        Text("Stream Picker").tag(StreamStartMode.picker)
                        Text("Instant Auto-Play").tag(StreamStartMode.autoPlay)
                    }
                    .pickerStyle(.segmented)
                    .tint(VesperTheme.accent)
                }
            }

            VesperCard {
                VStack(spacing: 0) {
                    settingsToggleRow(
                        title: "Auto-Play Next Episode",
                        subtitle: "Offer the next Episode as the current one finishes.",
                        icon: "forward.end.fill",
                        isOn: prefBinding(\.autoPlayNextEpisode)
                    )
                    hairlineDivider
                    settingsToggleRow(
                        title: "Auto-Skip Intro",
                        subtitle: "Automatically skip detected intro Skip Segments.",
                        icon: "forward.frame.fill",
                        isOn: prefBinding(\.autoSkipIntro)
                    )
                    hairlineDivider
                    settingsToggleRow(
                        title: "Auto-Skip Recap",
                        subtitle: "Automatically skip detected recap Skip Segments.",
                        icon: "arrow.uturn.backward.circle.fill",
                        isOn: prefBinding(\.autoSkipRecap)
                    )
                    hairlineDivider
                    settingsToggleRow(
                        title: "Auto-Skip Outro",
                        subtitle: "Automatically skip detected outro Skip Segments.",
                        icon: "forward.end.circle.fill",
                        isOn: prefBinding(\.autoSkipOutro)
                    )
                }
            }

            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Preferred Languages")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    languageMenuRow(
                        title: "Audio Language",
                        icon: "speaker.wave.2.fill",
                        selection: prefBinding(\.audioLanguage),
                        options: languageOptions
                    )
                    hairlineDivider
                    languageMenuRow(
                        title: "Subtitle Language",
                        icon: "captions.bubble.fill",
                        selection: prefBinding(\.subtitleLanguage),
                        options: subtitleLanguageOptions
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var profileSummaryCard: some View {
        if let profile = container.profileManager.activeProfile {
            let libraryCount = container.profileManager.library.count
            let progressCount = container.profileManager.watchProgress.count
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(VesperTheme.accent.opacity(0.16))
                    Image(systemName: profile.avatarSymbol)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(VesperTheme.accent)
                }
                .frame(width: 52, height: 52)
                .overlay(Circle().strokeBorder(VesperTheme.accent.opacity(0.4), lineWidth: 1))

                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name)
                        .font(VesperFont.title)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(libraryCount) Library Titles · \(progressCount) Watch Progress records")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                }

                Spacer(minLength: 8)

                Button {
                    showProfileSwitcher = true
                } label: {
                    Label("Switch Profile", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                    .fill(VesperTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
        }
    }

    // MARK: - TMDB Metadata

    private var tmdbSection: some View {
        settingsSection("TMDB Metadata") {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        Label("TMDB API Key", systemImage: "key.horizontal.fill")
                            .font(VesperFont.headline)
                            .foregroundStyle(VesperTheme.textPrimary)
                        Spacer(minLength: 8)
                        tmdbValidationIndicator
                    }

                    Text("Vesper anchors every Title to a TMDB identity with linked IMDb IDs for Addons, Plugins, Skip Segments, and Trakt/Simkl sync. Create a free API key at themoviedb.org/settings/api.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Group {
                            if revealTMDBKey {
                                TextField("TMDB API key", text: $tmdbKeyInput)
                            } else {
                                SecureField("TMDB API key", text: $tmdbKeyInput)
                            }
                        }
                        .font(VesperFont.body)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(VesperTheme.surfaceElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(VesperTheme.border, lineWidth: 1)
                        )

                        Button {
                            revealTMDBKey.toggle()
                        } label: {
                            Image(systemName: revealTMDBKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(VesperIconButtonStyle(tint: VesperTheme.textSecondary))
                        .accessibilityLabel(revealTMDBKey ? "Hide TMDB API key" : "Show TMDB API key")
                    }

                    tmdbValidationDetail

                    HStack(spacing: 10) {
                        Button {
                            if let url = URL(string: "https://www.themoviedb.org/settings/api") {
                                openURL(url)
                            }
                        } label: {
                            Label("Open themoviedb.org/settings/api", systemImage: "safari")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle())

                        Button {
                            Task {
                                let trimmed = tmdbKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                let saved = container.profileManager.settings.tmdbAPIKey
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                if trimmed != saved {
                                    try? await container.updateSettings { $0.tmdbAPIKey = trimmed }
                                }
                                tmdbValidation = trimmed.isEmpty ? .empty : .checking
                                let result = await container.validateTMDBKey(trimmed)
                                tmdbValidation = result
                            }
                        } label: {
                            Label("Validate Key", systemImage: "checkmark.shield")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
                        .disabled(tmdbKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer(minLength: 0)
                    }

                    Divider()
                        .overlay(VesperTheme.borderSubtle)

                    DisclosureGroup(isExpanded: $showAdvancedTMDB) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("TMDB Base URL")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textPrimary)

                            TextField(AppSettings.defaultTMDBBaseURL, text: $tmdbBaseURLInput)
                                .font(VesperFont.body)
                                .foregroundStyle(VesperTheme.textPrimary)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(VesperTheme.surfaceElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                                )

                            Text("By default Vesper automatically fails over between api.themoviedb.org and api.tmdb.org when one is slow or blocked. Point to a TMDB v3 mirror or proxy only for a custom host; a custom Base URL contacts only that host. Leave the default unless you need a custom mirror.")
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 10) {
                                Button {
                                    saveTMDBBaseURL()
                                } label: {
                                    Label("Save Base URL", systemImage: "checkmark.circle")
                                }
                                .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))

                                Button {
                                    tmdbBaseURLInput = AppSettings.defaultTMDBBaseURL
                                    saveTMDBBaseURL()
                                } label: {
                                    Label("Reset to Default", systemImage: "arrow.counterclockwise")
                                }
                                .buttonStyle(VesperSecondaryButtonStyle())

                                Spacer(minLength: 0)
                            }
                        }
                        .padding(.top, 10)
                    } label: {
                        Label("Advanced: TMDB Base URL", systemImage: "gearshape.2")
                            .font(VesperFont.callout)
                            .foregroundStyle(VesperTheme.textSecondary)
                    }
                    .tint(VesperTheme.accent)
                }
            }
        }
    }

    @ViewBuilder
    private var tmdbValidationIndicator: some View {
        switch tmdbValidation {
        case .empty:
            VesperBadge(text: "Not configured", systemImage: "key.slash", tint: VesperTheme.textSecondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).tint(VesperTheme.accent)
                Text("Checking…")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
            }
        case .valid:
            VesperBadge(text: "API key valid", systemImage: "checkmark.circle.fill", tint: VesperTheme.success)
        case .invalid:
            VesperBadge(text: "Invalid key", systemImage: "xmark.circle.fill", tint: VesperTheme.danger)
        case .unreachable:
            VesperBadge(text: "Network unavailable", systemImage: "wifi.exclamationmark", tint: VesperTheme.warning)
        }
    }

    @ViewBuilder
    private var tmdbValidationDetail: some View {
        switch tmdbValidation {
        case .invalid(let message):
            Text(message)
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
        case .unreachable(let message):
            Text("Could not reach TMDB to validate the key: \(message)")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        case .valid:
            Text("Validated against TMDB. Shelves, Search, Title details, and Episodes are unlocked.")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.success)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }

    // MARK: - P2P Safety & Network

    private var p2pSection: some View {
        settingsSection("P2P Safety & Network") {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Live Network Status")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)

                    HStack(spacing: 8) {
                        vpnStatusBadge
                        networkStatusBadge
                    }

                    Text(networkDetailText)
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VesperCard {
                VStack(spacing: 0) {
                    settingsToggleRow(
                        title: "VPN-only P2P Lock",
                        subtitle: "Block P2P torrent Streams and Downloads unless a VPN tunnel is active. Direct HTTP Streams and local Downloads stay allowed.",
                        icon: "lock.shield.fill",
                        isOn: settingsBinding(\.vpnOnlyP2P)
                    )
                    hairlineDivider
                    settingsToggleRow(
                        title: "Wi-Fi-only P2P",
                        subtitle: "Block P2P torrent Streams and Downloads on cellular connections.",
                        icon: "wifi",
                        isOn: settingsBinding(\.wifiOnlyP2P)
                    )
                }
            }

            Text("P2P safety settings are device-wide and apply to Streams and Downloads for every Profile.")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)
        }
    }

    private var vpnStatusBadge: some View {
        if networkSnapshot.isVPNActive {
            let interfaces = networkSnapshot.activeVPNInterfaces.joined(separator: ", ")
            return VesperBadge(
                text: interfaces.isEmpty ? "VPN Active" : "VPN Active · \(interfaces)",
                systemImage: "lock.shield.fill",
                tint: VesperTheme.success
            )
        }
        return VesperBadge(text: "VPN Off", systemImage: "lock.open", tint: VesperTheme.textSecondary)
    }

    private var networkStatusBadge: some View {
        if !networkSnapshot.isConnected {
            return VesperBadge(text: "Offline", systemImage: "wifi.slash", tint: VesperTheme.danger)
        }
        if networkSnapshot.isCellular && !networkSnapshot.isWiFi {
            return VesperBadge(text: "Cellular", systemImage: "antenna.radiowaves.left.and.right", tint: VesperTheme.warning)
        }
        if networkSnapshot.isWiFi {
            return VesperBadge(text: "Wi-Fi", systemImage: "wifi", tint: VesperTheme.success)
        }
        return VesperBadge(text: "Connected", systemImage: "network", tint: VesperTheme.textSecondary)
    }

    private var networkDetailText: String {
        if !networkSnapshot.isConnected {
            return "No network connection. Local Downloads remain playable offline."
        }
        if networkSnapshot.isVPNActive {
            let interfaces = networkSnapshot.activeVPNInterfaces.joined(separator: ", ")
            return interfaces.isEmpty
                ? "A VPN tunnel is active. P2P traffic is routed through the tunnel."
                : "VPN tunnel active on \(interfaces). P2P traffic is routed through the tunnel."
        }
        if networkSnapshot.isCellular && !networkSnapshot.isWiFi {
            return "Connected over cellular. Enable Wi-Fi-only P2P to prevent torrent traffic on cellular data."
        }
        return "No VPN tunnel detected. Connect a VPN before enabling VPN-only P2P Lock."
    }

    // MARK: - Storage & Background Downloads

    private var storageSection: some View {
        let limitGB = min(100, max(5, container.profileManager.settings.streamCacheLimitGB))
        let cacheBytes = container.streamCacheManager.totalCacheBytes()
        let limitBytes = container.profileManager.settings.streamCacheLimitBytes

        return settingsSection("Storage & Background Downloads") {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Label("Stream Cache Limit", systemImage: "internaldrive.fill")
                            .font(VesperFont.headline)
                            .foregroundStyle(VesperTheme.textPrimary)
                        Spacer(minLength: 8)
                        Text("\(limitGB) GB")
                            .font(VesperFont.headline.monospacedDigit())
                            .foregroundStyle(VesperTheme.accent)
                    }

                    Slider(value: cacheLimitBinding, in: 5...100, step: 5)
                        .tint(VesperTheme.accent)

                    HStack {
                        Text("5 GB").font(VesperFont.caption).foregroundStyle(VesperTheme.textTertiary)
                        Spacer()
                        Text("100 GB").font(VesperFont.caption).foregroundStyle(VesperTheme.textTertiary)
                    }

                    Text("Stream Cache retains temporary torrent data to speed up playback and resumption. Oldest entries auto-evict at this cap, and Stream Cache never evicts persistent Downloads.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VesperCard {
                VStack(spacing: 0) {
                    settingsToggleRow(
                        title: "Background Download Keep-Alive",
                        subtitle: "Keeps P2P Downloads alive while Vesper is in the background with an opt-out silent audio session. It yields audio during video playback and shuts off automatically when the queue drains.",
                        icon: "bolt.fill",
                        isOn: settingsBinding(\.backgroundDownloadKeepAlive)
                    )

                    HStack(spacing: 8) {
                        Image(systemName: container.backgroundKeepAlive.isActive ? "bolt.fill" : "bolt")
                            .font(.system(size: 11, weight: .semibold))
                        Text(backgroundKeepAliveStatus)
                            .font(VesperFont.caption)
                        Spacer()
                    }
                    .foregroundStyle(
                        container.backgroundKeepAlive.isActive
                            ? VesperTheme.success
                            : VesperTheme.textTertiary
                    )
                    .padding(.top, 6)

                    hairlineDivider
                        .padding(.top, 12)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stream Cache usage")
                                .font(VesperFont.headline)
                                .foregroundStyle(VesperTheme.textPrimary)
                            Text("\(VesperFormat.bytes(cacheBytes)) of \(VesperFormat.bytes(limitBytes))")
                                .font(VesperFont.caption.monospacedDigit())
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            showClearCacheConfirmation = true
                        } label: {
                            if isClearingCache {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small).tint(VesperTheme.danger)
                                    Text("Clearing…")
                                }
                            } else {
                                Label("Clear Stream Cache", systemImage: "trash")
                            }
                        }
                        .buttonStyle(VesperDestructiveButtonStyle())
                        .disabled(cacheBytes == 0 || isClearingCache)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var backgroundKeepAliveStatus: String {
        let keepAlive = container.backgroundKeepAlive
        if keepAlive.isActive {
            return "Keep-Alive is active right now."
        }
        if !keepAlive.isEnabled {
            return "Keep-Alive is disabled. P2P Downloads pause when Vesper leaves the foreground."
        }
        if keepAlive.isSuspendedForVideoPlayback && keepAlive.hasActiveDownloads {
            return "Suspended while video playback owns the audio session."
        }
        if keepAlive.hasActiveDownloads {
            return "Active Downloads are queued; Keep-Alive will engage when playback ends."
        }
        if keepAlive.lastErrorMessage != nil {
            return keepAlive.lastErrorMessage ?? "Keep-Alive could not start."
        }
        return "Idle — no active Downloads."
    }

    private var cacheLimitBinding: Binding<Double> {
        Binding(
            get: {
                Double(min(100, max(5, container.profileManager.settings.streamCacheLimitGB)))
            },
            set: { newValue in
                let gb = min(100, max(5, Int(newValue.rounded())))
                guard gb != container.profileManager.settings.streamCacheLimitGB else { return }
                var settings = container.profileManager.settings
                settings.streamCacheLimitGB = gb
                Task {
                    try? await container.updateSettings(settings)
                }
            }
        )
    }

    // MARK: - Tracker Sync

    private var trackerSection: some View {
        settingsSection("Tracker Sync (Per Profile)") {
            if let profile = container.profileManager.activeProfile {
                Text("Tracker connections belong to \(profile.name). Last synced: \(profile.lastSyncedAt.map { VesperFormat.shortDate($0) } ?? "Never").")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let syncMessage {
                VesperMessageBanner(
                    tone: .success,
                    message: syncMessage,
                    actionTitle: "Dismiss",
                    action: { self.syncMessage = nil }
                )
            }
            if let syncError {
                VesperMessageBanner(
                    tone: .error,
                    message: syncError,
                    actionTitle: "Dismiss",
                    action: { self.syncError = nil }
                )
            }

            trackerCard(.trakt)
            trackerCard(.simkl)
        }
    }

    private func trackerCard(_ kind: SettingsTrackerKind) -> some View {
        let profile = container.profileManager.activeProfile
        let connected: Bool
        let icon: String
        let title: String
        let subtitle: String
        switch kind {
        case .trakt:
            icon = "tv.fill"
            title = "Trakt"
            connected = !(profile?.traktCredentials?.accessToken.isEmpty ?? true)
            subtitle = "Two-way Watch Progress and watchlist sync with Trakt using device-code sign-in."
        case .simkl:
            icon = "chart.line.uptrend.xyaxis"
            title = "Simkl"
            connected = !(profile?.simklCredentials?.accessToken.isEmpty ?? true)
            subtitle = "Two-way Watch Progress, history, and watchlist sync with Simkl using PIN sign-in."
        }

        return VesperCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    settingIcon(icon)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(title)
                                .font(VesperFont.headline)
                                .foregroundStyle(VesperTheme.textPrimary)
                            if connected {
                                VesperBadge(
                                    text: "Connected",
                                    systemImage: "checkmark.circle.fill",
                                    tint: VesperTheme.success
                                )
                            }
                        }
                        Text(subtitle)
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                }

                HStack(spacing: 10) {
                    if connected {
                        Button {
                            syncNow(kind: kind)
                        } label: {
                            if isSyncing {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small).tint(VesperTheme.accent)
                                    Text("Syncing…")
                                }
                            } else {
                                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
                        .disabled(isSyncing)

                        Button {
                            signOut(kind)
                        } label: {
                            Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                        .buttonStyle(VesperDestructiveButtonStyle())
                        .disabled(isSyncing)
                    } else {
                        Button {
                            switch kind {
                            case .trakt: showTraktSheet = true
                            case .simkl: showSimklSheet = true
                            }
                        } label: {
                            Label(
                                kind == .trakt ? "Connect Trakt" : "Connect Simkl",
                                systemImage: "link"
                            )
                        }
                        .buttonStyle(VesperPrimaryButtonStyle())
                    }

                    Spacer(minLength: 4)

                    if let last = profile?.lastSyncedAt {
                        Text("Synced \(VesperFormat.relativeDate(last))")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textTertiary)
                    }
                }
            }
        }
    }

    // MARK: - Backup & Restore

    private var backupSection: some View {
        settingsSection("Backup & Restore") {
            if let backupMessage {
                VesperMessageBanner(
                    tone: .success,
                    message: backupMessage,
                    actionTitle: "Dismiss",
                    action: { self.backupMessage = nil }
                )
            }
            if let backupError {
                VesperMessageBanner(
                    tone: .error,
                    message: backupError,
                    actionTitle: "Dismiss",
                    action: { self.backupError = nil }
                )
            }

            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Portable JSON Backup", systemImage: "externaldrive.fill")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Export every Profile, Watch Progress record, Library Title, Addon, Plugin, Plugin Repository, Download record, Stream Cache record, and device-wide Setting into one JSON backup file. Import restores the backup in place.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Button {
                            exportBackup()
                        } label: {
                            Label("Export Backup (.json)", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))

                        Button {
                            showImportConfirmation = true
                        } label: {
                            Label("Import Backup (.json)", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var backupFilename: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Vesper-Backup-\(formatter.string(from: Date())).json"
    }

    // MARK: - Shared building blocks

    private func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(VesperFont.section)
                .foregroundStyle(VesperTheme.textPrimary)
            content()
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(VesperTheme.borderSubtle)
            .frame(height: 1)
            .padding(.vertical, 6)
    }

    private func settingIcon(_ systemName: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(VesperTheme.surfaceElevated)
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VesperTheme.accent)
        }
        .frame(width: 34, height: 34)
    }

    private func settingsToggleRow(
        title: String,
        subtitle: String,
        icon: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            settingIcon(icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text(subtitle)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(VesperTheme.accent)
        }
        .padding(.vertical, 4)
    }

    private func languageMenuRow(
        title: String,
        icon: String,
        selection: Binding<String?>,
        options: [(code: String?, name: String)]
    ) -> some View {
        HStack(spacing: 12) {
            settingIcon(icon)
            Text(title)
                .font(VesperFont.headline)
                .foregroundStyle(VesperTheme.textPrimary)
            Spacer(minLength: 8)
            Menu {
                ForEach(options, id: \.name) { option in
                    Button {
                        selection.wrappedValue = option.code
                    } label: {
                        if selection.wrappedValue == option.code {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(languageLabel(for: selection.wrappedValue))
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(VesperTheme.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(VesperTheme.surfaceElevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                )
            }
        }
        .padding(.vertical, 4)
    }

    private func languageLabel(for code: String?) -> String {
        guard let code else { return "System Default" }
        if code == SubtitleTrackMatcher.offPreference { return "Off" }
        return languageOptions.first(where: { $0.code == code })?.name ?? code
    }

    // MARK: - Bindings

    private func settingsBinding<Value>(
        _ keyPath: WritableKeyPath<AppSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { container.profileManager.settings[keyPath: keyPath] },
            set: { newValue in
                var settings = container.profileManager.settings
                settings[keyPath: keyPath] = newValue
                Task {
                    try? await container.updateSettings(settings)
                }
            }
        )
    }

    private func prefBinding<Value>(
        _ keyPath: WritableKeyPath<PlaybackPreferences, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                let preferences = container.profileManager.activeProfile?.playbackPreferences
                    ?? PlaybackPreferences()
                return preferences[keyPath: keyPath]
            },
            set: { newValue in
                Task {
                    try? await container.updatePlaybackPreferences { preferences in
                        preferences[keyPath: keyPath] = newValue
                    }
                }
            }
        )
    }

    // MARK: - TMDB validation

    @MainActor
    private func handleTMDBKeyChange(_ input: String) async {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        try? await Task.sleep(nanoseconds: 550_000_000)
        guard !Task.isCancelled else { return }

        let saved = container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != saved {
            do {
                try await container.updateSettings { $0.tmdbAPIKey = trimmed }
            } catch {
                tmdbValidation = .invalid(error.localizedDescription)
                return
            }
        }

        guard !trimmed.isEmpty else {
            tmdbValidation = .empty
            return
        }
        tmdbValidation = .checking
        let result = await container.validateTMDBKey(trimmed)
        guard !Task.isCancelled else { return }
        tmdbValidation = result
    }

    // MARK: - Actions

    private func clearStreamCache() {
        isClearingCache = true
        Task {
            await container.clearStreamCache()
            isClearingCache = false
        }
    }

    private func syncNow(kind: SettingsTrackerKind) {
        guard !isSyncing else { return }
        isSyncing = true
        syncMessage = nil
        syncError = nil
        Task {
            defer { isSyncing = false }
            do {
                let summary = try await container.syncCoordinator.syncActiveProfile(
                    using: container.profileManager
                )
                if !summary.errors.isEmpty {
                    syncError = summary.errors.joined(separator: "\n")
                } else if summary.syncedTrakt || summary.syncedSimkl {
                    syncMessage = "Sync complete · merged \(summary.mergedWatchProgressCount) Watch Progress and \(summary.mergedLibraryCount) Library Titles."
                } else {
                    syncMessage = "Connect Trakt or Simkl to sync this Profile."
                }
            } catch {
                syncError = error.localizedDescription
            }
        }
    }

    private func signOut(_ kind: SettingsTrackerKind) {
        guard var profile = container.profileManager.activeProfile else { return }
        switch kind {
        case .trakt:
            profile.traktCredentials = nil
        case .simkl:
            profile.simklCredentials = nil
        }
        syncMessage = nil
        syncError = nil
        Task {
            do {
                try await container.profileManager.updateProfile(profile)
                syncMessage = "Signed out of \(kind == .trakt ? "Trakt" : "Simkl") for \(profile.name)."
            } catch {
                syncError = error.localizedDescription
            }
        }
    }

    private func saveTMDBBaseURL() {
        let trimmed = tmdbBaseURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? AppSettings.defaultTMDBBaseURL : trimmed
        tmdbBaseURLInput = resolved
        Task {
            try? await container.updateSettings { $0.tmdbBaseURL = resolved }
            let key = container.profileManager.settings.tmdbAPIKey
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                tmdbValidation = .empty
                return
            }
            tmdbValidation = .checking
            let result = await container.validateTMDBKey(key)
            tmdbValidation = result
        }
    }

    private func exportBackup() {
        backupError = nil
        backupMessage = nil
        Task { @MainActor in
            do {
                let data = try await container.exportBackup()
                backupDocument = BackupDocument(data: data)
                isExporting = true
            } catch {
                backupError = error.localizedDescription
            }
        }
    }

    private func handleImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                backupError = error.localizedDescription
            }
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { @MainActor in
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    let data = try Data(contentsOf: url)
                    try await container.importBackup(data)
                    tmdbKeyInput = container.profileManager.settings.tmdbAPIKey
                    tmdbBaseURLInput = container.profileManager.settings.tmdbBaseURL
                    didLoadTMDBKey = true
                    backupError = nil
                    backupMessage = "Backup restored. Profiles, Library, Watch Progress, Sources, and Settings were replaced."
                } catch {
                    backupError = error.localizedDescription
                }
            }
        }
    }
}
