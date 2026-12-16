import SwiftUI
import UniformTypeIdentifiers

private enum ImportSourcesTab: String, CaseIterable, Identifiable {
    case backup
    case stremio
    case bulk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .backup: return "Nuvio / JSON Backup"
        case .stremio: return "Stremio Account"
        case .bulk: return "Bulk Paste"
        }
    }
}

struct ImportSourcesSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss

    private let importer = SourceImporter()

    @State private var selectedTab: ImportSourcesTab = .backup
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var importResult: SourceImportResult?

    // Nuvio / JSON backup
    @State private var backupText = ""
    @State private var importTMDBKey = false
    @State private var showFileImporter = false

    // Stremio account
    @State private var stremioEmail = ""
    @State private var stremioPassword = ""

    // Bulk paste
    @State private var bulkText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("Import source", selection: $selectedTab) {
                        ForEach(ImportSourcesTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .tint(VesperTheme.accent)

                    if let errorMessage {
                        VesperMessageBanner(
                            tone: .error,
                            message: errorMessage,
                            actionTitle: "Dismiss",
                            action: { self.errorMessage = nil }
                        )
                    }

                    if let importResult {
                        resultSection(importResult)
                    }

                    switch selectedTab {
                    case .backup:
                        backupTab
                    case .stremio:
                        stremioTab
                    case .bulk:
                        bulkTab
                    }
                }
                .padding(24)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle("Import Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(VesperTheme.accent)
                }
            }
            .onChange(of: selectedTab) { _, _ in
                errorMessage = nil
                importResult = nil
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Backup tab

    private var backupTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Import Nuvio / JSON Backup")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Choose a Nuvio or JSON backup file, or paste its JSON below. Vesper extracts Stremio Addons, Nuvio Plugin Repositories, and an optional TMDB API key.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Choose JSON File", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
                    .disabled(isWorking)

                    Toggle(isOn: $importTMDBKey) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Also import TMDB API key if present")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textPrimary)
                            Text("Applies the key from the backup to device-wide Settings.")
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                    }
                    .tint(VesperTheme.accent)
                }
            }

            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Paste JSON Backup")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)

                    jsonEditor(
                        text: $backupText,
                        placeholder: "Paste Nuvio or JSON backup contents here…"
                    )

                    Button {
                        importPastedBackup()
                    } label: {
                        if isWorking {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small).tint(VesperTheme.accentForeground)
                                Text("Importing…")
                            }
                        } else {
                            Label("Import Pasted JSON", systemImage: "square.and.arrow.down")
                        }
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())
                    .disabled(isWorking || backupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Stremio tab

    private var stremioTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Import from Stremio Account")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Sign in to Stremio once to import every installed Addon. Your password and Stremio auth token are sent only to api.strem.io for this import, never stored, and never logged.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField("Stremio email", text: $stremioEmail)
                        .font(VesperFont.body)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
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

                    SecureField("Stremio password", text: $stremioPassword)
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
                        importStremioAccount()
                    } label: {
                        if isWorking {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small).tint(VesperTheme.accentForeground)
                                Text("Importing…")
                            }
                        } else {
                            Label("Import Stremio Addons", systemImage: "person.crop.circle.badge.down")
                        }
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())
                    .disabled(isWorking || stremioEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || stremioPassword.isEmpty)
                }
            }
        }
    }

    // MARK: - Bulk tab

    private var bulkTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Bulk Paste URLs")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Paste Addon and Plugin Repository URLs separated by new lines, commas, or spaces. Vesper detects whether each URL returns a Stremio Addon manifest or a Nuvio Plugin Repository, then installs them in parallel.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    jsonEditor(
                        text: $bulkText,
                        placeholder: "https://…/manifest.json\nstremio://…\nhttps://…/providers.json"
                    )

                    Button {
                        importBulkPaste()
                    } label: {
                        if isWorking {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small).tint(VesperTheme.accentForeground)
                                Text("Importing…")
                            }
                        } else {
                            Label("Import URLs", systemImage: "square.and.arrow.down.on.square")
                        }
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())
                    .disabled(isWorking || bulkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Result summary

    @ViewBuilder
    private func resultSection(_ result: SourceImportResult) -> some View {
        if result.tmdbAPIKeyApplied {
            VesperMessageBanner(
                tone: .success,
                message: "TMDB API key imported into Settings."
            )
        }
        if result.isEmpty {
            VesperMessageBanner(
                tone: .info,
                message: "No Addons or Plugin Repositories were found."
            )
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Import Summary")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Spacer(minLength: 8)
                    VesperBadge(
                        text: "\(result.installedCount) installed",
                        tint: VesperTheme.success
                    )
                    VesperBadge(
                        text: "\(result.alreadyPresentCount) present",
                        tint: VesperTheme.info
                    )
                    if result.failedCount > 0 {
                        VesperBadge(
                            text: "\(result.failedCount) failed",
                            tint: VesperTheme.danger
                        )
                    }
                }

                ForEach(result.items) { item in
                    resultRow(item)
                }
            }
        }
    }

    private func resultRow(_ item: ImportItemResult) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(for: item.outcome))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color(for: item.outcome))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.label)
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    VesperBadge(text: item.kind.displayName, tint: VesperTheme.textTertiary)
                }
                if let urlString = item.urlString, !urlString.isEmpty {
                    Text(urlString)
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let message = item.message, !message.isEmpty {
                    Text(message)
                        .font(VesperFont.caption)
                        .foregroundStyle(item.outcome == .failed ? VesperTheme.danger : VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Text(outcomeLabel(for: item.outcome))
                .font(VesperFont.micro)
                .foregroundStyle(color(for: item.outcome))
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private func icon(for outcome: ImportItemOutcome) -> String {
        switch outcome {
        case .installed: return "checkmark.circle.fill"
        case .alreadyPresent: return "info.circle.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private func color(for outcome: ImportItemOutcome) -> Color {
        switch outcome {
        case .installed: return VesperTheme.success
        case .alreadyPresent: return VesperTheme.info
        case .failed: return VesperTheme.danger
        }
    }

    private func outcomeLabel(for outcome: ImportItemOutcome) -> String {
        switch outcome {
        case .installed: return "Installed"
        case .alreadyPresent: return "Already present"
        case .failed: return "Failed"
        }
    }

    private func jsonEditor(text: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textTertiary)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(VesperFont.code)
                .foregroundStyle(VesperTheme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .frame(minHeight: 170)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(VesperTheme.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Actions

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                errorMessage = error.localizedDescription
            }
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                importBackupData(data)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func importPastedBackup() {
        let trimmed = backupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Paste JSON backup contents first."
            return
        }
        importBackupData(Data(trimmed.utf8))
    }

    private func importBackupData(_ data: Data) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        importResult = nil
        let includeKey = importTMDBKey
        Task {
            do {
                let result = try await importer.importNuvioBackup(
                    data: data,
                    importTMDBKey: includeKey,
                    into: container
                )
                importResult = result
                backupText = ""
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func importStremioAccount() {
        guard !isWorking else { return }
        let email = stremioEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = stremioPassword
        stremioPassword = ""
        guard !email.isEmpty, !password.isEmpty else {
            errorMessage = SourceImporterError.invalidStremioCredentials.localizedDescription
            return
        }

        isWorking = true
        errorMessage = nil
        importResult = nil
        Task {
            do {
                let result = try await importer.importStremioAccount(
                    email: email,
                    password: password,
                    into: container
                )
                importResult = result
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func importBulkPaste() {
        guard !isWorking else { return }
        let text = bulkText
        guard !SourceImporter.parseBulkURLs(text).isEmpty else {
            errorMessage = "Paste at least one http or https URL."
            return
        }

        isWorking = true
        errorMessage = nil
        importResult = nil
        Task {
            let result = await importer.importBulkPaste(text, into: container)
            importResult = result
            isWorking = false
        }
    }
}
