import Foundation
import Observation

public enum ProfileManagerError: Error, LocalizedError, Equatable {
    case invalidProfileName
    case profileNotFound
    case cannotDeleteLastProfile
    case noActiveProfile

    public var errorDescription: String? {
        switch self {
        case .invalidProfileName:
            return "Profile name cannot be empty."
        case .profileNotFound:
            return "Profile not found."
        case .cannotDeleteLastProfile:
            return "At least one Profile must remain."
        case .noActiveProfile:
            return "No active Profile is selected."
        }
    }
}

/// Owns Profiles and keeps per-Profile Watch Progress and Library isolated,
/// while Addons, Plugins, Plugin Repositories, Downloads, Stream Cache, and
/// AppSettings stay shared device-wide (ADR-0004).
@MainActor
@Observable
public final class ProfileManager {
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let sharedGate = SaveGate()
    @ObservationIgnored private let profileGate = SaveGate()

    public private(set) var profiles: [Profile] = []
    public private(set) var activeProfileID: UUID?
    public private(set) var sharedState: SharedState = SharedState()
    public private(set) var profileStates: [UUID: ProfileState] = [:]
    public private(set) var isBootstrapped = false

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    public init(store: LocalStore) {
        self.store = store
    }

    // MARK: - Derived active-Profile views

    public var activeProfile: Profile? {
        guard let activeProfileID else { return nil }
        return profiles.first { $0.id == activeProfileID }
    }

    public var activeProfileState: ProfileState {
        guard let activeProfileID else { return ProfileState() }
        return profileStates[activeProfileID] ?? ProfileState()
    }

    public var watchProgress: [WatchProgress] {
        guard let activeProfileID else { return [] }
        return (profileStates[activeProfileID]?.watchProgress ?? [])
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public var library: [LibraryItem] {
        activeProfileState.library
    }

    /// Recent search queries for the active Profile, newest first.
    public var recentSearches: [String] {
        activeProfileState.recentSearches
    }

    public var settings: AppSettings { sharedState.settings }
    public var addons: [Addon] { sharedState.addons }
    public var plugins: [Plugin] { sharedState.plugins }
    public var pluginRepositories: [PluginRepository] { sharedState.pluginRepositories }
    public var downloads: [DownloadItem] { sharedState.downloads }
    public var streamCache: [StreamCacheEntry] { sharedState.streamCache }

    // MARK: - Bootstrap

    /// Loads local state and creates the default Profile on first launch.
    public func bootstrap() async throws {
        var profilesState = try await store.loadProfilesState()
        let shared = try await store.loadSharedState()
        var needsProfilesSave = false

        if profilesState.profiles.isEmpty {
            let profile = Profile(name: "Main")
            profilesState.profiles = [profile]
            profilesState.activeProfileID = profile.id
            needsProfilesSave = true
        } else if let active = profilesState.activeProfileID,
                  profilesState.profiles.contains(where: { $0.id == active }) {
            // Existing valid selection.
        } else {
            profilesState.activeProfileID = profilesState.profiles.first?.id
            needsProfilesSave = true
        }

        if needsProfilesSave {
            try await store.saveProfilesState(profilesState)
        }

        var loadedStates: [UUID: ProfileState] = [:]
        for profile in profilesState.profiles {
            loadedStates[profile.id] = try await store.loadProfileState(id: profile.id)
        }

        self.profiles = profilesState.profiles
        self.activeProfileID = profilesState.activeProfileID
        self.sharedState = shared
        self.profileStates = loadedStates
        self.isBootstrapped = true
    }

    private func ensureBootstrapped() async throws {
        if !isBootstrapped {
            try await bootstrap()
        }
    }

    // MARK: - Profiles

    @discardableResult
    public func createProfile(
        name: String,
        avatarSymbol: String = "person.crop.circle",
        picture: ProfilePicture? = nil
    ) async throws -> Profile {
        try await ensureBootstrapped()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ProfileManagerError.invalidProfileName
        }

        let now = Date()
        let profile = Profile(
            name: trimmed,
            avatarSymbol: avatarSymbol,
            picture: picture,
            createdAt: now,
            updatedAt: now
        )
        var newProfiles = profiles
        newProfiles.append(profile)
        let newState = ProfilesState(profiles: newProfiles, activeProfileID: activeProfileID)
        try await store.saveProfileState(ProfileState(), id: profile.id)
        try await store.saveProfilesState(newState)

        profiles = newProfiles
        profileStates[profile.id] = ProfileState()
        return profile
    }

    /// The face to show for a Profile, also when it never chose one.
    public func picture(for profile: Profile) -> ProfilePicture {
        ProfilePicture.shown(for: profile, among: profiles)
    }

    public func updateProfile(_ profile: Profile) async throws {
        try await ensureBootstrapped()
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else {
            throw ProfileManagerError.profileNotFound
        }
        var updated = profile
        updated.updatedAt = Date()
        var newProfiles = profiles
        newProfiles[index] = updated
        try await store.saveProfilesState(
            ProfilesState(profiles: newProfiles, activeProfileID: activeProfileID)
        )
        profiles = newProfiles
    }

    public func deleteProfile(id: UUID) async throws {
        try await ensureBootstrapped()
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw ProfileManagerError.profileNotFound
        }
        guard profiles.count > 1 else {
            throw ProfileManagerError.cannotDeleteLastProfile
        }

        var newProfiles = profiles
        newProfiles.remove(at: index)
        var newActiveID = activeProfileID
        if newActiveID == id {
            newActiveID = newProfiles.first?.id
        }
        try await store.saveProfilesState(
            ProfilesState(profiles: newProfiles, activeProfileID: newActiveID)
        )
        try await store.deleteProfileState(id: id)

        profiles = newProfiles
        activeProfileID = newActiveID
        profileStates.removeValue(forKey: id)
    }

    public func switchProfile(to id: UUID) async throws {
        try await ensureBootstrapped()
        guard profiles.contains(where: { $0.id == id }) else {
            throw ProfileManagerError.profileNotFound
        }
        try await store.saveProfilesState(
            ProfilesState(profiles: profiles, activeProfileID: id)
        )
        activeProfileID = id
    }

    // MARK: - Per-Profile Watch Progress

    /// Saves Watch Progress. Pass the Title when it is known so it can still
    /// be shown and used for recommendations while TMDB is unreachable, and
    /// the Stream that is playing so it can start again next time.
    public func upsertWatchProgress(
        _ progress: WatchProgress,
        title: Title? = nil,
        stream: RememberedStream? = nil
    ) async throws {
        try await ensureBootstrapped()
        guard profiles.contains(where: { $0.id == progress.profileID }) else {
            throw ProfileManagerError.profileNotFound
        }
        try await mutateProfileState(profileID: progress.profileID) { state in
            if let index = state.watchProgress.firstIndex(where: { $0.id == progress.id }) {
                state.watchProgress[index] = progress
            } else {
                state.watchProgress.append(progress)
            }
            if let title { state.rememberWatched(title) }
            if let stream { state.remember(stream) }
        }
    }

    /// The Stream the active Profile would expect to start again.
    public func rememberedStream(for title: Title, episode: Episode?) -> RememberedStream? {
        guard let activeProfileID else { return nil }
        return profileStates[activeProfileID]?.rememberedStream(
            titleID: title.id,
            episodeID: episode?.id
        )
    }

    /// Device-wide Downloads are shared across Profiles, so finding a Stream
    /// again checks the active Profile first and then any other Profile.
    public func rememberedStreamAnyProfile(for title: Title, episode: Episode?) -> RememberedStream? {
        if let active = rememberedStream(for: title, episode: episode) {
            return active
        }
        for state in profileStates.values {
            if let remembered = state.rememberedStream(titleID: title.id, episodeID: episode?.id) {
                return remembered
            }
        }
        return nil
    }

    @discardableResult
    public func recordWatchProgress(
        target: WatchTarget,
        positionSeconds: TimeInterval,
        durationSeconds: TimeInterval,
        isCompleted: Bool? = nil
    ) async throws -> WatchProgress {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        let progress = WatchProgress(
            profileID: profileID,
            target: target,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            isCompleted: isCompleted,
            updatedAt: Date()
        )
        try await upsertWatchProgress(progress)
        return progress
    }

    /// Marks what this Watch Progress belongs to as watched to the end.
    public func markWatched(_ progress: WatchProgress) async throws {
        var watched = progress
        watched.positionSeconds = progress.durationSeconds
        watched.isCompleted = true
        watched.updatedAt = Date()
        try await upsertWatchProgress(watched)
    }

    public func removeWatchProgress(target: WatchTarget) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.watchProgress.removeAll { $0.target == target }
        }
    }

    public func watchProgress(for profileID: UUID) -> [WatchProgress] {
        (profileStates[profileID]?.watchProgress ?? [])
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Per-Profile Library

    @discardableResult
    public func addToLibrary(_ title: Title) async throws -> LibraryItem {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        return try await addToLibrary(title, for: profileID)
    }

    /// Adds a Title to a specific Profile's Library, used by per-Profile sync
    /// and background operations that target a non-active Profile.
    @discardableResult
    public func addToLibrary(_ title: Title, for profileID: UUID) async throws -> LibraryItem {
        try await ensureBootstrapped()
        var result = LibraryItem(profileID: profileID, title: title)
        try await mutateProfileState(profileID: profileID) { state in
            if let index = state.library.firstIndex(where: { $0.title.id == title.id }) {
                var existing = state.library[index]
                existing.title = title
                state.library[index] = existing
                result = existing
            } else {
                state.library.append(result)
            }
        }
        return result
    }

    /// Inserts or replaces a Library item for its owning Profile, preserving
    /// the item's original `addedAt` when merging from a tracker.
    public func upsertLibraryItem(_ item: LibraryItem) async throws {
        try await ensureBootstrapped()
        try await mutateProfileState(profileID: item.profileID) { state in
            if let index = state.library.firstIndex(where: { $0.title.id == item.title.id }) {
                var existing = state.library[index]
                existing.title = item.title
                if let lastOpenedAt = item.lastOpenedAt {
                    existing.lastOpenedAt = lastOpenedAt
                }
                if let note = item.note {
                    existing.note = note
                }
                state.library[index] = existing
            } else {
                state.library.append(item)
            }
        }
    }

    public func removeFromLibrary(titleID: String) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.library.removeAll { $0.title.id == titleID }
        }
    }

    public func library(for profileID: UUID) -> [LibraryItem] {
        profileStates[profileID]?.library ?? []
    }

    // MARK: - Per-Profile Recent Searches

    /// Remembers a query for the active Profile, newest first, without
    /// duplicates (case-insensitive). Stored locally and never sent anywhere.
    public func recordRecentSearch(_ rawQuery: String) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        try await mutateProfileState(profileID: profileID) { state in
            state.recentSearches.removeAll {
                $0.caseInsensitiveCompare(query) == .orderedSame
            }
            state.recentSearches.insert(query, at: 0)
            if state.recentSearches.count > ProfileState.recentSearchLimit {
                state.recentSearches.removeLast(
                    state.recentSearches.count - ProfileState.recentSearchLimit
                )
            }
        }
    }

    /// Removes one recent search from the active Profile.
    public func removeRecentSearch(_ rawQuery: String) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        try await mutateProfileState(profileID: profileID) { state in
            state.recentSearches.removeAll {
                $0.caseInsensitiveCompare(query) == .orderedSame
            }
        }
    }

    /// Removes every recent search from the active Profile.
    public func clearRecentSearches() async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.recentSearches.removeAll()
        }
    }

    /// Takes a next Episode off Home's Continue Watching row. The one after it
    /// shows up again once this one has been watched.
    public func hideNextEpisode(_ id: String) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.hiddenNextEpisodes.removeAll { $0 == id }
            state.hiddenNextEpisodes.append(id)
            if state.hiddenNextEpisodes.count > ProfileState.hiddenNextEpisodeLimit {
                state.hiddenNextEpisodes.removeFirst()
            }
        }
    }

    // MARK: - Per-Profile Recommendations

    /// Recommendation feedback and onboarding state for the active Profile.
    public var recommendationState: ProfileRecommendationState {
        activeProfileState.recommendations
    }

    public func recommendationState(for profileID: UUID) -> ProfileRecommendationState {
        profileStates[profileID]?.recommendations ?? ProfileRecommendationState()
    }

    public func recommendationFeedback(for profileID: UUID) -> [RecommendationFeedback] {
        profileStates[profileID]?.recommendations.feedback ?? []
    }

    /// Records explicit feedback ("Love it", "Not for me", "Not Interested",
    /// or "Mark Watched") for the active Profile. Any previous feedback for
    /// the same kind-aware Title identity is replaced.
    @discardableResult
    public func setRecommendationFeedback(
        _ kind: RecommendationFeedbackKind,
        for title: Title,
        now: Date = Date()
    ) async throws -> RecommendationFeedback {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        let feedback = RecommendationFeedback(kind: kind, title: title, updatedAt: now)
        try await mutateProfileState(profileID: profileID) { state in
            state.recommendations.feedback.removeAll { $0.titleKey == feedback.titleKey }
            state.recommendations.feedback.append(feedback)
            if state.recommendations.onboarding.seededAt == nil {
                state.recommendations.onboarding.seededAt = now
            }
        }
        return feedback
    }

    /// Removes explicit feedback for a Title identity from the active Profile.
    public func clearRecommendationFeedback(for identity: TitleIdentity) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.recommendations.feedback.removeAll { $0.titleKey == identity.key }
        }
    }

    /// Toggles the "Personalized recommendations" switch for the active Profile.
    public func setRecommendationsEnabled(_ isEnabled: Bool) async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.recommendations.onboarding.isEnabled = isEnabled
        }
    }

    /// Dismisses the cold-start "Pick a few you like" card for the active Profile.
    public func dismissRecommendationPicker() async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            state.recommendations.onboarding.isPickerDismissed = true
        }
    }

    /// Clears all learned taste for the active Profile (feedback and
    /// onboarding progress) and removes its derived recommendation caches.
    /// The "Personalized recommendations" switch keeps its current value.
    public func resetRecommendations() async throws {
        try await ensureBootstrapped()
        guard let profileID = activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { state in
            let enabled = state.recommendations.onboarding.isEnabled
            state.recommendations = ProfileRecommendationState(
                feedback: [],
                onboarding: RecommendationOnboardingState(
                    isEnabled: enabled,
                    isPickerDismissed: false,
                    seededAt: nil
                )
            )
        }
        try? await store.deleteRecommendationCache(profileID: profileID)
    }

    // MARK: - Picks from YouTube

    public var picks: PicksState { activeProfileState.picks }

    /// Changes the Picks of one Profile, the active one unless told otherwise.
    public func updatePicks(
        for profileID: UUID? = nil,
        _ change: (inout PicksState) -> Void
    ) async throws {
        try await ensureBootstrapped()
        guard let profileID = profileID ?? activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        try await mutateProfileState(profileID: profileID) { change(&$0.picks) }
    }

    // MARK: - Shared device-wide state

    public func updateSettings(_ settings: AppSettings) async throws {
        try await mutateSharedState { $0.settings = settings }
    }

    public func upsertAddon(_ addon: Addon) async throws {
        try await mutateSharedState { state in
            if let index = state.addons.firstIndex(where: { $0.id == addon.id }) {
                state.addons[index] = addon
            } else {
                state.addons.append(addon)
            }
        }
    }

    public func removeAddon(id: String) async throws {
        try await mutateSharedState { state in
            state.addons.removeAll { $0.id == id }
        }
    }

    public func upsertPlugin(_ plugin: Plugin) async throws {
        try await mutateSharedState { state in
            if let index = state.plugins.firstIndex(where: { $0.id == plugin.id }) {
                state.plugins[index] = plugin
            } else {
                state.plugins.append(plugin)
            }
        }
    }

    public func removePlugin(id: String) async throws {
        try await mutateSharedState { state in
            state.plugins.removeAll { $0.id == id }
        }
    }

    public func upsertPluginRepository(_ repository: PluginRepository) async throws {
        try await mutateSharedState { state in
            if let index = state.pluginRepositories.firstIndex(where: { $0.id == repository.id }) {
                state.pluginRepositories[index] = repository
            } else {
                state.pluginRepositories.append(repository)
            }
        }
    }

    public func removePluginRepository(id: String) async throws {
        try await mutateSharedState { state in
            state.pluginRepositories.removeAll { $0.id == id }
        }
    }

    public func upsertDownload(_ download: DownloadItem) async throws {
        try await mutateSharedState { state in
            if let index = state.downloads.firstIndex(where: { $0.id == download.id }) {
                state.downloads[index] = download
            } else {
                state.downloads.append(download)
            }
        }
    }

    public func removeDownload(id: String) async throws {
        try await mutateSharedState { state in
            state.downloads.removeAll { $0.id == id }
        }
    }

    public func upsertStreamCacheEntry(_ entry: StreamCacheEntry) async throws {
        try await mutateSharedState { state in
            if let index = state.streamCache.firstIndex(where: { $0.id == entry.id }) {
                state.streamCache[index] = entry
            } else {
                state.streamCache.append(entry)
            }
        }
    }

    public func removeStreamCacheEntry(id: String) async throws {
        try await mutateSharedState { state in
            state.streamCache.removeAll { $0.id == id }
        }
    }

    // MARK: - Backup

    public func exportBackup() async throws -> Data {
        try await ensureBootstrapped()
        return try await store.exportBackup()
    }

    public func importBackup(_ data: Data) async throws {
        try await store.importBackup(data)
        try await bootstrap()
    }

    public func importBackup(_ backup: VesperBackup) async throws {
        try await store.importBackup(backup)
        try await bootstrap()
    }

    // MARK: - Mutation helpers

    private func mutateProfileState(
        profileID: UUID,
        _ transform: (inout ProfileState) -> Void
    ) async throws {
        await profileGate.enter()
        defer { profileGate.leave() }
        guard profiles.contains(where: { $0.id == profileID }) else {
            throw ProfileManagerError.profileNotFound
        }
        var state = profileStates[profileID] ?? ProfileState()
        transform(&state)
        try await store.saveProfileState(state, id: profileID)
        profileStates[profileID] = state
    }

    private func mutateSharedState(_ transform: (inout SharedState) -> Void) async throws {
        try await ensureBootstrapped()
        await sharedGate.enter()
        defer { sharedGate.leave() }
        var state = sharedState
        transform(&state)
        try await store.saveSharedState(state)
        sharedState = state
    }
}

/// Lets one change finish saving before the next one reads, so that two at the
/// same time never undo each other.
@MainActor
private final class SaveGate {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            isBusy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
