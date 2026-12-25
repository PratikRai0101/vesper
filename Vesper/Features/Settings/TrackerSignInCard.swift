import SwiftUI

enum TrackerService: String, Hashable, Identifiable {
    case trakt
    case simkl

    var id: String { rawValue }
    var name: String { self == .trakt ? "Trakt" : "Simkl" }

    /// Where a person types the code.
    var pinPage: String { self == .trakt ? "trakt.tv/activate" : "simkl.com/pin" }
    /// Where a person makes their own free app key.
    var keyPage: String { self == .trakt ? "trakt.tv/oauth/applications" : "simkl.com/oauth" }
    var keySite: String { self == .trakt ? "trakt.tv" : "simkl.com" }
    var keyURL: URL {
        URL(string: self == .trakt ? "https://trakt.tv/oauth/applications" : "https://simkl.com/settings/developer/")!
    }

    func isSignedIn(_ profile: Profile?) -> Bool {
        (self == .trakt ? profile?.traktCredentials : profile?.simklCredentials) != nil
    }

    func setCredentials(_ credentials: TrackerCredentials?, on profile: inout Profile) {
        switch self {
        case .trakt: profile.traktCredentials = credentials
        case .simkl: profile.simklCredentials = credentials
        }
    }
}

/// The code on screen and what is needed to ask whether it was typed.
struct TrackerCode: Equatable {
    let userCode: String
    let deviceCode: String
    let url: URL
    let expiresIn: Int
    let interval: Int

    init(_ code: TraktDeviceCode) {
        userCode = code.userCode
        deviceCode = code.deviceCode
        url = code.verificationURL ?? URL(string: "https://trakt.tv/activate")!
        expiresIn = code.expiresIn
        interval = max(1, code.interval)
    }

    init(_ code: SimklPinCode) {
        userCode = code.userCode
        deviceCode = code.userCode
        url = code.verificationURL ?? URL(string: "https://simkl.com/pin")!
        expiresIn = code.expiresIn
        interval = max(1, code.interval)
    }

    var lifetimeText: String {
        let minutes = max(1, expiresIn / 60)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}

/// Signs the active Profile in to Trakt or Simkl: the free app key once,
/// then a code to type on the service's own page.
struct TrackerSignInCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.openURL) private var openURL

    let service: TrackerService
    let onClose: () -> Void

    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var asksForKey = false
    @State private var code: TrackerCode?
    @State private var problem: String?
    @State private var attempt = 0
    @State private var isFinishing = false

    var body: some View {
        Group {
            if asksForKey {
                keyCard
            } else {
                codeCard
            }
        }
        .task(id: attempt) { await run() }
    }

    // MARK: - App key

    private var keyCard: some View {
        VesperSheetCard(
            title: "Sign in to \(service.name)",
            subtitle: "\(service.name) wants every app to have its own free key. You do this once.",
            onClose: onClose
        ) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    step(1, "Make an app at \(service.keyPage).")
                    step(2, service == .trakt
                         ? "Copy its Client ID and Client Secret and paste them here."
                         : "Copy its Client ID and paste it here.")
                }
                .padding(.bottom, 24)
                VStack(spacing: 18) {
                    VesperTextField(label: "Client ID", placeholder: "Paste it here", text: $clientID)
                    if service == .trakt {
                        VesperTextField(label: "Client Secret", placeholder: "Paste it here", text: $clientSecret, isSecure: true)
                    }
                }
                if let problem { problemText(problem) }
                VesperWideButton(title: "Next", action: saveKey)
                    .disabled(!isKeyComplete)
                    .padding(.top, 24)
                linkButton("Open \(service.keySite)") { openURL(service.keyURL) }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number).").font(.system(size: 17, weight: .bold).monospacedDigit())
                .foregroundStyle(VesperTheme.accent)
            Text(text)
                .font(.system(size: 17))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var isKeyComplete: Bool {
        !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (service == .simkl || !clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func saveKey() {
        switch service {
        case .trakt: container.configureTrackers(traktClientID: clientID, traktClientSecret: clientSecret)
        case .simkl: container.configureTrackers(simklClientID: clientID)
        }
        problem = nil
        asksForKey = false
        attempt += 1
    }

    // MARK: - Code

    private var codeCard: some View {
        VesperSheetCard(
            title: "Type this at \(service.pinPage)",
            subtitle: "On this iPad, or on your phone.",
            onClose: onClose
        ) {
            VStack(alignment: .leading, spacing: 0) {
                if let code {
                    HStack(spacing: code.userCode.count > 6 ? 8 : 12) {
                        ForEach(Array(code.userCode.enumerated()), id: \.offset) { _, letter in
                            Text(String(letter))
                                .font(.system(size: code.userCode.count > 6 ? 40 : 52, weight: .heavy))
                                .foregroundStyle(.white)
                                .minimumScaleFactor(0.5)
                                .frame(maxWidth: .infinity, minHeight: 100)
                                .background(
                                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                                        .fill(VesperTheme.fieldFill)
                                )
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Code \(code.userCode.map(String.init).joined(separator: " "))")
                    if let problem { problemText(problem) }
                    VesperWideButton(title: "Copy it and open \(service.name)", isBusy: isFinishing) {
                        UIPasteboard.general.string = code.userCode
                        openURL(code.url)
                    }
                    .padding(.top, 28)
                    Text("Vesper signs in by itself once you’ve typed it. The code lasts \(code.lifetimeText).")
                        .font(VesperFont.listSub)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 18)
                } else if let problem {
                    problemText(problem)
                    VesperWideButton(title: "Try again") { attempt += 1 }.padding(.top, 24)
                    linkButton("Use another key") { asksForKey = true }
                } else {
                    HStack(spacing: 14) {
                        ProgressView().tint(VesperTheme.accent)
                        Text("Asking \(service.name) for a code…")
                            .font(.system(size: 17))
                            .foregroundStyle(VesperTheme.onDarkBody)
                    }
                    .frame(maxWidth: .infinity, minHeight: 100)
                }
            }
        }
    }

    private func problemText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(VesperTheme.destructiveText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(VesperFont.quietButton)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
    }

    // MARK: - Flow

    private func run() async {
        guard !asksForKey else { return }
        code = nil
        problem = nil
        do {
            let fresh = try await requestCode()
            code = fresh
            try await waitUntilTyped(fresh)
        } catch is CancellationError {
            return
        } catch TrackerAPIError.missingClientCredentials {
            clientID = service == .trakt
                ? container.trackerConfiguration.traktClientID
                : container.trackerConfiguration.simklClientID
            asksForKey = true
        } catch {
            guard !Task.isCancelled else { return }
            code = nil
            if case TrackerAPIError.httpStatus(let status, _) = error, [400, 401, 403, 404, 412].contains(status) {
                problem = "\(service.name) doesn’t know this app key. Check that you copied all of it."
            } else {
                problem = "\(service.name) isn’t answering right now."
            }
        }
    }

    private func requestCode() async throws -> TrackerCode {
        switch service {
        case .trakt:
            guard let client = container.traktClient else { throw TrackerAPIError.missingClientCredentials }
            return TrackerCode(try await client.requestDeviceCode())
        case .simkl:
            guard let client = container.simklClient else { throw TrackerAPIError.missingClientCredentials }
            return TrackerCode(try await client.requestPin())
        }
    }

    private enum Answer { case signedIn(TrackerCredentials), waiting, slower, expired, refused }

    private func waitUntilTyped(_ code: TrackerCode) async throws {
        var interval = code.interval
        let deadline = Date().addingTimeInterval(TimeInterval(code.expiresIn))
        while true {
            try await Task.sleep(for: .seconds(interval))
            let answer: Answer
            do {
                answer = try await ask(code)
            } catch let error as URLError where error.code != .cancelled {
                // The network dropping for a moment doesn't end the sign-in.
                answer = .waiting
            }
            try Task.checkCancellation()
            switch answer {
            case .signedIn(let credentials):
                await finish(credentials)
                return
            case .slower:
                interval += 5
            case .refused:
                self.code = nil
                problem = "\(service.name) said no to this sign-in."
                return
            case .waiting where Date() < deadline:
                break
            case .waiting, .expired:
                self.code = nil
                problem = "That code ran out."
                return
            }
        }
    }

    private func ask(_ code: TrackerCode) async throws -> Answer {
        switch service {
        case .trakt:
            guard let client = container.traktClient else { throw TrackerAPIError.missingClientCredentials }
            switch try await client.pollDeviceToken(deviceCode: code.deviceCode) {
            case .authorized(let credentials): return .signedIn(credentials)
            case .pending: return .waiting
            case .slowDown: return .slower
            case .expired: return .expired
            case .denied: return .refused
            }
        case .simkl:
            guard let client = container.simklClient else { throw TrackerAPIError.missingClientCredentials }
            switch try await client.pollPin(userCode: code.userCode) {
            case .authorized(let credentials): return .signedIn(credentials)
            case .pending: return .waiting
            case .expired: return .expired
            }
        }
    }

    private func finish(_ credentials: TrackerCredentials) async {
        guard var profile = container.profileManager.activeProfile else { return }
        isFinishing = true
        defer { isFinishing = false }
        service.setCredentials(credentials, on: &profile)
        do {
            try await container.profileManager.updateProfile(profile)
        } catch {
            problem = "The sign-in worked, but it couldn’t be saved on this iPad."
            return
        }
        let container = container
        Task { _ = try? await container.syncCoordinator.syncActiveProfile(using: container.profileManager) }
        onClose()
    }
}
