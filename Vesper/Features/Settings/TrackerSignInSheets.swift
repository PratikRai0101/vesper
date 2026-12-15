import SwiftUI
import UniformTypeIdentifiers

// MARK: - Backup document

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

// MARK: - Trakt device-code sign-in

struct TraktSignInSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var needsCredentials = false
    @State private var deviceCode: TraktDeviceCode?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isRequesting = false
    @State private var isPolling = false
    @State private var pollTask: Task<Void, Never>?
    @State private var hasStarted = false
    @State private var copiedCode = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header

                    if let errorMessage {
                        VesperMessageBanner(tone: .error, message: errorMessage)
                    }

                    if needsCredentials {
                        credentialsPanel
                    } else if let code = deviceCode {
                        codePanel(code)
                    } else {
                        requestingPanel
                    }
                }
                .padding(22)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle("Connect Trakt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(VesperTheme.textSecondary)
                }
            }
            .task {
                guard !hasStarted else { return }
                hasStarted = true
                let config = container.trackerConfiguration
                clientID = config.traktClientID
                clientSecret = config.traktClientSecret
                if let client = container.traktClient, !client.clientID.isEmpty {
                    requestDeviceCode(client: client)
                } else {
                    needsCredentials = true
                }
            }
            .onDisappear {
                pollTask?.cancel()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(VesperTheme.surfaceElevated)
                Image(systemName: "tv.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(VesperTheme.accent)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text("Connect this Profile to Trakt")
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text("Watch Progress and Library sync two-way for the active Profile. Tokens stay on this iPad and are never logged.")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var credentialsPanel: some View {
        VesperCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("Trakt API Application Credentials")
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text("Vesper uses Trakt's device-code sign-in with your own free Trakt API application. Create one at trakt.tv/oauth/applications, then paste its Client ID and Client Secret here.")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Client ID")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                    credentialField("Trakt Client ID", text: $clientID)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Client Secret")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                    credentialField("Trakt Client Secret", text: $clientSecret, secure: true)
                }

                HStack(spacing: 10) {
                    Button("Open trakt.tv/oauth/applications") {
                        if let url = URL(string: "https://trakt.tv/oauth/applications") {
                            openURL(url)
                        }
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())

                    Spacer(minLength: 4)

                    Button("Continue to Trakt Sign-In") {
                        continueWithCredentials()
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())
                    .disabled(
                        clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }

    private func credentialField(_ placeholder: String, text: Binding<String>, secure: Bool = false) -> some View {
        Group {
            if secure {
                SecureField(placeholder, text: text)
            } else {
                TextField(placeholder, text: text)
            }
        }
        .font(VesperFont.body)
        .foregroundStyle(VesperTheme.textPrimary)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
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

    private var requestingPanel: some View {
        VesperCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView().tint(VesperTheme.accent)
                    Text(isRequesting ? "Requesting a sign-in code from Trakt…" : "Preparing Trakt sign-in…")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                if !isRequesting {
                    Button("Start Over") {
                        if let client = container.traktClient {
                            requestDeviceCode(client: client)
                        } else {
                            needsCredentials = true
                        }
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                }
            }
        }
    }

    private func codePanel(_ code: TraktDeviceCode) -> some View {
        let verifyURL = code.verificationURL ?? URL(string: "https://trakt.tv/activate")!
        return VStack(alignment: .leading, spacing: 16) {
            VesperCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("1 · Open Trakt")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                    Button {
                        openURL(verifyURL)
                    } label: {
                        Label(verifyURL.absoluteString, systemImage: "safari")
                    }
                    .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))

                    Divider().overlay(VesperTheme.border)

                    Text("2 · Enter this code")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)

                    HStack(spacing: 12) {
                        Text(code.userCode)
                            .font(.system(size: 32, weight: .bold, design: .monospaced))
                            .tracking(4)
                            .foregroundStyle(VesperTheme.textPrimary)
                            .textSelection(.enabled)

                        Spacer(minLength: 8)

                        Button {
                            UIPasteboard.general.string = code.userCode
                            copiedCode = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copiedCode = false
                            }
                        } label: {
                            Label(copiedCode ? "Copied" : "Copy", systemImage: copiedCode ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle())
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(VesperTheme.surfaceElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(VesperTheme.border, lineWidth: 1)
                    )

                    Text("This code expires in about \(max(1, code.expiresIn / 60)) minutes. Vesper checks automatically every \(max(1, code.interval)) seconds.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VesperCard {
                HStack(spacing: 12) {
                    if isPolling {
                        ProgressView().controlSize(.small).tint(VesperTheme.accent)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(VesperTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusMessage ?? "Waiting for authorization…")
                            .font(VesperFont.callout)
                            .foregroundStyle(VesperTheme.textSecondary)
                        Text("Live poll active")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Button("Check Now") {
                        manualCheck(code)
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                    .disabled(isPolling)
                }
            }

            Button("Start Over") {
                pollTask?.cancel()
                deviceCode = nil
                statusMessage = nil
                errorMessage = nil
                if let client = container.traktClient {
                    requestDeviceCode(client: client)
                } else {
                    needsCredentials = true
                }
            }
            .buttonStyle(VesperSecondaryButtonStyle())
        }
    }

    // MARK: - Device flow

    private func continueWithCredentials() {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else {
            errorMessage = "Enter both the Trakt Client ID and Client Secret."
            return
        }
        errorMessage = nil
        container.configureTrackers(traktClientID: id, traktClientSecret: secret)
        needsCredentials = false
        if let client = container.traktClient {
            requestDeviceCode(client: client)
        }
    }

    private func requestDeviceCode(client: TraktClient) {
        isRequesting = true
        errorMessage = nil
        statusMessage = nil
        deviceCode = nil
        pollTask?.cancel()
        Task { @MainActor in
            do {
                let code = try await client.requestDeviceCode()
                deviceCode = code
                isRequesting = false
                startPolling(client: client, code: code)
            } catch {
                isRequesting = false
                errorMessage = error.localizedDescription
                if let apiError = error as? TrackerAPIError, apiError == .missingClientCredentials {
                    needsCredentials = true
                }
            }
        }
    }

    private func startPolling(client: TraktClient, code: TraktDeviceCode) {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            let interval = max(1, code.interval)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                if Task.isCancelled { return }
                let shouldStop = await pollOnce(client: client, code: code)
                if shouldStop { return }
            }
        }
    }

    private func manualCheck(_ code: TraktDeviceCode) {
        guard let client = container.traktClient else { return }
        Task { @MainActor in
            _ = await pollOnce(client: client, code: code)
        }
    }

    @discardableResult
    private func pollOnce(client: TraktClient, code: TraktDeviceCode) async -> Bool {
        guard !isPolling else { return false }
        isPolling = true
        defer { isPolling = false }
        do {
            let result = try await client.pollDeviceToken(deviceCode: code.deviceCode)
            guard !Task.isCancelled else { return false }
            switch result {
            case .authorized(let credentials):
                await completeSignIn(credentials)
                return true
            case .pending:
                statusMessage = "Waiting for authorization…"
                return false
            case .slowDown:
                statusMessage = "Trakt asked to slow down. Still checking…"
                return false
            case .expired:
                pollTask?.cancel()
                deviceCode = nil
                statusMessage = nil
                errorMessage = "The sign-in code expired. Tap Start Over to request a new code."
                return true
            case .denied:
                pollTask?.cancel()
                errorMessage = "Trakt authorization was denied."
                return true
            }
        } catch {
            if error is CancellationError { return false }
            pollTask?.cancel()
            errorMessage = error.localizedDescription
            return true
        }
    }

    private func completeSignIn(_ credentials: TrackerCredentials) async {
        guard var profile = container.profileManager.activeProfile else { return }
        profile.traktCredentials = credentials
        do {
            try await container.profileManager.updateProfile(profile)
            _ = try? await container.syncCoordinator.syncActiveProfile(
                using: container.profileManager
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Simkl PIN sign-in

struct SimklSignInSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var clientID = ""
    @State private var needsCredentials = false
    @State private var pinCode: SimklPinCode?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isRequesting = false
    @State private var isPolling = false
    @State private var pollTask: Task<Void, Never>?
    @State private var hasStarted = false
    @State private var copiedCode = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header

                    if let errorMessage {
                        VesperMessageBanner(tone: .error, message: errorMessage)
                    }

                    if needsCredentials {
                        credentialsPanel
                    } else if let code = pinCode {
                        codePanel(code)
                    } else {
                        requestingPanel
                    }
                }
                .padding(22)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle("Connect Simkl")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(VesperTheme.textSecondary)
                }
            }
            .task {
                guard !hasStarted else { return }
                hasStarted = true
                clientID = container.trackerConfiguration.simklClientID
                if let client = container.simklClient, !client.clientID.isEmpty {
                    requestPin(client: client)
                } else {
                    needsCredentials = true
                }
            }
            .onDisappear {
                pollTask?.cancel()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(VesperTheme.surfaceElevated)
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(VesperTheme.info)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text("Connect this Profile to Simkl")
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text("Watch Progress and Library sync two-way for the active Profile. PIN sign-in never shares your Simkl password with Vesper.")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var credentialsPanel: some View {
        VesperCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("Simkl API Application Credentials")
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text("Vesper uses Simkl PIN sign-in with your own free Simkl API application. Create one at simkl.com/oauth, then paste its Client ID here.")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Client ID")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                    TextField("Simkl Client ID", text: $clientID)
                        .font(VesperFont.body)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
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

                HStack(spacing: 10) {
                    Button("Open simkl.com/oauth") {
                        if let url = URL(string: "https://simkl.com/oauth") {
                            openURL(url)
                        }
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())

                    Spacer(minLength: 4)

                    Button("Continue to Simkl Sign-In") {
                        continueWithCredentials()
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())
                    .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var requestingPanel: some View {
        VesperCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView().tint(VesperTheme.accent)
                    Text(isRequesting ? "Requesting a Simkl PIN…" : "Preparing Simkl sign-in…")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                if !isRequesting {
                    Button("Start Over") {
                        if let client = container.simklClient {
                            requestPin(client: client)
                        } else {
                            needsCredentials = true
                        }
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                }
            }
        }
    }

    private func codePanel(_ code: SimklPinCode) -> some View {
        let verifyURL = code.verificationURL ?? URL(string: "https://simkl.com/pin/")!
        return VStack(alignment: .leading, spacing: 16) {
            VesperCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("1 · Open Simkl")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                    Button {
                        openURL(verifyURL)
                    } label: {
                        Label(verifyURL.absoluteString, systemImage: "safari")
                    }
                    .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))

                    Divider().overlay(VesperTheme.border)

                    Text("2 · Enter this PIN")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)

                    HStack(spacing: 12) {
                        Text(code.userCode)
                            .font(.system(size: 32, weight: .bold, design: .monospaced))
                            .tracking(4)
                            .foregroundStyle(VesperTheme.textPrimary)
                            .textSelection(.enabled)

                        Spacer(minLength: 8)

                        Button {
                            UIPasteboard.general.string = code.userCode
                            copiedCode = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copiedCode = false
                            }
                        } label: {
                            Label(copiedCode ? "Copied" : "Copy", systemImage: copiedCode ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle())
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(VesperTheme.surfaceElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(VesperTheme.border, lineWidth: 1)
                    )

                    Text("This PIN expires in about \(max(1, code.expiresIn / 60)) minutes. Vesper checks automatically every \(max(1, code.interval)) seconds.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VesperCard {
                HStack(spacing: 12) {
                    if isPolling {
                        ProgressView().controlSize(.small).tint(VesperTheme.accent)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(VesperTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusMessage ?? "Waiting for authorization…")
                            .font(VesperFont.callout)
                            .foregroundStyle(VesperTheme.textSecondary)
                        Text("Live poll active")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Button("Check Now") {
                        manualCheck(code)
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                    .disabled(isPolling)
                }
            }

            Button("Start Over") {
                pollTask?.cancel()
                pinCode = nil
                statusMessage = nil
                errorMessage = nil
                if let client = container.simklClient {
                    requestPin(client: client)
                } else {
                    needsCredentials = true
                }
            }
            .buttonStyle(VesperSecondaryButtonStyle())
        }
    }

    // MARK: - PIN flow

    private func continueWithCredentials() {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            errorMessage = "Enter the Simkl Client ID."
            return
        }
        errorMessage = nil
        container.configureTrackers(simklClientID: id)
        needsCredentials = false
        if let client = container.simklClient {
            requestPin(client: client)
        }
    }

    private func requestPin(client: SimklClient) {
        isRequesting = true
        errorMessage = nil
        statusMessage = nil
        pinCode = nil
        pollTask?.cancel()
        Task { @MainActor in
            do {
                let code = try await client.requestPin()
                pinCode = code
                isRequesting = false
                startPolling(client: client, code: code)
            } catch {
                isRequesting = false
                errorMessage = error.localizedDescription
                if let apiError = error as? TrackerAPIError, apiError == .missingClientCredentials {
                    needsCredentials = true
                }
            }
        }
    }

    private func startPolling(client: SimklClient, code: SimklPinCode) {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            let interval = max(1, code.interval)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                if Task.isCancelled { return }
                let shouldStop = await pollOnce(client: client, code: code)
                if shouldStop { return }
            }
        }
    }

    private func manualCheck(_ code: SimklPinCode) {
        guard let client = container.simklClient else { return }
        Task { @MainActor in
            _ = await pollOnce(client: client, code: code)
        }
    }

    @discardableResult
    private func pollOnce(client: SimklClient, code: SimklPinCode) async -> Bool {
        guard !isPolling else { return false }
        isPolling = true
        defer { isPolling = false }
        do {
            let result = try await client.pollPin(userCode: code.userCode)
            guard !Task.isCancelled else { return false }
            switch result {
            case .authorized(let credentials):
                await completeSignIn(credentials)
                return true
            case .pending:
                statusMessage = "Waiting for authorization…"
                return false
            case .expired:
                pollTask?.cancel()
                pinCode = nil
                statusMessage = nil
                errorMessage = "The Simkl PIN expired. Tap Start Over to request a new PIN."
                return true
            }
        } catch {
            if error is CancellationError { return false }
            pollTask?.cancel()
            errorMessage = error.localizedDescription
            return true
        }
    }

    private func completeSignIn(_ credentials: TrackerCredentials) async {
        guard var profile = container.profileManager.activeProfile else { return }
        profile.simklCredentials = credentials
        do {
            try await container.profileManager.updateProfile(profile)
            _ = try? await container.syncCoordinator.syncActiveProfile(
                using: container.profileManager
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
