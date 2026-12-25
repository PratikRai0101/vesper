import SwiftUI
import UniformTypeIdentifiers

/// Adding sources, one step at a time. The Sources page and first launch
/// share it.
@MainActor
@Observable
final class AddSourceFlow {
    enum Step: Equatable { case choose, stremio, paste, done }

    var step: Step?
    var isChoosingFile = false
    var isWorking = false
    var problem: String?
    var result = SourceImportResult()
    var retrying: Set<String> = []

    @ObservationIgnored private let importer = SourceImporter()

    @inline(never) // see BackgroundDownloadKeepAlive.init for why
    init() {}

    func open(_ step: Step) {
        problem = nil
        self.step = step
    }

    func close() {
        guard !isWorking else { return }
        step = nil
        problem = nil
    }

    // MARK: - Nuvio backup

    func chooseNuvioFile() {
        problem = nil
        isChoosingFile = true
    }

    func nuvioFileChosen(_ choice: Result<URL, Error>, container: AppContainer) {
        let data: Data
        do {
            let url = try choice.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            data = try Data(contentsOf: url)
        } catch {
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            show(problem: "That file couldn’t be opened.")
            return
        }
        // A key already in use stays; an empty one is filled from the backup.
        let wantsKey = container.profileManager.settings.tmdbAPIKey.isEmpty
        run {
            let found = try await self.importer.importNuvioBackup(data: data, importTMDBKey: wantsKey, into: container)
            if found.isEmpty {
                self.show(problem: "There are no addons or plugins in that file.")
            } else {
                self.finish(found)
            }
        } onError: { _ in
            self.show(problem: "That file isn’t a Nuvio backup.")
        }
    }

    // MARK: - Stremio

    func copyFromStremio(email: String, password: String, container: AppContainer) {
        run {
            let found = try await self.importer.importStremioAccount(email: email, password: password, into: container)
            self.finish(found)
        } onError: { error in
            if case SourceImporterError.stremioError = error {
                self.problem = "Stremio didn’t accept that email and password."
            } else {
                self.problem = "Stremio isn’t answering right now."
            }
        }
    }

    // MARK: - Pasted links

    func add(links: [String], container: AppContainer) {
        run {
            self.finish(await self.importer.importBulkPaste(links.joined(separator: "\n"), into: container))
        } onError: { _ in }
    }

    /// Asks a source that didn't answer once more, and updates its row.
    func retry(_ item: ImportItemResult, container: AppContainer) {
        guard let link = item.urlString, retrying.insert(item.id).inserted else { return }
        Task {
            defer { retrying.remove(item.id) }
            let again = await importer.importBulkPaste(link, into: container)
            guard let fresh = again.items.first,
                  let index = result.items.firstIndex(where: { $0.id == item.id }) else { return }
            result.items[index] = fresh
        }
    }

    // MARK: - Helpers

    private func finish(_ found: SourceImportResult) {
        result = found
        problem = nil
        step = .done
    }

    private func show(problem text: String) {
        problem = text
        if step == nil { step = .choose }
    }

    private func run(_ work: @escaping () async throws -> Void, onError: @escaping (Error) -> Void) {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do { try await work() } catch { onError(error) }
        }
    }
}

extension View {
    /// Shows the flow's current step over this page.
    func addSourceSteps(_ flow: AddSourceFlow) -> some View {
        modifier(AddSourceSteps(flow: flow))
    }
}

private struct AddSourceSteps: ViewModifier {
    @Environment(AppContainer.self) private var container
    @Bindable var flow: AddSourceFlow

    func body(content: Content) -> some View {
        content
            .vesperModal(isPresented: flow.step != nil, onDismiss: dismissByTouch) {
                switch flow.step {
                case .choose: ChooseSourceCard(flow: flow)
                case .stremio: StremioSignInCard(flow: flow)
                case .paste: PasteLinksCard(flow: flow)
                case .done: SourcesAddedCard(flow: flow)
                case nil: EmptyView()
                }
            }
            .fileImporter(
                isPresented: $flow.isChoosingFile,
                allowedContentTypes: [.json, .plainText, .data]
            ) { flow.nuvioFileChosen($0, container: container) }
    }

    /// Typed text shouldn't vanish because of a stray touch beside the card.
    private func dismissByTouch() {
        if flow.step == .choose || flow.step == .done { flow.close() }
    }
}

// MARK: - The three ways

struct ChooseSourceCard: View {
    let flow: AddSourceFlow

    var body: some View {
        VesperSheetCard(title: "Add a source", maxWidth: 980, onClose: flow.close) {
            VStack(alignment: .leading, spacing: 0) {
                SourceWays(flow: flow)
                if let problem = flow.problem {
                    Text(problem)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(VesperTheme.destructiveText)
                        .padding(.top, 20)
                }
                Text("Only add sources you trust. Blender Studio’s free films are already in.")
                    .font(VesperFont.listSub)
                    .foregroundStyle(VesperTheme.onDarkBody)
                    .padding(.top, 26)
            }
        }
    }
}

/// From Nuvio, From Stremio and Paste links, side by side or stacked.
struct SourceWays: View {
    let flow: AddSourceFlow
    var spacing: CGFloat = 16

    private struct Way: Identifiable {
        let id: String
        let icon: String
        let text: String
        let action: String
        let run: () -> Void
    }

    private var ways: [Way] {
        [
            Way(id: "From Nuvio", icon: "doc",
                text: "Open a Nuvio backup. Its addons and plugins come with it.",
                action: "Choose the file") { flow.chooseNuvioFile() },
            Way(id: "From Stremio", icon: "person",
                text: "Sign in once to copy your addons. Your password isn’t kept.",
                action: "Sign in") { flow.open(.stremio) },
            Way(id: "Paste links", icon: "link",
                text: "One or many. Vesper works out what each one is.",
                action: "Paste") { flow.open(.paste) }
        ]
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) {
                ForEach(ways) { way in
                    button(way) { tall(way) }.frame(minWidth: 230, idealWidth: 230, maxWidth: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 14) {
                ForEach(ways) { way in
                    button(way) { wide(way) }
                }
            }
        }
        .disabled(flow.isWorking)
    }

    private func button<Label: View>(_ way: Way, @ViewBuilder label: () -> Label) -> some View {
        Button(action: way.run) {
            label()
                .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.white.opacity(0.08)))
                .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(way.id). \(way.text)")
        }
        .buttonStyle(.plain)
        .accessibilityHint(way.action)
    }

    private func tall(_ way: Way) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            icon(way)
            title(way).padding(.top, 24)
            text(way).padding(.top, 8)
            Spacer(minLength: 20)
            action(way)
        }
        .padding(26)
        .frame(maxWidth: .infinity, minHeight: 290, maxHeight: .infinity, alignment: .topLeading)
    }

    private func wide(_ way: Way) -> some View {
        HStack(spacing: 22) {
            icon(way)
            VStack(alignment: .leading, spacing: 4) {
                title(way)
                text(way)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action(way)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(minHeight: 124)
    }

    private func icon(_ way: Way) -> some View {
        Image(systemName: way.icon)
            .font(.system(size: 23, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 60, height: 60)
            .background(Circle().fill(Color.white.opacity(0.14)))
    }

    private func title(_ way: Way) -> some View {
        Text(way.id).font(.system(size: 22, weight: .bold)).tracking(-0.33).foregroundStyle(.white)
    }

    private func text(_ way: Way) -> some View {
        Text(way.text)
            .font(.system(size: 16))
            .lineSpacing(4)
            .foregroundStyle(VesperTheme.onDarkBody)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func action(_ way: Way) -> some View {
        if flow.isWorking && way.id == "From Nuvio" {
            ProgressView().tint(VesperTheme.accent)
        } else {
            Text(way.action)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(VesperTheme.accent)
                .fixedSize()
        }
    }
}

// MARK: - Stremio

struct StremioSignInCard: View {
    @Environment(AppContainer.self) private var container
    let flow: AddSourceFlow

    @State private var email = ""
    @State private var password = ""

    var body: some View {
        VesperSheetCard(title: "Sign in to Stremio", subtitle: "Copies your addons across, once.", onClose: flow.close) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 18) {
                    VesperTextField(
                        label: "Email",
                        placeholder: "you@example.com",
                        text: $email,
                        keyboardType: .emailAddress,
                        isInvalid: flow.problem != nil
                    )
                    .textContentType(.username)
                    VesperTextField(
                        label: "Password",
                        placeholder: "Your Stremio password",
                        text: $password,
                        isSecure: true,
                        isInvalid: flow.problem != nil
                    )
                    .textContentType(.password)
                    .onSubmit(copy)
                }
                if let problem = flow.problem {
                    Text(problem)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(VesperTheme.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 16)
                }
                VesperWideButton(
                    title: flow.problem == nil ? "Copy my addons" : "Try again",
                    isBusy: flow.isWorking,
                    action: copy
                )
                .disabled(email.isEmpty || password.isEmpty)
                .padding(.top, 26)
                Text("This goes only to Stremio. Vesper keeps neither.")
                    .font(VesperFont.listSub)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 18)
            }
        }
    }

    private func copy() {
        guard !email.isEmpty, !password.isEmpty else { return }
        flow.copyFromStremio(email: email, password: password, container: container)
    }
}

// MARK: - Pasted links

struct SourcePreview: Identifiable, Equatable {
    enum State: Equatable { case checking, ready, alreadyThere, notASource, silent }

    let id: String
    var name: String
    var detail: String
    var state: State

    init(link: String) {
        id = link
        name = SourceCopy.shortAddress(link)
        detail = "Looking…"
        state = .checking
    }
}

struct PasteLinksCard: View {
    @Environment(AppContainer.self) private var container
    let flow: AddSourceFlow

    @State private var text = ""
    @State private var previews: [SourcePreview] = []

    private var ready: [String] { previews.filter { $0.state == .ready }.map(\.id) }
    private var isChecking: Bool { previews.contains { $0.state == .checking } }

    var body: some View {
        VesperSheetCard(title: "Paste links", subtitle: "One on each line.", onClose: flow.close) {
            VStack(alignment: .leading, spacing: 0) {
                TextField(
                    "",
                    text: $text,
                    prompt: Text(verbatim: "https://…").foregroundStyle(Color.white.opacity(0.42)),
                    axis: .vertical
                )
                .lineLimit(4...8)
                .font(.system(size: 17))
                .lineSpacing(6)
                .foregroundStyle(.white)
                .tint(VesperTheme.accent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityLabel("Links, one on each line")
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(VesperTheme.fieldFill))
                .overlay(alignment: .bottomTrailing) {
                    if text.isEmpty {
                        VesperPasteButton { text = $0 }
                            .padding(12)
                    }
                }

                VStack(spacing: 0) {
                    ForEach(Array(previews.enumerated()), id: \.element.id) { index, preview in
                        SourceResultRow(
                            name: preview.name,
                            detail: preview.detail,
                            mark: mark(preview.state),
                            showsDivider: index > 0
                        ) { EmptyView() }
                    }
                }
                .padding(.top, previews.isEmpty ? 0 : 12)

                VesperWideButton(
                    title: ready.isEmpty ? "Add" : "Add \(ready.count)",
                    isBusy: flow.isWorking || (isChecking && ready.isEmpty)
                ) { flow.add(links: ready, container: container) }
                    .disabled(ready.isEmpty)
                    .padding(.top, 26)
            }
        }
        .task(id: text) { await look() }
    }

    private func mark(_ state: SourcePreview.State) -> SourceResultMark {
        switch state {
        case .checking: return .busy
        case .ready: return .added
        case .alreadyThere: return .known
        case .notASource: return .leftOut
        case .silent: return .failed
        }
    }

    /// Links already looked at keep their answer while more are typed.
    private func look() async {
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        let links = SourceImporter.parseBulkURLs(text)
        previews = links.map { link in
            previews.first { $0.id == link } ?? SourcePreview(link: link)
        }
        let inspector = SourceInspector(
            stremio: container.stremioClient,
            plugins: container.pluginRepositoryManager,
            known: Set(
                container.profileManager.addons.map { SourceInspector.key($0.manifestURL.absoluteString) }
                    + container.profileManager.pluginRepositories.map { SourceInspector.key($0.manifestURL.absoluteString) }
            )
        )
        await withTaskGroup(of: SourcePreview?.self) { group in
            for preview in previews where preview.state == .checking {
                group.addTask { await inspector.look(at: preview) }
            }
            for await answer in group {
                guard !Task.isCancelled, let answer,
                      let index = previews.firstIndex(where: { $0.id == answer.id }) else { continue }
                previews[index] = answer
            }
        }
    }
}

/// Opens a pasted link and says what is behind it, without adding it.
struct SourceInspector: Sendable {
    let stremio: StremioAddonClient
    let plugins: PluginRepositoryManager
    let known: Set<String>

    static func key(_ link: String) -> String {
        AddonURLNormalizer.manifestURL(from: link)?.absoluteString ?? link
    }

    func look(at preview: SourcePreview) async -> SourcePreview? {
        var answer = preview
        guard let url = AddonURLNormalizer.normalize(preview.id) else {
            answer.state = .notASource
            answer.detail = "Not a link, so it’s left out"
            return answer
        }
        do {
            switch try await SourceImporter().detectSourceKind(at: url) {
            case .stremioAddon:
                let addon = try await stremio.fetchManifest(from: url)
                answer.name = addon.name
                answer.detail = SourceCopy.preview(addon)
            case .pluginRepository:
                let manifest = try await plugins.fetchRepositoryManifest(from: url)
                answer.name = manifest.name ?? answer.name
                answer.detail = SourceCopy.preview(pluginCount: manifest.plugins.count)
            }
            answer.state = .ready
            if known.contains(Self.key(preview.id)) {
                answer.state = .alreadyThere
                answer.detail = "You already have this one"
            }
        } catch {
            if Task.isCancelled { return nil }
            if error is URLError {
                answer.state = .silent
                answer.detail = "Didn’t answer"
            } else {
                answer.state = .notASource
                answer.detail = "Not a source, so it’s left out"
            }
        }
        return answer
    }
}

// MARK: - Done

struct SourcesAddedCard: View {
    @Environment(AppContainer.self) private var container
    let flow: AddSourceFlow

    var body: some View {
        VesperSheetCard(
            title: SourceCopy.doneTitle(flow.result),
            subtitle: SourceCopy.doneSubtitle(flow.result),
            onClose: flow.close
        ) {
            VStack(spacing: 0) {
                ForEach(Array(flow.result.items.enumerated()), id: \.element.id) { index, item in
                    row(item, showsDivider: index > 0)
                }
                VesperWideButton(title: "Done", action: flow.close).padding(.top, 26)
            }
        }
    }

    @ViewBuilder
    private func row(_ item: ImportItemResult, showsDivider: Bool) -> some View {
        let addon = item.kind == .stremioAddon ? installedAddon(item) : nil
        SourceResultRow(
            name: item.outcome == .failed ? SourceCopy.shortAddress(item.urlString ?? item.label) : item.label,
            detail: detail(item, addon: addon),
            mark: flow.retrying.contains(item.id) ? .busy : mark(item.outcome),
            showsDivider: showsDivider
        ) {
            if item.outcome == .failed {
                VesperRowButton(title: "Try again") { flow.retry(item, container: container) }
                    .disabled(flow.retrying.contains(item.id))
            } else if item.outcome == .installed, let addon {
                VesperSwitch(isOn: container.enabledBinding(addon), accessibilityLabel: addon.name)
            }
        }
    }

    private func installedAddon(_ item: ImportItemResult) -> Addon? {
        guard let link = item.urlString else { return nil }
        let key = SourceInspector.key(link)
        return container.profileManager.addons.first { SourceInspector.key($0.manifestURL.absoluteString) == key }
    }

    private func detail(_ item: ImportItemResult, addon: Addon?) -> String {
        switch item.outcome {
        case .alreadyPresent: return "You already had this one"
        case .failed: return "Didn’t answer"
        case .installed:
            if let addon { return SourceCopy.gives(addon) }
            let count = container.profileManager.plugins.filter { plugin in
                container.profileManager.pluginRepositories.contains {
                    $0.id == plugin.repositoryID && $0.manifestURL.absoluteString == item.urlString
                }
            }.count
            return SourceCopy.preview(pluginCount: count)
        }
    }

    private func mark(_ outcome: ImportItemOutcome) -> SourceResultMark {
        switch outcome {
        case .installed: return .added
        case .alreadyPresent: return .known
        case .failed: return .failed
        }
    }
}

enum SourceResultMark { case added, known, leftOut, failed, busy }

struct SourceResultRow<Trailing: View>: View {
    let name: String
    let detail: String
    let mark: SourceResultMark
    let showsDivider: Bool
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 16) {
            circle
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(VesperFont.rowTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(detail)
                    .font(VesperFont.rowSub)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 10)
        .frame(minHeight: 72)
        .overlay(alignment: .top) {
            if showsDivider { Rectangle().fill(VesperTheme.divider).frame(height: 1) }
        }
    }

    private var circle: some View {
        ZStack {
            switch mark {
            case .busy:
                ProgressView().controlSize(.small).tint(VesperTheme.accent)
            case .added, .known:
                Circle().fill(mark == .added ? VesperTheme.accent : Color.white.opacity(0.4))
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
            case .leftOut, .failed:
                Circle().fill(mark == .failed ? VesperTheme.danger : Color.white.opacity(0.4))
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}
