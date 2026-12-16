import SwiftUI

private enum SourcesTab: String, CaseIterable, Identifiable {
    case addons
    case plugins

    var id: String { rawValue }

    var title: String {
        switch self {
        case .addons: return "Stremio Addons"
        case .plugins: return "Plugin Repositories"
        }
    }
}

struct SourcesView: View {
    @Environment(AppContainer.self) private var container

    @State private var selectedTab: SourcesTab = .addons
    @State private var addonURL = ""
    @State private var repositoryURL = ""
    @State private var isInstallingAddon = false
    @State private var isAddingRepository = false
    @State private var syncingRepositoryID: String?
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var pendingAddonDeletion: Addon?
    @State private var pendingRepositoryDeletion: PluginRepository?
    @State private var showImportSheet = false

    private var addons: [Addon] {
        container.profileManager.addons.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var repositories: [PluginRepository] {
        container.profileManager.pluginRepositories.sorted { $0.addedAt > $1.addedAt }
    }

    private var plugins: [Plugin] {
        container.profileManager.plugins.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("One-Tap Import")
                            .font(VesperFont.headline)
                            .foregroundStyle(VesperTheme.textPrimary)
                        Text("Import Addons and Plugin Repositories from a Nuvio backup, Stremio account, or pasted URLs.")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())
                }

                Picker("Source type", selection: $selectedTab) {
                    ForEach(SourcesTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                .tint(VesperTheme.accent)

                if let errorMessage {
                    VesperMessageBanner(
                        tone: .error,
                        message: errorMessage,
                        actionTitle: "Dismiss",
                        action: { self.errorMessage = nil }
                    )
                }
                if let successMessage {
                    VesperMessageBanner(
                        tone: .success,
                        message: successMessage,
                        actionTitle: "Dismiss",
                        action: { self.successMessage = nil }
                    )
                }

                switch selectedTab {
                case .addons:
                    addonsContent
                case .plugins:
                    pluginsContent
                }
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Remove Addon?",
            isPresented: Binding(
                get: { pendingAddonDeletion != nil },
                set: { if !$0 { pendingAddonDeletion = nil } }
            ),
            presenting: pendingAddonDeletion
        ) { addon in
            Button("Remove \(addon.name)", role: .destructive) {
                removeAddon(addon)
            }
            Button("Cancel", role: .cancel) {}
        } message: { addon in
            Text("Removing \(addon.name) stops its Catalogs, Streams, and subtitles on this iPad.")
        }
        .confirmationDialog(
            "Remove Plugin Repository?",
            isPresented: Binding(
                get: { pendingRepositoryDeletion != nil },
                set: { if !$0 { pendingRepositoryDeletion = nil } }
            ),
            presenting: pendingRepositoryDeletion
        ) { repository in
            Button("Remove \(repository.name)", role: .destructive) {
                removeRepository(repository)
            }
            Button("Cancel", role: .cancel) {}
        } message: { repository in
            Text("Removing this Plugin Repository also removes its installed Plugins from this iPad.")
        }
        .sheet(isPresented: $showImportSheet) {
            ImportSourcesSheet()
        }
    }

    // MARK: - Stremio Addons

    private var addonsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Install Stremio Addon")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Enter a Stremio Addon manifest URL. Vesper reads its Catalogs, metadata, Streams, and subtitles directly from the Addon.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        urlField(
                            placeholder: "https://addon.example.com/manifest.json",
                            text: $addonURL
                        )
                        Button {
                            installAddon()
                        } label: {
                            if isInstallingAddon {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small).tint(VesperTheme.accentForeground)
                                    Text("Installing…")
                                }
                            } else {
                                Label("Install", systemImage: "plus")
                            }
                        }
                        .buttonStyle(VesperPrimaryButtonStyle())
                        .disabled(trimmedAddonURL.isEmpty || isInstallingAddon)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("Installed Addons")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                Spacer()
                Text("\(addons.count) \(addons.count == 1 ? "Addon" : "Addons")")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }

            if addons.isEmpty {
                VesperEmptyState(
                    systemImage: "square.stack.3d.up",
                    title: "No Addons installed",
                    message: "Install a Stremio Addon manifest URL above to unlock Catalogs, metadata, Streams, and subtitles. Common Addons provide community Catalogs and Stream sources."
                )
                .background(
                    RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                        .fill(VesperTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(addons) { addon in
                        addonRow(addon)
                    }
                }
            }
        }
    }

    private func addonRow(_ addon: Addon) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VesperTheme.surfaceElevated)
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(VesperTheme.accent)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(addon.name)
                            .font(VesperFont.headline)
                            .foregroundStyle(VesperTheme.textPrimary)
                            .lineLimit(1)
                        VesperBadge(text: "v\(addon.version)")
                        Spacer(minLength: 4)
                        Toggle("", isOn: addonEnabledBinding(addon))
                            .labelsHidden()
                            .tint(VesperTheme.accent)
                            .accessibilityLabel("Enable \(addon.name)")
                    }

                    if let description = addon.description, !description.isEmpty {
                        Text(description)
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    VesperBadge(
                        text: "\(addon.catalogs.count) \(addon.catalogs.count == 1 ? "Catalog" : "Catalogs")",
                        systemImage: "square.grid.2x2",
                        tint: addon.catalogs.isEmpty ? VesperTheme.textTertiary : VesperTheme.info
                    )
                    ForEach(addon.resources.prefix(6), id: \.self) { resource in
                        VesperBadge(text: resource)
                    }
                    ForEach(addon.types.prefix(3), id: \.self) { type in
                        VesperBadge(text: type, tint: VesperTheme.textTertiary)
                    }
                }
            }

            HStack(spacing: 10) {
                Text(addon.manifestURL.absoluteString)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button {
                    pendingAddonDeletion = addon
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(VesperDestructiveButtonStyle())
            }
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
        .opacity(addon.isEnabled ? 1 : 0.72)
    }

    // MARK: - Plugin Repositories & Plugins

    private var pluginsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Add Plugin Repository")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Enter a Nuvio Plugin Repository manifest URL. Vesper downloads and caches its JS Plugins locally and runs them on-device inside an isolated JavaScriptCore sandbox.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        urlField(
                            placeholder: "https://plugins.example.com/manifest.json",
                            text: $repositoryURL
                        )
                        Button {
                            addRepository()
                        } label: {
                            if isAddingRepository {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small).tint(VesperTheme.accentForeground)
                                    Text("Adding…")
                                }
                            } else {
                                Label("Add Repository", systemImage: "plus")
                            }
                        }
                        .buttonStyle(VesperPrimaryButtonStyle())
                        .disabled(trimmedRepositoryURL.isEmpty || isAddingRepository)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("Plugin Repositories")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                Spacer()
                Text("\(repositories.count) \(repositories.count == 1 ? "Repository" : "Repositories")")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }

            if repositories.isEmpty {
                VesperEmptyState(
                    systemImage: "shippingbox",
                    title: "No Plugin Repositories",
                    message: "Add a Nuvio Plugin Repository manifest URL above to install JS Plugins that discover Streams on-device."
                )
                .background(
                    RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                        .fill(VesperTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(repositories) { repository in
                        repositoryRow(repository)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("Installed Plugins")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                Spacer()
                Text("\(plugins.count) \(plugins.count == 1 ? "Plugin" : "Plugins")")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }

            if plugins.isEmpty {
                Text("Plugins appear here after you refresh a Plugin Repository.")
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .padding(.vertical, 4)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(plugins) { plugin in
                        pluginRow(plugin)
                    }
                }
            }
        }
    }

    private func repositoryRow(_ repository: PluginRepository) -> some View {
        let pluginCount = plugins.filter { $0.repositoryID == repository.id }.count
        let isSyncing = syncingRepositoryID == repository.id

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VesperTheme.surfaceElevated)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(VesperTheme.info)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text(repository.name)
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    Text(repository.manifestURL.absoluteString)
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                VesperBadge(
                    text: "\(pluginCount) \(pluginCount == 1 ? "Plugin" : "Plugins")",
                    tint: VesperTheme.info
                )
            }

            HStack(spacing: 8) {
                Text(
                    repository.lastRefreshedAt.map { "Refreshed \(VesperFormat.relativeDate($0))" }
                        ?? "Not refreshed yet"
                )
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)

                Spacer(minLength: 6)

                Button {
                    refreshRepository(repository)
                } label: {
                    if isSyncing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).tint(VesperTheme.textPrimary)
                            Text("Refreshing…")
                        }
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(VesperSecondaryButtonStyle())
                .disabled(syncingRepositoryID != nil)

                Button {
                    pendingRepositoryDeletion = repository
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(VesperDestructiveButtonStyle())
                .disabled(isSyncing)
            }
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

    private func pluginRow(_ plugin: Plugin) -> some View {
        let repositoryName = repositories.first(where: { $0.id == plugin.repositoryID })?.name
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VesperTheme.surfaceElevated)
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VesperTheme.accent)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(plugin.name)
                            .font(VesperFont.headline)
                            .foregroundStyle(VesperTheme.textPrimary)
                            .lineLimit(1)
                        VesperBadge(text: "v\(plugin.version)")
                        Spacer(minLength: 4)
                        Toggle("", isOn: pluginEnabledBinding(plugin))
                            .labelsHidden()
                            .tint(VesperTheme.accent)
                            .accessibilityLabel("Enable \(plugin.name)")
                    }

                    if let description = plugin.description, !description.isEmpty {
                        Text(description)
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 6) {
                        if let author = plugin.author, !author.isEmpty {
                            Text(author)
                            Text("·")
                        }
                        if let repositoryName {
                            Text(repositoryName)
                        } else {
                            Text("Local Plugin")
                        }
                    }
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
                    .lineLimit(1)
                }

                Button {
                    removePlugin(plugin)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(VesperIconButtonStyle(tint: VesperTheme.danger))
                .accessibilityLabel("Delete \(plugin.name)")
            }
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
        .opacity(plugin.isEnabled ? 1 : 0.72)
    }

    // MARK: - Helpers

    private var trimmedAddonURL: String {
        addonURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRepositoryURL: String {
        repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func urlField(placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(VesperFont.body)
            .foregroundStyle(VesperTheme.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(VesperTheme.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
    }

    private func addonEnabledBinding(_ addon: Addon) -> Binding<Bool> {
        Binding(
            get: { addon.isEnabled },
            set: { newValue in
                var updated = addon
                updated.isEnabled = newValue
                updated.updatedAt = Date()
                Task {
                    try? await container.profileManager.upsertAddon(updated)
                }
            }
        )
    }

    private func pluginEnabledBinding(_ plugin: Plugin) -> Binding<Bool> {
        Binding(
            get: { plugin.isEnabled },
            set: { newValue in
                var updated = plugin
                updated.isEnabled = newValue
                updated.updatedAt = Date()
                Task {
                    try? await container.profileManager.upsertPlugin(updated)
                }
            }
        )
    }

    // MARK: - Actions

    private func installAddon() {
        let raw = trimmedAddonURL
        guard !raw.isEmpty, !isInstallingAddon else { return }
        isInstallingAddon = true
        errorMessage = nil
        successMessage = nil
        Task {
            do {
                let addon = try await container.installAddon(from: raw)
                addonURL = ""
                successMessage = "Installed Addon: \(addon.name)"
            } catch {
                errorMessage = error.localizedDescription
            }
            isInstallingAddon = false
        }
    }

    private func removeAddon(_ addon: Addon) {
        pendingAddonDeletion = nil
        errorMessage = nil
        Task {
            do {
                try await container.profileManager.removeAddon(id: addon.id)
                successMessage = "Removed Addon: \(addon.name)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func addRepository() {
        let raw = trimmedRepositoryURL
        guard !raw.isEmpty, !isAddingRepository else { return }
        isAddingRepository = true
        errorMessage = nil
        successMessage = nil
        Task {
            do {
                let repository = try await container.addPluginRepository(from: raw)
                repositoryURL = ""
                let count = container.profileManager.plugins
                    .filter { $0.repositoryID == repository.id }
                    .count
                successMessage = "Added Plugin Repository: \(repository.name) (\(count) \(count == 1 ? "Plugin" : "Plugins"))"
            } catch {
                errorMessage = error.localizedDescription
            }
            isAddingRepository = false
        }
    }

    private func refreshRepository(_ repository: PluginRepository) {
        guard syncingRepositoryID == nil else { return }
        syncingRepositoryID = repository.id
        errorMessage = nil
        successMessage = nil
        Task {
            do {
                let synced = try await container.syncPluginRepository(repository)
                successMessage = "Refreshed \(repository.name): \(synced.count) \(synced.count == 1 ? "Plugin" : "Plugins")"
            } catch {
                errorMessage = error.localizedDescription
            }
            syncingRepositoryID = nil
        }
    }

    private func removeRepository(_ repository: PluginRepository) {
        pendingRepositoryDeletion = nil
        errorMessage = nil
        Task {
            await container.removePluginRepository(repository)
            successMessage = "Removed Plugin Repository: \(repository.name)"
        }
    }

    private func removePlugin(_ plugin: Plugin) {
        errorMessage = nil
        Task {
            do {
                try await container.profileManager.removePlugin(id: plugin.id)
                try? FileManager.default.removeItem(
                    at: container.pluginRepositoryManager.cachedScriptURL(for: plugin.id)
                )
                successMessage = "Removed Plugin: \(plugin.name)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
