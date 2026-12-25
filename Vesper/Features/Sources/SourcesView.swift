import SwiftUI

/// Every place Vesper looks for things to watch, each with one switch.
struct SourcesView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var flow = AddSourceFlow()
    @State private var silentAddons: Set<String> = []
    @State private var checking: Set<String> = []
    @State private var pendingRemoval: SourceRemoval?

    private var addons: [Addon] {
        container.profileManager.addons.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var plugins: [Plugin] {
        container.profileManager.plugins.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Repositories that brought nothing would otherwise be impossible to remove.
    private var emptyRepositories: [PluginRepository] {
        let used = Set(plugins.compactMap(\.repositoryID))
        return container.profileManager.pluginRepositories.filter { !used.contains($0.id) }
    }

    var body: some View {
        VesperPage(onBack: { router.goBack() }) { layout, _ in
            VStack(alignment: .leading, spacing: 0) {
                header(layout)
                section("Comes with Vesper", topSpacing: 36) {
                    SourceRow(
                        name: "Blender Studio",
                        gives: SourceCopy.blenderStudioGives,
                        layout: layout,
                        showsDivider: false
                    ) {
                        VesperSwitch(
                            isOn: blenderStudioBinding,
                            accessibilityLabel: "Blender Studio"
                        )
                    }
                }
                if !addons.isEmpty {
                    section("Addons", topSpacing: 44) {
                        ForEach(Array(addons.enumerated()), id: \.element.id) { index, addon in
                            addonRow(addon, layout: layout, showsDivider: index > 0)
                        }
                    }
                }
                if !plugins.isEmpty || !emptyRepositories.isEmpty {
                    section("Plugins", topSpacing: addons.isEmpty ? 36 : 44) {
                        ForEach(Array(plugins.enumerated()), id: \.element.id) { index, plugin in
                            pluginRow(plugin, layout: layout, showsDivider: index > 0)
                        }
                        ForEach(emptyRepositories) { repository in
                            SourceRow(
                                name: repository.name, gives: "No plugins in it", layout: layout,
                                showsDivider: !plugins.isEmpty || repository.id != emptyRepositories.first?.id
                            ) { EmptyView() }
                                .contextMenu { repositoryActions(repository) }
                        }
                    }
                }
            }
            .padding(.horizontal, margin(layout))
        }
        .addSourceSteps(flow)
        .vesperModal(isPresented: pendingRemoval != nil, onDismiss: { pendingRemoval = nil }) {
            if let removal = pendingRemoval { dialog(removal) }
        }
        .task(id: container.profileManager.addons.map(\.id)) { await checkAll() }
    }

    private func margin(_ layout: VesperLayoutClass) -> CGFloat {
        switch layout {
        case .landscape: return VesperLayout.landscapeMargin
        case .portrait: return VesperLayout.portraitMargin
        case .compact: return VesperLayout.compactMargin
        }
    }

    // MARK: - Header

    private func header(_ layout: VesperLayoutClass) -> some View {
        let words = VStack(alignment: .leading, spacing: 8) {
            Text("Sources")
                .font(.system(size: 44, weight: .heavy))
                .tracking(-1.32)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text("Where Vesper looks for things to watch. Hold one to remove it.")
                .font(.system(size: 17))
                .lineSpacing(5)
                .foregroundStyle(VesperTheme.onDarkBody)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: layout == .landscape ? nil : 330, alignment: .leading)
        }
        let button = VesperPrimaryPillButton(title: "Add a source", systemImage: "plus") { flow.open(.choose) }
        return Group {
            if layout == .compact {
                VStack(alignment: .leading, spacing: 22) { words; button }
            } else {
                HStack(alignment: .bottom, spacing: 24) { words; Spacer(minLength: 12); button }
            }
        }
    }

    private var blenderStudioBinding: Binding<Bool> {
        Binding(
            get: { container.profileManager.settings.blenderStudioEnabled },
            set: { isOn in
                Task {
                    try? await container.updateSettings { $0.blenderStudioEnabled = isOn }
                }
            }
        )
    }

    private func section<Rows: View>(
        _ title: String,
        topSpacing: CGFloat,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(VesperFont.sectionTitle)
                .tracking(-0.33)
                .foregroundStyle(.white)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
        .padding(.top, topSpacing)
    }

    // MARK: - Rows

    private func addonRow(_ addon: Addon, layout: VesperLayoutClass, showsDivider: Bool) -> some View {
        SourceRow(
            name: addon.name,
            gives: SourceCopy.gives(addon),
            isSilent: addon.isEnabled && silentAddons.contains(addon.id),
            isChecking: checking.contains(addon.id),
            layout: layout,
            showsDivider: showsDivider,
            onRetry: { Task { await check([addon]) } }
        ) {
            VesperSwitch(isOn: container.enabledBinding(addon), accessibilityLabel: addon.name)
        }
        .contextMenu {
            Button("Remove", systemImage: "trash", role: .destructive) { pendingRemoval = .addon(addon) }
        }
        .accessibilityAction(named: "Remove") { pendingRemoval = .addon(addon) }
    }

    private func pluginRow(_ plugin: Plugin, layout: VesperLayoutClass, showsDivider: Bool) -> some View {
        let repositories = container.profileManager.pluginRepositories
        return SourceRow(
            name: plugin.name,
            gives: SourceCopy.gives(plugin, repositories: repositories),
            layout: layout,
            showsDivider: showsDivider
        ) {
            VesperSwitch(isOn: container.enabledBinding(plugin), accessibilityLabel: plugin.name)
        }
        .contextMenu {
            Button("Remove", systemImage: "trash", role: .destructive) { pendingRemoval = .plugin(plugin) }
            if let repository = repositories.first(where: { $0.id == plugin.repositoryID }) {
                Divider()
                repositoryActions(repository)
            }
        }
        .accessibilityAction(named: "Remove") { pendingRemoval = .plugin(plugin) }
    }

    @ViewBuilder
    private func repositoryActions(_ repository: PluginRepository) -> some View {
        Button("Update everything from “\(repository.name)”", systemImage: "arrow.clockwise") {
            Task { _ = try? await container.syncPluginRepository(repository) }
        }
        Button("Remove everything from “\(repository.name)”", systemImage: "trash", role: .destructive) {
            pendingRemoval = .repository(repository)
        }
    }

    // MARK: - Removing

    private func dialog(_ removal: SourceRemoval) -> some View {
        VesperConfirmationDialog(
            title: "Remove \(removal.name)?",
            message: removal.message,
            destructiveTitle: "Remove",
            safeTitle: "Keep",
            onDestructive: {
                pendingRemoval = nil
                Task { await remove(removal) }
            },
            onSafe: { pendingRemoval = nil }
        )
    }

    private func remove(_ removal: SourceRemoval) async {
        switch removal {
        case .addon(let addon):
            try? await container.profileManager.removeAddon(id: addon.id)
        case .plugin(let plugin):
            try? await container.profileManager.removePlugin(id: plugin.id)
            try? FileManager.default.removeItem(at: container.pluginRepositoryManager.cachedScriptURL(for: plugin.id))
        case .repository(let repository):
            await container.removePluginRepository(repository)
        }
    }

    // MARK: - Is it answering?

    private func checkAll() async {
        await check(addons.filter(\.isEnabled))
    }

    private func check(_ addons: [Addon]) async {
        let client = container.stremioClient
        checking.formUnion(addons.map(\.id))
        await withTaskGroup(of: (String, Bool).self) { group in
            for addon in addons {
                group.addTask { (addon.id, (try? await client.fetchManifest(from: addon.manifestURL)) != nil) }
            }
            for await (id, answers) in group {
                checking.remove(id)
                guard !Task.isCancelled else { continue }
                if answers { silentAddons.remove(id) } else { silentAddons.insert(id) }
            }
        }
    }
}

enum SourceRemoval {
    case addon(Addon)
    case plugin(Plugin)
    case repository(PluginRepository)

    var name: String {
        switch self {
        case .addon(let addon): return addon.name
        case .plugin(let plugin): return plugin.name
        case .repository(let repository): return repository.name
        }
    }

    var message: String {
        switch self {
        case .addon: return "What it brings won’t show up any more. You can add it again with its link."
        case .plugin: return "Its streams won’t show up any more. Updating its repository brings it back."
        case .repository: return "All of its plugins go too. You can add it again with its link."
        }
    }
}

private struct SourceRow<Trailing: View>: View {
    let name: String
    let gives: String
    var isSilent = false
    var isChecking = false
    let layout: VesperLayoutClass
    let showsDivider: Bool
    var onRetry: () -> Void = {}
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 20) {
            if layout == .compact {
                VStack(alignment: .leading, spacing: 3) { nameText; givesText }
            } else {
                nameText.frame(width: layout == .landscape ? 250 : 206, alignment: .leading)
                givesText
            }
            Spacer(minLength: 0)
            if isSilent {
                if layout != .compact {
                    Text("Not answering")
                        .font(VesperFont.listSub)
                        .foregroundStyle(Color(red: 1, green: 180 / 255, blue: 168 / 255))
                        .fixedSize()
                }
                Button(action: onRetry) {
                    Text("Try again")
                        .font(VesperFont.quietButton)
                        .opacity(isChecking ? 0 : 1)
                        .overlay { if isChecking { ProgressView().controlSize(.small).tint(.white) } }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Capsule(style: .continuous).fill(VesperTheme.secondaryFill))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(isChecking)
                .accessibilityLabel("Not answering. Try again")
            }
            trailing
        }
        .padding(.vertical, 10)
        .frame(minHeight: 74)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if showsDivider { Rectangle().fill(VesperTheme.divider).frame(height: 1) }
        }
    }

    private var nameText: some View {
        Text(name)
            .font(VesperFont.listTitle)
            .foregroundStyle(.white)
            .lineLimit(2)
    }

    private var givesText: some View {
        Text(gives)
            .font(.system(size: 16))
            .foregroundStyle(VesperTheme.textSecondary)
            .lineLimit(2)
    }
}

extension AppContainer {
    func enabledBinding(_ addon: Addon) -> Binding<Bool> {
        Binding(
            get: { self.profileManager.addons.first { $0.id == addon.id }?.isEnabled ?? addon.isEnabled },
            set: { isOn in
                var updated = self.profileManager.addons.first { $0.id == addon.id } ?? addon
                updated.isEnabled = isOn
                updated.updatedAt = Date()
                Task { try? await self.profileManager.upsertAddon(updated) }
            }
        )
    }

    func enabledBinding(_ plugin: Plugin) -> Binding<Bool> {
        Binding(
            get: { self.profileManager.plugins.first { $0.id == plugin.id }?.isEnabled ?? plugin.isEnabled },
            set: { isOn in
                var updated = self.profileManager.plugins.first { $0.id == plugin.id } ?? plugin
                updated.isEnabled = isOn
                updated.updatedAt = Date()
                Task { try? await self.profileManager.upsertPlugin(updated) }
            }
        )
    }
}
