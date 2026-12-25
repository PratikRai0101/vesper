import Foundation

enum WelcomeStep: Int, CaseIterable {
    case hello
    case filmInformation
    case sources
    case favourites
}

/// Whether the first-launch steps show, and where they were left.
enum WelcomeRules {
    static let finishedKey = "vesper.welcome.finished"
    static let stepKey = "vesper.welcome.step"

    /// What is already on this iPad. Anything at all means Vesper is in use,
    /// so an update never sends someone back to the beginning.
    struct Contents: Equatable {
        var hasFilmKey = false
        var hasSources = false
        var hasTitles = false
        var profileCount = 1

        var isEmpty: Bool { !hasFilmKey && !hasSources && !hasTitles && profileCount <= 1 }
    }

    /// The step to open, or nil to go straight to Home.
    static func start(isFinished: Bool, savedStep: Int?, contents: Contents) -> WelcomeStep? {
        guard !isFinished else { return nil }
        if let savedStep, savedStep > 0, let step = WelcomeStep(rawValue: savedStep) { return step }
        return contents.isEmpty ? .hello : nil
    }

    @MainActor
    static func start(for manager: ProfileManager, defaults: UserDefaults = .standard) -> WelcomeStep? {
        start(
            isFinished: defaults.bool(forKey: finishedKey),
            savedStep: defaults.object(forKey: stepKey) as? Int,
            contents: Contents(
                hasFilmKey: !manager.settings.tmdbAPIKey.isEmpty,
                hasSources: !(manager.addons.isEmpty && manager.plugins.isEmpty && manager.pluginRepositories.isEmpty),
                hasTitles: !(manager.library.isEmpty && manager.watchProgress.isEmpty && manager.downloads.isEmpty),
                profileCount: manager.profiles.count
            )
        )
    }

    static func save(_ step: WelcomeStep, defaults: UserDefaults = .standard) {
        defaults.set(step.rawValue, forKey: stepKey)
    }

    static func finish(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: finishedKey)
        defaults.removeObject(forKey: stepKey)
    }
}

/// The films and series offered in "Pick three you love".
enum WelcomePicks {
    static let wanted = 3

    /// One from each list in turn, so the row isn't all new films or all
    /// series. Titles without a poster can't be recognised, so they stay out.
    static func mix(_ lists: [[Title]], limit: Int = 24) -> [Title] {
        var seen = Set<String>()
        var result: [Title] = []
        for place in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where place < list.count {
                let title = list[place]
                guard title.posterPath?.isEmpty == false, seen.insert(title.id).inserted else { continue }
                result.append(title)
                if result.count == limit { return result }
            }
        }
        return result
    }

    static func countText(_ picked: Int) -> String {
        picked <= wanted ? "\(picked) of \(wanted) picked" : "\(picked) picked"
    }

    @MainActor
    static func load(from container: AppContainer) async -> [Title] {
        if !container.profileManager.settings.tmdbAPIKey.isEmpty {
            let tmdb = container.tmdbClient
            async let loved = try? tmdb.topRated(kind: .movie)
            async let popular = try? tmdb.popular(kind: .movie)
            async let series = try? tmdb.topRated(kind: .series)
            let mixed = mix([await loved ?? [], await popular ?? [], await series ?? []])
            if !mixed.isEmpty { return mixed }
        }
        guard let shelves = try? await container.cinemetaClient.homeShelves() else { return [] }
        return mix([shelves.movies, shelves.series])
    }

    @MainActor
    static func search(_ query: String, in container: AppContainer) async -> [Title] {
        var found: [Title] = []
        if !container.profileManager.settings.tmdbAPIKey.isEmpty {
            found = (try? await container.tmdbClient.search(query: query)) ?? []
        }
        if found.isEmpty {
            found = (try? await container.cinemetaClient.search(query: query)) ?? []
        }
        return mix([found])
    }
}
