import SwiftUI
import UniformTypeIdentifiers

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// What a backup file holds, in one line: "21 December · 3 profiles, 6 sources".
enum BackupSummary {
    static func text(for backup: VesperBackup, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.isDate(backup.exportedAt, equalTo: now, toGranularity: .year)
        formatter.dateFormat = sameYear ? "d MMMM" : "d MMMM yyyy"
        let profiles = backup.profiles.profiles.count
        let sources = backup.shared.addons.count + backup.shared.plugins.count
        return "\(formatter.string(from: backup.exportedAt)) · \(count(profiles, "profile")), \(count(sources, "source"))"
    }

    static func fileName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Vesper-Backup-\(formatter.string(from: now)).json"
    }

    private static func count(_ value: Int, _ word: String) -> String {
        value == 1 ? "1 \(word)" : "\(value) \(word)s"
    }
}

/// Saving a backup and replacing everything with one. Settings and first
/// launch both use it.
@MainActor
@Observable
final class BackupFlow {
    struct Candidate {
        let data: Data
        let summary: String
    }

    var isExporting = false
    var isChoosing = false
    var document = BackupDocument()
    var candidate: Candidate?
    var isWorking = false
    var notice: (text: String, isProblem: Bool)?

    @inline(never) // see BackgroundDownloadKeepAlive.init for why
    init() {}

    func save(from container: AppContainer) {
        guard !isWorking else { return }
        isWorking = true
        notice = nil
        Task {
            defer { isWorking = false }
            do {
                document = BackupDocument(data: try await container.exportBackup())
                isExporting = true
            } catch {
                notice = ("The backup couldn’t be made.", true)
            }
        }
    }

    func saved(_ result: Result<URL, Error>) {
        switch result {
        case .success: notice = ("Backup saved.", false)
        case .failure(let error): report(error, "The backup couldn’t be saved.")
        }
    }

    func chosen(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let backup = try LocalStore.makeDecoder().decode(VesperBackup.self, from: data)
            notice = nil
            candidate = Candidate(data: data, summary: BackupSummary.text(for: backup))
        } catch is DecodingError {
            notice = ("That file isn’t a Vesper backup.", true)
        } catch {
            report(error, "That file couldn’t be opened.")
        }
    }

    func restore(into container: AppContainer, onDone: @escaping () -> Void = {}) {
        guard let candidate, !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await container.importBackup(candidate.data)
                self.candidate = nil
                notice = ("Everything is back.", false)
                onDone()
            } catch {
                self.candidate = nil
                notice = ("This backup couldn’t be restored. Nothing was changed.", true)
            }
        }
    }

    private func report(_ error: Error, _ text: String) {
        guard (error as? CocoaError)?.code != .userCancelled else { return }
        notice = (text, true)
    }
}

struct BackupSettings: View {
    @Environment(AppContainer.self) private var container
    let flow: BackupFlow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsIntro(text: "One file with your profiles, progress, Library, sources and settings.")
                .padding(.bottom, 18)
            SettingsRow(title: "Save a backup", note: "Keep the file private.") {
                VesperRowButton(title: "Save", look: .white, isBusy: flow.isWorking && flow.candidate == nil) {
                    flow.save(from: container)
                }
            }
            SettingsRow(title: "Restore a backup", note: "Replaces everything Vesper has on this iPad.") {
                VesperRowButton(title: "Choose a file") { flow.isChoosing = true }
            }
            if let notice = flow.notice {
                SettingsNotice(text: notice.text, isProblem: notice.isProblem)
            }
        }
    }
}

/// The system's save and open panels. They sit on separate views because one
/// view can only present one of them.
struct BackupFilePanels: ViewModifier {
    @Bindable var flow: BackupFlow

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.fileExporter(
                    isPresented: $flow.isExporting,
                    document: flow.document,
                    contentType: .json,
                    defaultFilename: BackupSummary.fileName(),
                    onCompletion: flow.saved
                )
            }
            .background {
                Color.clear.fileImporter(
                    isPresented: $flow.isChoosing,
                    allowedContentTypes: [.json],
                    onCompletion: flow.chosen
                )
            }
    }
}

/// "Replace everything with this backup?"
struct RestoreBackupDialog: View {
    @Environment(AppContainer.self) private var container
    let flow: BackupFlow
    let summary: String
    var onDone: () -> Void = {}

    var body: some View {
        VesperDialogCard(
            title: "Replace everything with this backup?",
            message: "Your profiles, progress, Library, sources and settings now on this iPad all go."
        ) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    Image(systemName: "doc")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Vesper backup")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                        Text(summary)
                            .font(VesperFont.listSub)
                            .foregroundStyle(VesperTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 18)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.08)))
                .accessibilityElement(children: .combine)
                .padding(.top, 22)

                Button {
                    flow.save(from: container)
                } label: {
                    Text("Save what’s here first")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(VesperTheme.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 10)

                HStack(spacing: 12) {
                    dialogButton("Replace", text: VesperTheme.destructiveText, fill: VesperTheme.destructiveFill) {
                        flow.restore(into: container, onDone: onDone)
                    }
                    dialogButton("Cancel", text: .black, fill: .white) { flow.candidate = nil }
                }
                .padding(.top, 14)
                .disabled(flow.isWorking)
                .opacity(flow.isWorking ? 0.6 : 1)
            }
        }
    }

    private func dialogButton(_ title: String, text: Color, fill: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(text)
                .frame(maxWidth: .infinity)
                .frame(height: VesperLayout.primaryButtonHeight)
                .background(Capsule(style: .continuous).fill(fill))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
