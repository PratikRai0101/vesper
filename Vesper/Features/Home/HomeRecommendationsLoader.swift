import Foundation
import Observation

/// Loads and filters the active Profile's recommendation shelves for Home.
/// Keeps the last-good shelves on screen while a quiet refresh runs.
@MainActor
@Observable
final class HomeRecommendationsLoader {
    private(set) var cached: CachedForYouShelves?
    private(set) var shelves: [ForYouShelf] = []
    private(set) var nextUp: [NextUpItem] = []
    private(set) var rankedPool: [RankedTitle] = []
    /// Recommender picks for a cold-start Profile (no shelves yet).
    private(set) var pickerSuggestions: [Title] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false

    @ObservationIgnored private var activeToken = UUID()
    @ObservationIgnored private var loadedProfileID: UUID?

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    func reset() {
        activeToken = UUID()
        cached = nil
        shelves = []
        nextUp = []
        rankedPool = []
        pickerSuggestions = []
        isLoading = false
        hasLoaded = false
        loadedProfileID = nil
    }

    /// Reads the cached shelves for the Profile, then refreshes them only when
    /// the day, Profile state fingerprint or configuration changed.
    func load(
        profileID: UUID?,
        state: ProfileState,
        service: RecommendationService,
        tmdbKey: String,
        tmdbBaseURL: String,
        force: Bool = false
    ) async {
        guard let profileID else {
            reset()
            hasLoaded = true
            return
        }
        if loadedProfileID != profileID {
            cached = nil
            shelves = []
            nextUp = []
            rankedPool = []
            pickerSuggestions = []
            loadedProfileID = profileID
        }
        guard state.recommendations.onboarding.isEnabled else {
            cached = nil
            shelves = []
            nextUp = []
            rankedPool = []
            pickerSuggestions = []
            isLoading = false
            hasLoaded = true
            return
        }

        let token = UUID()
        activeToken = token
        let now = service.currentDate()

        if let disk = await service.loadCachedShelves(profileID: profileID) {
            guard token == activeToken, !Task.isCancelled else { return }
            if cached == nil || disk.generatedAt >= (cached?.generatedAt ?? .distantPast) {
                cached = disk
                apply(disk, state: state)
            }
        }
        guard token == activeToken, !Task.isCancelled else { return }

        let today = StableRandom.dayStamp(for: now)
        let fingerprint = RecommendationFingerprint.make(profileID: profileID, state: state)
        let configurationKey = RecommendationFingerprint.configurationKey(
            tmdbKey: tmdbKey.trimmingCharacters(in: .whitespacesAndNewlines),
            tmdbBaseURL: tmdbBaseURL
        )
        if !force,
           let cached,
           cached.profileID == profileID,
           cached.isEnabled,
           cached.schemaVersion == CachedForYouShelves.currentSchemaVersion,
           cached.dayStamp == today,
           cached.fingerprint == fingerprint,
           cached.configurationKey == configurationKey {
            hasLoaded = true
            isLoading = false
            return
        }

        if cached == nil {
            isLoading = true
        }
        let refreshed = await service.refreshShelves(
            profileID: profileID,
            state: state,
            now: now
        )
        guard token == activeToken, !Task.isCancelled else { return }
        if let refreshed {
            cached = refreshed
            apply(refreshed, state: state)
        } else if let cached {
            apply(cached, state: state)
        } else {
            shelves = []
            nextUp = []
            rankedPool = []
            pickerSuggestions = []
        }
        isLoading = false
        hasLoaded = true
    }

    private func apply(_ cached: CachedForYouShelves, state: ProfileState) {
        let exclusions = TasteSignalBuilder.exclusions(from: state)
        let filteredShelves: [ForYouShelf] = cached.shelves.compactMap { shelf in
            let items = shelf.items.filter { item in
                if shelf.kind == .topPicks {
                    return !exclusions.isExcludedFromTopPicks(item.identity)
                }
                return !exclusions.isExcludedFromRecommendations(item.identity)
            }
            guard !items.isEmpty else { return nil }
            var filtered = shelf
            filtered.items = items
            return filtered
        }
        shelves = filteredShelves
        nextUp = cached.nextUp.filter { item in
            !state.recommendations.feedback.contains {
                $0.titleKey == item.identity.key && $0.kind == .dismissed
            }
        }
        var seen = Set<String>()
        var pool: [RankedTitle] = []
        for shelf in filteredShelves {
            for item in shelf.items where seen.insert(item.identity.key).inserted {
                pool.append(item)
            }
        }
        rankedPool = pool
        pickerSuggestions = cached.pickerSuggestions.filter { title in
            let identity = TitleIdentity(title: title)
            return !exclusions.isExcludedFromRecommendations(identity)
                && !exclusions.library.contains(identity)
        }
    }
}
