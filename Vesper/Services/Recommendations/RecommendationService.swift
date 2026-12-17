import Foundation

public enum RecommendationServiceError: Error, Equatable {
    case timeout
}

/// Remembers that TMDB is unreachable so one refresh does not wait for a
/// timeout on every Title.
private actor TMDBReachability {
    private var unreachableUntil: ContinuousClock.Instant?

    var isAvailable: Bool {
        guard let unreachableUntil else { return true }
        return ContinuousClock.now >= unreachableUntil
    }

    func recordSuccess() { unreachableUntil = nil }

    func recordFailure(_ error: Error, cooldown: TimeInterval) {
        let isUnreachable: Bool
        switch error {
        case is URLError, RecommendationServiceError.timeout, TMDBError.unreachable:
            isUnreachable = !Task.isCancelled
        default:
            isUnreachable = false
        }
        if isUnreachable {
            unreachableUntil = ContinuousClock.now + .seconds(cooldown)
        }
    }
}

/// On-device, per-Profile recommendation service. Scoring lives in the pure
/// `TasteProfileBuilder`, `RecommendationRanker`, `ShelfComposer`, and
/// `LibraryIntelligence` types; this type only fetches candidates/metadata,
/// caches derived features per Profile, and composes the final shelves.
public struct RecommendationService: Sendable {
    public static let shelvesCacheName = "shelves.json"
    public static let featuresCacheName = "features.json"
    public static let airingCacheName = "airing.json"

    public let config: RecommendationConfiguration
    public let store: LocalStore
    public let tmdbClient: TMDBClient
    public let cinemetaClient: CinemetaFallbackClient
    private let tmdbKeyProvider: @Sendable () -> String
    private let nowProvider: @Sendable () -> Date
    private let reachability = TMDBReachability()

    public init(
        store: LocalStore,
        tmdbClient: TMDBClient,
        cinemetaClient: CinemetaFallbackClient,
        config: RecommendationConfiguration = .default,
        tmdbKeyProvider: @escaping @Sendable () -> String,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.config = config
        self.store = store
        self.tmdbClient = tmdbClient
        self.cinemetaClient = cinemetaClient
        self.tmdbKeyProvider = tmdbKeyProvider
        self.nowProvider = nowProvider
    }

    public func currentDate() -> Date {
        nowProvider()
    }

    // MARK: - Shelves cache

    public func loadCachedShelves(profileID: UUID) async -> CachedForYouShelves? {
        guard let cached = try? await store.loadRecommendationCache(
            CachedForYouShelves.self,
            name: Self.shelvesCacheName,
            profileID: profileID
        ) else {
            return nil
        }
        guard cached.schemaVersion == CachedForYouShelves.currentSchemaVersion,
              cached.profileID == profileID else {
            return nil
        }
        return cached
    }

    /// Rebuilds personalized shelves for one Profile and persists them.
    /// Returns nil when candidate fetching failed completely so the UI can
    /// keep last-good cached shelves or hide the section without a spinner.
    public func refreshShelves(
        profileID: UUID,
        state: ProfileState,
        now explicitNow: Date? = nil
    ) async -> CachedForYouShelves? {
        let now = explicitNow ?? nowProvider()
        let tmdbKey = normalizedTMDBKey()
        let onboarding = state.recommendations.onboarding
        let dayStamp = StableRandom.dayStamp(for: now)
        let fingerprint = RecommendationFingerprint.make(profileID: profileID, state: state)
        let configurationKey = RecommendationFingerprint.configurationKey(
            tmdbKey: tmdbKey,
            tmdbBaseURL: tmdbClient.baseURL.absoluteString
        )

        if !onboarding.isEnabled {
            let disabled = CachedForYouShelves(
                profileID: profileID,
                generatedAt: now,
                dayStamp: dayStamp,
                fingerprint: fingerprint,
                signalCount: 0,
                isColdStart: true,
                isPickerDismissed: onboarding.isPickerDismissed,
                isEnabled: false,
                candidateSource: nil,
                configurationKey: configurationKey,
                nextUp: [],
                shelves: [],
                pickerSuggestions: []
            )
            try? await store.saveRecommendationCache(
                disabled,
                name: Self.shelvesCacheName,
                profileID: profileID
            )
            return disabled
        }

        let signals = TasteSignalBuilder.signals(from: state, now: now, config: config)
        let snapshots = Self.snapshotTitles(from: state)
        let featureRequests = Self.featureRequests(from: signals, snapshots: snapshots)
        var featureResolution = await resolveFeatures(
            requests: featureRequests,
            profileID: profileID,
            tmdbKey: tmdbKey,
            now: now
        )
        // Keep the snapshot Titles available for Library/Next Up even when
        // enrichment failed for an identity.
        for (key, title) in snapshots where featureResolution.titlesByKey[key] == nil {
            featureResolution.titlesByKey[key] = title
        }

        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: featureResolution.featuresByKey,
            now: now,
            config: config
        )
        var exclusions = TasteSignalBuilder.exclusions(from: state)

        // Resolve series airing data (cached per Profile) for Next Up and
        // Library status, then compute Next Up.
        var airingCache = await loadAiringCache(profileID: profileID)
        var airingChanged = false
        let nextUp = await computeNextUp(
            state: state,
            titlesByKey: featureResolution.titlesByKey,
            snapshots: snapshots,
            profileID: profileID,
            airingCache: &airingCache,
            airingChanged: &airingChanged,
            tmdbKey: tmdbKey,
            now: now
        )
        if airingChanged {
            try? await store.saveRecommendationCache(
                airingCache,
                name: Self.airingCacheName,
                profileID: profileID
            )
        }

        let candidateResult = await fetchCandidates(
            profile: profile,
            featuresByKey: featureResolution.featuresByKey,
            exclusions: exclusions,
            state: state,
            tmdbKey: tmdbKey,
            now: now
        )
        guard let candidateResult else {
            return nil
        }
        Self.extend(&exclusions, knownTitles: featureResolution.titlesByKey, candidates: candidateResult.candidates)

        let airingInfoByKey = Dictionary(
            uniqueKeysWithValues: airingCache.entries.map { key, entry in
                (
                    key,
                    NextUpPlanner.airingInfo(
                        episodes: entry.episodes,
                        now: now,
                        fetchedAt: entry.info.fetchedAt
                    )
                )
            }
        )

        let shelves = ShelfComposer.compose(
            ShelfComposer.Input(
                profile: profile,
                candidates: candidateResult.candidates,
                profileState: state,
                exclusions: exclusions,
                airingByKey: airingInfoByKey,
                libraryFeatures: featureResolution.featuresByKey,
                now: now,
                daySeed: StableRandom.dailySeed(profileID: profileID, date: now),
                config: config
            )
        )

        let isColdStart = profile.isColdStart(threshold: config.coldStartSignalThreshold)
        let pickerSuggestions: [Title]
        if isColdStart && !onboarding.isPickerDismissed {
            pickerSuggestions = buildPickerSuggestions(
                candidates: candidateResult.candidates,
                profile: profile,
                exclusions: exclusions,
                now: now
            )
        } else {
            pickerSuggestions = []
        }

        let cached = CachedForYouShelves(
            profileID: profileID,
            generatedAt: now,
            dayStamp: dayStamp,
            fingerprint: fingerprint,
            signalCount: profile.signalCount,
            isColdStart: isColdStart,
            isPickerDismissed: onboarding.isPickerDismissed,
            isEnabled: onboarding.isEnabled,
            candidateSource: candidateResult.source,
            configurationKey: configurationKey,
            nextUp: nextUp,
            shelves: shelves,
            pickerSuggestions: pickerSuggestions
        )
        try? await store.saveRecommendationCache(
            cached,
            name: Self.shelvesCacheName,
            profileID: profileID
        )
        return cached
    }

    // MARK: - More Like This

    /// Ranked Titles similar to `title` for the Title detail "More Like This"
    /// shelf. Uses TMDB recommendations/similar/discover, falling back to
    /// Cinemeta genre catalogs when TMDB is missing or unreachable.
    public func moreLikeThis(
        for title: Title,
        profileID: UUID,
        profileState: ProfileState,
        now explicitNow: Date? = nil
    ) async -> [RankedTitle] {
        let now = explicitNow ?? nowProvider()
        let tmdbKey = normalizedTMDBKey()
        let identity = TitleIdentity(title: title)
        let key = identity.key

        let resolution = await resolveFeatures(
            requests: [FeatureRequestIdentity(identity: identity, snapshot: title)],
            profileID: profileID,
            tmdbKey: tmdbKey,
            now: now
        )
        let titleFeatures = resolution.featuresByKey[key] ?? TitleTasteFeatures.base(from: title)

        let signal = TasteSignal(
            identity: identity,
            kind: .liked,
            baseWeight: 1.0,
            recencyDate: now,
            titleSnapshot: title
        )
        let profile = TasteProfileBuilder.build(
            signals: [signal],
            featuresByKey: [key: titleFeatures],
            now: now,
            config: config
        )

        var candidates: [RecommendationCandidate] = []
        if !tmdbKey.isEmpty, title.tmdbID > 0, await reachability.isAvailable {
            let tmdbCandidates = await fetchTMDBMoreLike(
                title: title,
                identity: identity,
                features: titleFeatures,
                tmdbKey: tmdbKey
            )
            if !tmdbCandidates.isEmpty {
                candidates = tmdbCandidates
            }
        }
        if candidates.isEmpty {
            candidates = await fetchCinemetaMoreLike(
                title: title,
                identity: identity,
                features: titleFeatures
            )
        }
        guard !candidates.isEmpty else { return [] }

        var exclusions = TasteSignalBuilder.exclusions(from: profileState)
        exclusions.watchedOrInProgress.insert(identity)
        Self.extend(&exclusions, knownTitles: Self.snapshotTitles(from: profileState), candidates: candidates)

        let ranked = RecommendationRanker.rank(
            candidates: candidates,
            profile: profile,
            excluded: exclusions,
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: now),
            now: now,
            limit: 12,
            config: config
        )
        return ranked.map { candidate in
            let features = candidate.candidate.features
            return RankedTitle(
                identity: features.identity,
                title: features.title,
                features: features,
                score: candidate.score,
                featureSimilarity: candidate.featureSimilarity,
                negativePenalty: candidate.negativePenalty,
                seedAffinity: candidate.seedAffinity,
                ratingQuality: candidate.ratingQuality,
                recency: candidate.recency,
                reason: .moreLike(seedName: title.name),
                sourceSeedKey: candidate.seedKey,
                isExploration: candidate.isExploration
            )
        }
    }

    // MARK: - Airing info & Library helpers

    /// Disk-cached airing summaries, recomputed against `now` so aired counts
    /// stay accurate without any network request.
    public func cachedAiringInfo(
        profileID: UUID,
        now explicitNow: Date? = nil
    ) async -> [String: SeriesAiringInfo] {
        let now = explicitNow ?? nowProvider()
        let cache = await loadAiringCache(profileID: profileID)
        var result: [String: SeriesAiringInfo] = [:]
        for (key, entry) in cache.entries {
            result[key] = NextUpPlanner.airingInfo(
                episodes: entry.episodes,
                now: now,
                fetchedAt: entry.info.fetchedAt
            )
        }
        return result
    }

    /// Loads cached airing info and refreshes up to `maxNewFetches` stale or
    /// missing series entries with limited concurrency. Never throws; failures
    /// leave stale cached values (or unknown) intact.
    public func loadAiringInfo(
        profileID: UUID,
        titles: [Title],
        now explicitNow: Date? = nil,
        maxNewFetches: Int = 24
    ) async -> [String: SeriesAiringInfo] {
        let now = explicitNow ?? nowProvider()
        var cache = await loadAiringCache(profileID: profileID)
        var changed = false
        let requests = Self.uniqueAiringRequests(from: titles)
        let entries = await ensureAirings(
            requests: requests,
            profileID: profileID,
            cache: &cache,
            changed: &changed,
            maxNew: max(0, maxNewFetches),
            tmdbKey: normalizedTMDBKey(),
            now: now
        )
        if changed {
            try? await store.saveRecommendationCache(
                cache,
                name: Self.airingCacheName,
                profileID: profileID
            )
        }
        var result: [String: SeriesAiringInfo] = [:]
        for (key, entry) in entries {
            result[key] = NextUpPlanner.airingInfo(
                episodes: entry.episodes,
                now: now,
                fetchedAt: entry.info.fetchedAt
            )
        }
        return result
    }

    /// Best-match scores for Library Titles computed from the cached taste
    /// profile + local metadata only (no network). Runs off the main actor.
    public func bestMatchScores(
        profileID: UUID,
        state: ProfileState,
        now explicitNow: Date? = nil
    ) async -> [String: Double] {
        let now = explicitNow ?? nowProvider()
        let signals = TasteSignalBuilder.signals(from: state, now: now, config: config)
        guard !signals.isEmpty else { return [:] }
        let snapshots = Self.snapshotTitles(from: state)
        let featureCache = await loadFeatureCache(profileID: profileID)
        var featuresByKey: [String: TitleTasteFeatures] = [:]
        for (key, snapshot) in snapshots {
            if let cached = featureCache.entries[key],
               now.timeIntervalSince(cached.fetchedAt) < config.featureCacheTTL,
               now.timeIntervalSince(cached.fetchedAt) >= 0 {
                featuresByKey[key] = cached.features
            } else {
                featuresByKey[key] = TitleTasteFeatures.base(from: snapshot)
            }
        }
        for signal in signals where featuresByKey[signal.identity.key] == nil {
            if let snapshot = signal.titleSnapshot {
                featuresByKey[signal.identity.key] = TitleTasteFeatures.base(from: snapshot)
            } else if let cached = featureCache.entries[signal.identity.key],
                      now.timeIntervalSince(cached.fetchedAt) < config.featureCacheTTL {
                featuresByKey[signal.identity.key] = cached.features
            }
        }
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: featuresByKey,
            now: now,
            config: config
        )
        return LibraryIntelligence.bestMatchScores(
            items: state.library,
            profile: profile,
            featuresByKey: featuresByKey,
            now: now,
            config: config
        )
    }

    // MARK: - Local snapshots

    static func snapshotTitles(from state: ProfileState) -> [String: Title] {
        var snapshots: [String: Title] = [:]
        for title in state.watchedTitles {
            snapshots[TitleIdentity(title: title).key] = title
        }
        for item in state.library {
            snapshots[TitleIdentity(title: item.title).key] = item.title
        }
        for feedback in state.recommendations.feedback {
            guard let title = feedback.title else { continue }
            let key = feedback.titleKey
            if let existing = snapshots[key] {
                if existing.imdbID == nil, title.imdbID != nil {
                    snapshots[key] = title
                }
            } else {
                snapshots[key] = title
            }
        }
        return snapshots
    }

    private static func featureRequests(
        from signals: [TasteSignal],
        snapshots: [String: Title]
    ) -> [FeatureRequestIdentity] {
        struct Builder {
            var identity: TitleIdentity
            var snapshot: Title?
        }
        var builders: [String: Builder] = [:]
        var strength: [String: Double] = [:]
        for signal in signals {
            let key = signal.identity.key
            strength[key, default: 0] += abs(signal.baseWeight)
            let snapshot = signal.titleSnapshot ?? builders[key]?.snapshot ?? snapshots[key]
            let imdbID = signal.identity.imdbID
                ?? snapshot?.imdbID
                ?? builders[key]?.identity.imdbID
            let identity = TitleIdentity(
                kind: signal.identity.kind,
                tmdbID: signal.identity.tmdbID,
                imdbID: imdbID
            )
            if var existing = builders[key] {
                existing.identity = TitleIdentity(
                    kind: existing.identity.kind,
                    tmdbID: existing.identity.tmdbID,
                    imdbID: existing.identity.imdbID ?? identity.imdbID
                )
                if existing.snapshot == nil {
                    existing.snapshot = snapshot
                } else if let existingSnapshot = existing.snapshot,
                          existingSnapshot.imdbID == nil,
                          snapshot?.imdbID != nil {
                    existing.snapshot = snapshot
                }
                builders[key] = existing
            } else {
                builders[key] = Builder(identity: identity, snapshot: snapshot)
            }
        }
        return builders
            .sorted { lhs, rhs in
                let left = strength[lhs.key] ?? 0
                let right = strength[rhs.key] ?? 0
                if left != right { return left > right }
                return lhs.key < rhs.key
            }
            .map { FeatureRequestIdentity(identity: $0.value.identity, snapshot: $0.value.snapshot) }
    }

    // MARK: - Feature resolution & cache

    private struct FeatureRequestIdentity: Sendable {
        let identity: TitleIdentity
        let snapshot: Title?
    }

    private struct ResolvedFeatureResult: Sendable {
        let key: String
        let cached: CachedTasteFeature?
        let fallback: TitleTasteFeatures?
        let title: Title?
    }

    private struct FeatureResolution {
        var featuresByKey: [String: TitleTasteFeatures]
        var titlesByKey: [String: Title]
    }

    private func loadFeatureCache(profileID: UUID) async -> TasteFeatureCacheFile {
        (try? await store.loadRecommendationCache(
            TasteFeatureCacheFile.self,
            name: Self.featuresCacheName,
            profileID: profileID
        )) ?? TasteFeatureCacheFile()
    }

    private func resolveFeatures(
        requests: [FeatureRequestIdentity],
        profileID: UUID,
        tmdbKey: String,
        now: Date
    ) async -> FeatureResolution {
        var cacheFile = await loadFeatureCache(profileID: profileID)
        var featuresByKey: [String: TitleTasteFeatures] = [:]
        var titlesByKey: [String: Title] = [:]
        var pending: [FeatureRequestIdentity] = []

        for request in requests {
            let key = request.identity.key
            if let snapshot = request.snapshot {
                titlesByKey[key] = snapshot
            }
            if let cached = cacheFile.entries[key],
               now.timeIntervalSince(cached.fetchedAt) < config.featureCacheTTL,
               now.timeIntervalSince(cached.fetchedAt) >= 0 {
                featuresByKey[key] = cached.features
                titlesByKey[key] = cached.features.title
            } else {
                if let snapshot = request.snapshot {
                    featuresByKey[key] = TitleTasteFeatures.base(from: snapshot)
                }
                if pending.count < config.maxFeatureLookupsPerRefresh {
                    pending.append(request)
                }
            }
        }

        guard !pending.isEmpty else {
            return FeatureResolution(featuresByKey: featuresByKey, titlesByKey: titlesByKey)
        }

        let service = self
        let timeout = config.tmdbRequestTimeout
        let operations: [@Sendable () async -> ResolvedFeatureResult] = pending.map { request in
            {
                await service.resolveFeature(
                    request: request,
                    tmdbKey: tmdbKey,
                    timeout: timeout,
                    now: now
                )
            }
        }
        let results = await withLimitedConcurrency(
            limit: max(1, config.maxRequestsInFlight),
            operations: operations
        )
        var changed = false
        for result in results {
            if let cached = result.cached {
                cacheFile.entries[result.key] = cached
                featuresByKey[result.key] = cached.features
                titlesByKey[result.key] = cached.features.title
                changed = true
            } else if let fallback = result.fallback {
                featuresByKey[result.key] = fallback
                if let title = result.title {
                    titlesByKey[result.key] = title
                }
            }
        }
        // Bound the cache: keep entries reused within the TTL window.
        let staleKeys = cacheFile.entries
            .filter { now.timeIntervalSince($0.value.fetchedAt) > config.featureCacheTTL * 2 }
            .map(\.key)
        for key in staleKeys {
            cacheFile.entries.removeValue(forKey: key)
            changed = true
        }
        if changed {
            try? await store.saveRecommendationCache(
                cacheFile,
                name: Self.featuresCacheName,
                profileID: profileID
            )
        }
        return FeatureResolution(featuresByKey: featuresByKey, titlesByKey: titlesByKey)
    }

    private func resolveFeature(
        request: FeatureRequestIdentity,
        tmdbKey: String,
        timeout: TimeInterval,
        now: Date
    ) async -> ResolvedFeatureResult {
        let identity = request.identity
        let snapshot = request.snapshot
        let key = identity.key

        if !tmdbKey.isEmpty, identity.tmdbID > 0, await reachability.isAvailable {
            do {
                let client = tmdbClient
                let kind = identity.kind
                let tmdbID = identity.tmdbID
                let metadata = try await withTimeout(timeout) {
                    try await client.tasteMetadata(tmdbID: tmdbID, kind: kind)
                }
                await reachability.recordSuccess()
                var title = metadata.title
                if title.imdbID == nil {
                    title.externalIDs.imdbID = snapshot?.imdbID ?? identity.imdbID
                }
                let feature = Self.makeFeature(title: title, metadata: metadata)
                return ResolvedFeatureResult(
                    key: key,
                    cached: CachedTasteFeature(features: feature, source: "tmdb", fetchedAt: now),
                    fallback: nil,
                    title: title
                )
            } catch {
                await reachability.recordFailure(error, cooldown: config.tmdbUnreachableCooldown)
                // Fall through to Cinemeta/local features.
            }
        }

        let imdbID = (snapshot?.imdbID ?? identity.imdbID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let imdbID, !imdbID.isEmpty {
            do {
                let client = cinemetaClient
                let kind = identity.kind
                let meta = try await withTimeout(timeout) {
                    try await client.stremioClient.fetchMeta(
                        addon: CinemetaFallbackClient.addon,
                        type: kind == .movie ? "movie" : "series",
                        id: imdbID
                    )
                }
                if let meta {
                    let cinemetaTitle = cinemetaClient.title(
                        from: meta,
                        kindHint: identity.kind,
                        explicitIMDbID: imdbID
                    )
                    var title = snapshot ?? cinemetaTitle
                    if title.imdbID == nil {
                        title.externalIDs.imdbID = imdbID
                    }
                    var people = meta.cast.prefix(8).map { TasteTerm(name: $0) }
                    people.append(contentsOf: meta.director.map { TasteTerm(name: $0) })
                    let genres = cinemetaTitle.genres.isEmpty ? title.genres : cinemetaTitle.genres
                    let feature = TitleTasteFeatures(
                        title: title,
                        genres: genres,
                        keywords: [],
                        people: people,
                        originalLanguage: nil,
                        releaseYear: TitleTasteFeatures.year(from: title.releaseDate)
                            ?? TitleTasteFeatures.year(from: cinemetaTitle.releaseDate),
                        rating: title.rating ?? cinemetaTitle.rating,
                        voteCount: nil,
                        popularity: nil
                    )
                    return ResolvedFeatureResult(
                        key: key,
                        cached: CachedTasteFeature(features: feature, source: "cinemeta", fetchedAt: now),
                        fallback: nil,
                        title: title
                    )
                }
            } catch {
                // Fall through to local snapshot features.
            }
        }

        if let snapshot {
            var title = snapshot
            if title.imdbID == nil {
                title.externalIDs.imdbID = identity.imdbID
            }
            return ResolvedFeatureResult(
                key: key,
                cached: nil,
                fallback: TitleTasteFeatures.base(from: title),
                title: title
            )
        }
        return ResolvedFeatureResult(key: key, cached: nil, fallback: nil, title: nil)
    }

    private static func makeFeature(
        title: Title,
        metadata: TMDBTasteMetadata
    ) -> TitleTasteFeatures {
        TitleTasteFeatures(
            title: title,
            genres: title.genres.isEmpty ? metadata.title.genres : title.genres,
            keywords: metadata.keywords.map { TasteTerm(id: $0.id, name: $0.name) },
            people: metadata.people.map { TasteTerm(id: $0.id, name: $0.name) },
            originalLanguage: metadata.originalLanguage,
            releaseYear: TitleTasteFeatures.year(from: title.releaseDate),
            rating: title.rating ?? metadata.title.rating,
            voteCount: metadata.voteCount,
            popularity: metadata.popularity
        )
    }

    // MARK: - Next Up

    private struct AiringRequest: Sendable {
        let key: String
        let title: Title
        let identity: TitleIdentity
    }

    private static func uniqueAiringRequests(from titles: [Title]) -> [AiringRequest] {
        var seen = Set<String>()
        var result: [AiringRequest] = []
        for title in titles where title.kind == .series {
            let identity = TitleIdentity(title: title)
            guard seen.insert(identity.key).inserted else { continue }
            result.append(AiringRequest(key: identity.key, title: title, identity: identity))
        }
        return result
    }

    private func loadAiringCache(profileID: UUID) async -> AiringCacheFile {
        (try? await store.loadRecommendationCache(
            AiringCacheFile.self,
            name: Self.airingCacheName,
            profileID: profileID
        )) ?? AiringCacheFile()
    }

    private func computeNextUp(
        state: ProfileState,
        titlesByKey: [String: Title],
        snapshots: [String: Title],
        profileID: UUID,
        airingCache: inout AiringCacheFile,
        airingChanged: inout Bool,
        tmdbKey: String,
        now: Date
    ) async -> [NextUpItem] {
        var recordsBySeries: [String: [WatchProgress]] = [:]
        var identitiesByKey: [String: TitleIdentity] = [:]
        for record in state.watchProgress {
            guard let identity = TasteSignalBuilder.progressIdentity(
                for: record.target,
                snapshotIndex: snapshots
            ), identity.kind == .series else {
                continue
            }
            guard case .episode(_, let season, _) = record.target, season >= 1 else {
                continue
            }
            recordsBySeries[identity.key, default: []].append(record)
            identitiesByKey[identity.key] = identity
        }
        guard !recordsBySeries.isEmpty else { return [] }

        var requests: [AiringRequest] = []
        for (key, records) in recordsBySeries {
            guard let last = records.max(by: { lhs, rhs in
                let left = Self.episodeNumber(lhs.target)
                let right = Self.episodeNumber(rhs.target)
                if left.season != right.season { return left.season < right.season }
                if left.episode != right.episode { return left.episode < right.episode }
                return lhs.updatedAt < rhs.updatedAt
            }), last.isCompleted else {
                continue
            }
            guard var title = titlesByKey[key] ?? snapshots[key] else { continue }
            let identity = identitiesByKey[key] ?? TitleIdentity(title: title)
            if title.imdbID == nil, let imdbID = identity.imdbID {
                title.externalIDs.imdbID = imdbID
            }
            requests.append(
                AiringRequest(
                    key: key,
                    title: title,
                    identity: TitleIdentity(kind: .series, tmdbID: title.tmdbID, imdbID: title.imdbID ?? identity.imdbID)
                )
            )
        }
        guard !requests.isEmpty else { return [] }
        requests.sort { $0.key < $1.key }

        let entries = await ensureAirings(
            requests: requests,
            profileID: profileID,
            cache: &airingCache,
            changed: &airingChanged,
            maxNew: requests.count,
            tmdbKey: tmdbKey,
            now: now
        )
        var episodesBySeries: [String: [NextUpEpisode]] = [:]
        var seriesTitles: [String: Title] = [:]
        for request in requests {
            guard let entry = entries[request.key], !entry.episodes.isEmpty else { continue }
            episodesBySeries[request.key] = entry.episodes
            seriesTitles[request.key] = request.title
        }
        guard !episodesBySeries.isEmpty else { return [] }
        return NextUpPlanner.nextUp(
            profileState: state,
            episodesBySeries: episodesBySeries,
            seriesTitles: seriesTitles,
            now: now
        )
    }

    private static func episodeNumber(_ target: WatchTarget) -> (season: Int, episode: Int) {
        guard case .episode(_, let season, let episode) = target else { return (0, 0) }
        return (season, episode)
    }

    private func ensureAirings(
        requests: [AiringRequest],
        profileID: UUID,
        cache: inout AiringCacheFile,
        changed: inout Bool,
        maxNew: Int,
        tmdbKey: String,
        now: Date
    ) async -> [String: CachedSeriesEpisodes] {
        var result: [String: CachedSeriesEpisodes] = [:]
        var toFetch: [AiringRequest] = []
        for request in requests {
            if let entry = cache.entries[request.key],
               now.timeIntervalSince(entry.info.fetchedAt) < config.airingCacheTTL,
               now.timeIntervalSince(entry.info.fetchedAt) >= 0 {
                result[request.key] = entry
            } else if toFetch.count < maxNew {
                toFetch.append(request)
            } else if let stale = cache.entries[request.key] {
                result[request.key] = stale
            }
        }
        guard !toFetch.isEmpty else { return result }

        let service = self
        let timeout = config.tmdbRequestTimeout
        let operations: [@Sendable () async -> (String, CachedSeriesEpisodes?)] = toFetch.map { request in
            {
                let entry = await service.fetchSeriesEpisodes(
                    title: request.title,
                    identity: request.identity,
                    tmdbKey: tmdbKey,
                    timeout: timeout,
                    now: now
                )
                return (request.key, entry)
            }
        }
        let fetched = await withLimitedConcurrency(
            limit: max(1, config.maxRequestsInFlight),
            operations: operations
        )
        for (key, entry) in fetched {
            if let entry {
                cache.entries[key] = entry
                result[key] = entry
                changed = true
            } else if let stale = cache.entries[key] {
                result[key] = stale
            }
        }
        return result
    }

    private func fetchSeriesEpisodes(
        title: Title,
        identity: TitleIdentity,
        tmdbKey: String,
        timeout: TimeInterval,
        now: Date
    ) async -> CachedSeriesEpisodes? {
        if !tmdbKey.isEmpty, title.tmdbID > 0, await reachability.isAvailable {
            do {
                let client = tmdbClient
                let tmdbID = title.tmdbID
                let details = try await withTimeout(timeout) {
                    try await client.titleDetails(tmdbID: tmdbID, kind: .series)
                }
                var seasonNumbers = details.seasons
                    .map(\.seasonNumber)
                    .filter { $0 >= 1 }
                if seasonNumbers.isEmpty {
                    let count = details.title.numberOfSeasons ?? title.numberOfSeasons ?? 0
                    if count > 0 {
                        seasonNumbers = Array(1...count)
                    }
                }
                if !seasonNumbers.isEmpty {
                    let service = self
                    let operations: [@Sendable () async -> [Episode]] = seasonNumbers.map { number in
                        {
                            (try? await service.withTimeout(timeout) {
                                try await client.seasonEpisodes(tmdbID: tmdbID, seasonNumber: number)
                            }) ?? []
                        }
                    }
                    let lists = await withLimitedConcurrency(
                        limit: max(1, config.maxRequestsInFlight),
                        operations: operations
                    )
                    let episodes = lists
                        .flatMap { $0 }
                        .filter { $0.seasonNumber >= 1 }
                        .map { NextUpEpisode(episode: $0) }
                    if !episodes.isEmpty {
                        let info = NextUpPlanner.airingInfo(
                            episodes: episodes,
                            now: now,
                            fetchedAt: now
                        )
                        return CachedSeriesEpisodes(info: info, episodes: episodes)
                    }
                }
            } catch {
                await reachability.recordFailure(error, cooldown: config.tmdbUnreachableCooldown)
                // Fall through to Cinemeta.
            }
        }

        let imdbID = (identity.imdbID ?? title.imdbID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let imdbID, !imdbID.isEmpty {
            do {
                let client = cinemetaClient
                let meta = try await withTimeout(timeout) {
                    try await client.stremioClient.fetchMeta(
                        addon: CinemetaFallbackClient.addon,
                        type: "series",
                        id: imdbID
                    )
                }
                if let meta {
                    let episodes = meta.videos.compactMap { video -> NextUpEpisode? in
                        guard let season = video.season, let episode = video.episode else { return nil }
                        let trimmedName = video.title?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let name = (trimmedName?.isEmpty == false) ? trimmedName! : "Episode \(episode)"
                        return NextUpEpisode(
                            seasonNumber: season,
                            episodeNumber: episode,
                            name: name,
                            overview: video.overview ?? "",
                            stillPath: video.thumbnail?.absoluteString,
                            airDate: LibraryIntelligence.parseDay(video.released),
                            airDateText: video.released
                        )
                    }
                    if !episodes.isEmpty {
                        let info = NextUpPlanner.airingInfo(
                            episodes: episodes,
                            now: now,
                            fetchedAt: now
                        )
                        return CachedSeriesEpisodes(info: info, episodes: episodes)
                    }
                }
            } catch {
                // Give up; caller keeps stale cache or shows unknown airing.
            }
        }
        return nil
    }

    // MARK: - Candidate fetching

    /// TMDB and Cinemeta give the same Title different IDs, and an IMDb ID is
    /// not always known. Matching name, kind, and year keeps a Title watched
    /// through one source from being recommended by the other.
    private static func extend(
        _ exclusions: inout RecommendationExclusions,
        knownTitles: [String: Title],
        candidates: [RecommendationCandidate]
    ) {
        func nameKey(_ title: Title) -> String? {
            guard let year = TitleTasteFeatures.year(from: title.releaseDate) else { return nil }
            return "\(title.kind.rawValue)|\(title.name.lowercased())|\(year)"
        }
        var known: [String: TitleIdentity] = [:]
        for title in knownTitles.values {
            if let key = nameKey(title) { known[key] = TitleIdentity(title: title) }
        }
        for candidate in candidates {
            guard let key = nameKey(candidate.features.title), let match = known[key] else { continue }
            let identity = candidate.identity
            if exclusions.watchedOrInProgress.contains(match) { exclusions.watchedOrInProgress.insert(identity) }
            if exclusions.dismissed.contains(match) { exclusions.dismissed.insert(identity) }
            if exclusions.disliked.contains(match) { exclusions.disliked.insert(identity) }
            if exclusions.library.contains(match) { exclusions.library.insert(identity) }
            if exclusions.liked.contains(match) { exclusions.liked.insert(identity) }
        }
    }

    private struct CandidateFetchResult: Sendable {
        let source: String
        let candidates: [RecommendationCandidate]
    }

    private struct CinemetaCatalogKey: Hashable, Sendable {
        let kind: TitleKind
        let catalogID: String
        let genre: String?
    }

    private struct TMDBRequest: Sendable {
        let provenance: CandidateProvenance
        let operation: @Sendable () async throws -> [TMDBListEntry]
    }

    private func fetchCandidates(
        profile: TasteProfile,
        featuresByKey: [String: TitleTasteFeatures],
        exclusions: RecommendationExclusions,
        state: ProfileState,
        tmdbKey: String,
        now: Date
    ) async -> CandidateFetchResult? {
        let hasTaste = profile.totalPositiveWeight > 0
            && (!profile.seeds.isEmpty
                || profile.genreAffinities.values.contains(where: { $0 > 0 }))
        if !hasTaste {
            return await fetchExplorationCandidates(tmdbKey: tmdbKey, now: now)
        }

        if !tmdbKey.isEmpty, await reachability.isAvailable {
            if let tmdbResult = await withOptionalTimeout(config.tmdbPhaseTimeout, operation: { [self] in
                await fetchTMDBCandidates(
                    profile: profile,
                    featuresByKey: featuresByKey
                )
            }), !tmdbResult.candidates.isEmpty {
                return tmdbResult
            }
        }
        // Each catalog has its own timeout, so slow ones are skipped without
        // discarding the ones that loaded.
        let cinemetaResult = await fetchCinemetaCandidates(profile: profile, featuresByKey: featuresByKey)
        if !cinemetaResult.candidates.isEmpty {
            return cinemetaResult
        }
        return nil
    }

    private func fetchExplorationCandidates(
        tmdbKey: String,
        now: Date
    ) async -> CandidateFetchResult? {
        if !tmdbKey.isEmpty, await reachability.isAvailable {
            let tmdbResult = await withOptionalTimeout(config.tmdbPhaseTimeout) { [self] in
                await fetchTMDBExplorationCandidates()
            }
            if let tmdbResult, !tmdbResult.candidates.isEmpty {
                return tmdbResult
            }
        }
        let cinemetaResult = await fetchCinemetaExplorationCandidates()
        guard !cinemetaResult.candidates.isEmpty else { return nil }
        return cinemetaResult
    }

    private func fetchTMDBCandidates(
        profile: TasteProfile,
        featuresByKey: [String: TitleTasteFeatures]
    ) async -> CandidateFetchResult {
        let client = tmdbClient
        let config = self.config
        var requests: [TMDBRequest] = []

        // Top seeds: /recommendations and /similar.
        for seed in profile.seeds.prefix(max(0, config.maxSeeds)) where seed.identity.tmdbID > 0 {
            let tmdbID = seed.identity.tmdbID
            let kind = seed.identity.kind
            let seedKey = seed.key
            let seedName = seed.title.name
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(
                    source: .seedRecommendations,
                    seedKey: seedKey,
                    seedName: seedName
                ),
                operation: {
                    try await client.recommendations(tmdbID: tmdbID, kind: kind, page: 1)
                }
            ))
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(
                    source: .seedSimilar,
                    seedKey: seedKey,
                    seedName: seedName
                ),
                operation: {
                    try await client.similar(tmdbID: tmdbID, kind: kind, page: 1)
                }
            ))
        }

        // Discover by top genres (both kinds around the preferred kind).
        let preferredKind = profile.preferredKind ?? .movie
        let otherKind: TitleKind = preferredKind == .movie ? .series : .movie
        for genre in profile.topGenres(limit: 2) {
            for kind in [preferredKind, otherKind] {
                guard let genreID = GenreVocabulary.tmdbID(for: genre.genre, kind: kind) else { continue }
                requests.append(TMDBRequest(
                    provenance: CandidateProvenance(source: .discoverGenre, term: genre.genre),
                    operation: {
                        try await client.discover(
                            kind: kind,
                            genreIDs: [genreID],
                            sortBy: "popularity.desc",
                            voteCountMinimum: 50
                        )
                    }
                ))
            }
        }

        // Discover by top keywords and people (using IDs from resolved features).
        let keywordIDs = Self.termIDsByName(featuresByKey.values.flatMap(\.keywords))
        let peopleIDs = Self.termIDsByName(featuresByKey.values.flatMap(\.people))
        for keyword in profile.topKeywords(limit: 2) {
            guard let id = keywordIDs[keyword.name] else { continue }
            let display = Self.displayTermName(keyword.name, features: featuresByKey.values.flatMap(\.keywords))
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(source: .discoverKeyword, term: display),
                operation: {
                    try await client.discover(
                        kind: preferredKind,
                        keywordIDs: [id],
                        sortBy: "popularity.desc",
                        voteCountMinimum: 50
                    )
                }
            ))
        }
        for person in profile.topPeople(limit: 2) {
            guard let id = peopleIDs[person.name] else { continue }
            let display = Self.displayTermName(person.name, features: featuresByKey.values.flatMap(\.people))
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(source: .discoverPerson, term: display),
                operation: {
                    try await client.discover(
                        kind: preferredKind,
                        personIDs: [id],
                        sortBy: "popularity.desc",
                        voteCountMinimum: 50
                    )
                }
            ))
        }

        // Trending supplies a small exploration share.
        requests.append(TMDBRequest(
            provenance: CandidateProvenance(source: .trending),
            operation: {
                try await client.trendingEntries(kind: nil, page: 1)
            }
        ))

        let candidates = await runTMDBRequests(
            requests,
            timeout: config.tmdbRequestTimeout
        )
        return CandidateFetchResult(source: "tmdb", candidates: candidates)
    }

    private func fetchTMDBExplorationCandidates() async -> CandidateFetchResult {
        let client = tmdbClient
        let requests = [
            TMDBRequest(
                provenance: CandidateProvenance(source: .trending),
                operation: { try await client.trendingEntries(kind: nil, page: 1) }
            )
        ]
        let candidates = await runTMDBRequests(
            requests,
            timeout: config.tmdbRequestTimeout
        )
        return CandidateFetchResult(source: "tmdb", candidates: candidates)
    }

    private func fetchTMDBMoreLike(
        title: Title,
        identity: TitleIdentity,
        features: TitleTasteFeatures,
        tmdbKey: String
    ) async -> [RecommendationCandidate] {
        let client = tmdbClient
        var requests: [TMDBRequest] = []
        if title.tmdbID > 0 {
            let seedKey = identity.key
            let seedName = title.name
            let tmdbID = title.tmdbID
            let kind = title.kind
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(
                    source: .seedRecommendations,
                    seedKey: seedKey,
                    seedName: seedName
                ),
                operation: {
                    try await client.recommendations(tmdbID: tmdbID, kind: kind, page: 1)
                }
            ))
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(
                    source: .seedSimilar,
                    seedKey: seedKey,
                    seedName: seedName
                ),
                operation: {
                    try await client.similar(tmdbID: tmdbID, kind: kind, page: 1)
                }
            ))
        }
        for genre in features.genres.prefix(2) {
            guard let genreID = GenreVocabulary.tmdbID(for: genre, kind: title.kind) else { continue }
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(
                    source: .discoverGenre,
                    seedKey: identity.key,
                    seedName: title.name,
                    term: genre,
                    strength: 0.4
                ),
                operation: {
                    try await client.discover(
                        kind: title.kind,
                        genreIDs: [genreID],
                        sortBy: "popularity.desc",
                        voteCountMinimum: 20
                    )
                }
            ))
        }
        for keyword in features.keywords.prefix(2) {
            guard let id = keyword.id else { continue }
            requests.append(TMDBRequest(
                provenance: CandidateProvenance(
                    source: .discoverKeyword,
                    seedKey: identity.key,
                    seedName: title.name,
                    term: keyword.name,
                    strength: 0.5
                ),
                operation: {
                    try await client.discover(
                        kind: title.kind,
                        keywordIDs: [id],
                        sortBy: "popularity.desc",
                        voteCountMinimum: 20
                    )
                }
            ))
        }
        if requests.isEmpty {
            return []
        }
        return await runTMDBRequests(
            requests,
            timeout: config.tmdbRequestTimeout
        )
    }

    private func runTMDBRequests(
        _ requests: [TMDBRequest],
        timeout: TimeInterval
    ) async -> [RecommendationCandidate] {
        guard !requests.isEmpty else { return [] }
        let service = self
        let operations: [@Sendable () async -> (CandidateProvenance, [TMDBListEntry])] = requests.map { request in
            {
                let entries = (try? await service.withTimeout(timeout) {
                    try await request.operation()
                }) ?? []
                return (request.provenance, entries)
            }
        }
        let results = await withLimitedConcurrency(
            limit: max(1, config.maxRequestsInFlight),
            operations: operations
        )

        struct Builder {
            var features: TitleTasteFeatures
            var provenance: [CandidateProvenance]
        }
        var byKey: [String: Builder] = [:]
        for (provenance, entries) in results {
            for entry in entries {
                let features = Self.makeListFeature(entry)
                let key = features.key
                if var existing = byKey[key] {
                    if !existing.provenance.contains(provenance) {
                        existing.provenance.append(provenance)
                    }
                    byKey[key] = existing
                } else {
                    byKey[key] = Builder(features: features, provenance: [provenance])
                }
            }
        }
        return byKey
            .sorted { $0.key < $1.key }
            .map { entry in
                RecommendationCandidate(
                    features: entry.value.features,
                    provenance: entry.value.provenance
                )
            }
    }

    private func fetchCinemetaCandidates(
        profile: TasteProfile,
        featuresByKey: [String: TitleTasteFeatures]
    ) async -> CandidateFetchResult {
        let preferredKind = profile.preferredKind ?? .movie
        let otherKind: TitleKind = preferredKind == .movie ? .series : .movie
        var requestMap: [CinemetaCatalogKey: [CandidateProvenance]] = [:]

        func add(_ key: CinemetaCatalogKey, _ provenance: CandidateProvenance) {
            if requestMap[key]?.contains(provenance) != true {
                requestMap[key, default: []].append(provenance)
            }
        }

        // Popular and best-rated Titles in each seed's most telling genres.
        // Being in the same catalog is not yet a reason to recommend a Title
        // because of that seed; `attribute` decides that below.
        let seeds = profile.seeds.prefix(max(0, config.maxSeeds))
        for seed in seeds {
            for genre in Self.catalogGenres(seed.genres) {
                for catalogID in ["top", "imdbRating"] {
                    add(
                        CinemetaCatalogKey(kind: seed.identity.kind, catalogID: catalogID, genre: genre),
                        CandidateProvenance(
                            source: catalogID == "top" ? .cinemetaTop : .cinemetaRating,
                            term: genre
                        )
                    )
                }
            }
        }

        // Top genre combinations use Cinemeta top + imdbRating catalogs.
        for genreEntry in profile.topGenres(limit: 2) {
            let genre = GenreVocabulary.cinemetaCatalogGenre(for: genreEntry.genre)
            for kind in [preferredKind, otherKind] {
                add(
                    CinemetaCatalogKey(kind: kind, catalogID: "top", genre: genre),
                    CandidateProvenance(source: .cinemetaTop, term: genre)
                )
            }
            add(
                CinemetaCatalogKey(kind: preferredKind, catalogID: "imdbRating", genre: genre),
                CandidateProvenance(source: .cinemetaRating, term: genre)
            )
        }

        // Generic catalog top as a small exploration share.
        for kind in [TitleKind.movie, TitleKind.series] {
            add(
                CinemetaCatalogKey(kind: kind, catalogID: "top", genre: nil),
                CandidateProvenance(source: .cinemetaTop)
            )
        }
        let result = await runCinemetaRequests(requestMap)
        let seedFeatures = seeds.map { seed in
            (key: seed.key, name: seed.title.name,
             features: featuresByKey[seed.key] ?? TitleTasteFeatures.base(from: seed.title))
        }
        let candidates = result.candidates.map { candidate in
            var attributed = candidate
            for seed in seedFeatures {
                attributed = attribute(attributed, toSeed: seed.key, name: seed.name, features: seed.features)
            }
            return attributed
        }
        return CandidateFetchResult(source: result.source, candidates: candidates)
    }

    /// Links a candidate to a seed when the two really resemble each other.
    private func attribute(
        _ candidate: RecommendationCandidate,
        toSeed key: String,
        name: String,
        features: TitleTasteFeatures
    ) -> RecommendationCandidate {
        guard candidate.features.kind == features.kind else { return candidate }
        let similarity = RecommendationMath.seedSimilarity(seed: features, candidate: candidate.features)
        guard similarity >= config.minimumSeedSimilarity else { return candidate }
        var attributed = candidate
        attributed.provenance.append(
            CandidateProvenance(source: .cinemetaTop, seedKey: key, seedName: name, strength: similarity)
        )
        return attributed
    }

    /// The two most telling genres of a Title as Cinemeta catalog names.
    private static func catalogGenres(_ genres: [String]) -> [String] {
        let canonical = GenreVocabulary.canonicalGenres(genres)
        let specific = canonical.filter { $0 != "Drama" }
        return (specific.isEmpty ? canonical : specific)
            .prefix(2)
            .map { GenreVocabulary.cinemetaCatalogGenre(for: $0) }
    }

    private func fetchCinemetaExplorationCandidates() async -> CandidateFetchResult {
        var requestMap: [CinemetaCatalogKey: [CandidateProvenance]] = [:]
        for kind in [TitleKind.movie, TitleKind.series] {
            requestMap[CinemetaCatalogKey(kind: kind, catalogID: "top", genre: nil)] = [
                CandidateProvenance(source: .cinemetaTop)
            ]
        }
        return await runCinemetaRequests(requestMap)
    }

    private func fetchCinemetaMoreLike(
        title: Title,
        identity: TitleIdentity,
        features: TitleTasteFeatures
    ) async -> [RecommendationCandidate] {
        var requestMap: [CinemetaCatalogKey: [CandidateProvenance]] = [:]
        let genres = features.genres.isEmpty
            ? GenreVocabulary.canonicalGenres(title.genres)
            : features.genres

        for genre in Self.catalogGenres(genres) {
            for catalogID in ["top", "imdbRating"] {
                requestMap[CinemetaCatalogKey(kind: title.kind, catalogID: catalogID, genre: genre)] = [
                    CandidateProvenance(source: catalogID == "top" ? .cinemetaTop : .cinemetaRating, term: genre)
                ]
            }
        }
        if requestMap.isEmpty {
            requestMap[CinemetaCatalogKey(kind: title.kind, catalogID: "top", genre: nil)] = [
                CandidateProvenance(source: .cinemetaTop)
            ]
        }
        // Only Titles that resemble this one belong under "More Like This".
        return (await runCinemetaRequests(requestMap)).candidates
            .map { attribute($0, toSeed: identity.key, name: title.name, features: features) }
            .filter { $0.provenance.contains { $0.seedKey == identity.key } }
    }

    private func runCinemetaRequests(
        _ requestMap: [CinemetaCatalogKey: [CandidateProvenance]]
    ) async -> CandidateFetchResult {
        guard !requestMap.isEmpty else {
            return CandidateFetchResult(source: "cinemeta", candidates: [])
        }
        let service = self
        let client = cinemetaClient
        let timeout = config.candidateFetchTimeout
        let ordered = requestMap
            .map { (key: $0.key, provenance: $0.value) }
            .sorted { lhs, rhs in
                if lhs.key.kind.rawValue != rhs.key.kind.rawValue {
                    return lhs.key.kind.rawValue < rhs.key.kind.rawValue
                }
                if lhs.key.catalogID != rhs.key.catalogID {
                    return lhs.key.catalogID < rhs.key.catalogID
                }
                return (lhs.key.genre ?? "") < (rhs.key.genre ?? "")
            }
        let operations: [@Sendable () async -> (CinemetaCatalogKey, [CandidateProvenance], [(title: Title, people: [String])])] = ordered.map { entry in
            let key = entry.key
            let provenance = entry.provenance
            return {
                let titles = (try? await service.withTimeout(timeout) {
                    try await client.catalogEntries(
                        kind: key.kind,
                        catalogID: key.catalogID,
                        genre: key.genre,
                        limit: 40
                    )
                }) ?? []
                return (key, provenance, titles)
            }
        }
        let results = await withLimitedConcurrency(
            limit: max(1, config.maxRequestsInFlight),
            operations: operations
        )

        struct Builder {
            var features: TitleTasteFeatures
            var provenance: [CandidateProvenance]
        }
        var byKey: [String: Builder] = [:]
        for (_, provs, titles) in results {
            for entry in titles {
                let features = TitleTasteFeatures(
                    title: entry.title,
                    people: entry.people.map { TasteTerm(name: $0) }
                )
                let key = features.key
                if var existing = byKey[key] {
                    for provenance in provs where !existing.provenance.contains(provenance) {
                        existing.provenance.append(provenance)
                    }
                    byKey[key] = existing
                } else {
                    byKey[key] = Builder(features: features, provenance: provs)
                }
            }
        }
        let candidates = byKey
            .sorted { $0.key < $1.key }
            .map { RecommendationCandidate(features: $0.value.features, provenance: $0.value.provenance) }
        return CandidateFetchResult(source: "cinemeta", candidates: candidates)
    }

    private static func makeListFeature(_ entry: TMDBListEntry) -> TitleTasteFeatures {
        let title = entry.title
        return TitleTasteFeatures(
            title: title,
            genres: title.genres,
            keywords: [],
            people: [],
            originalLanguage: entry.originalLanguage,
            releaseYear: TitleTasteFeatures.year(from: title.releaseDate),
            rating: title.rating,
            voteCount: entry.voteCount,
            popularity: entry.popularity
        )
    }

    private static func termIDsByName(_ terms: [TasteTerm]) -> [String: Int] {
        var result: [String: Int] = [:]
        for term in terms {
            guard let id = term.id, !term.normalizedName.isEmpty else { continue }
            if result[term.normalizedName] == nil {
                result[term.normalizedName] = id
            }
        }
        return result
    }

    private static func displayTermName(_ normalized: String, features: [TasteTerm]) -> String {
        features.first(where: { $0.normalizedName == normalized })?.name
            ?? normalized.capitalized
    }

    // MARK: - Cold start suggestions

    private func buildPickerSuggestions(
        candidates: [RecommendationCandidate],
        profile: TasteProfile,
        exclusions: RecommendationExclusions,
        now: Date
    ) -> [Title] {
        let eligible = candidates.filter { candidate in
            !exclusions.isExcludedFromRecommendations(candidate.identity)
        }
        guard !eligible.isEmpty else { return [] }

        let scored: [(candidate: RecommendationCandidate, score: Double)] = eligible.map { candidate in
            let features = candidate.features
            let quality = RecommendationMath.ratingQuality(
                rating: features.rating,
                voteCount: features.voteCount,
                config: config
            )
            let recency = RecommendationMath.recency(
                releaseYear: features.releaseYear,
                now: now,
                config: config
            )
            let fit: Double
            if profile.totalPositiveWeight > 0 {
                fit = RecommendationMath.featureMatch(
                    candidate: features,
                    profile: profile,
                    config: config
                ).positive
            } else {
                fit = 0
            }
            let popularity = min(1, max(0, (features.popularity ?? 0) / 500))
            return (candidate, 0.55 * quality + 0.25 * fit + 0.10 * recency + 0.10 * popularity)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.candidate.key < rhs.candidate.key
        }

        var movies = scored.filter { $0.candidate.features.kind == .movie }
        var series = scored.filter { $0.candidate.features.kind == .series }
        var result: [Title] = []
        var seen = Set<String>()
        while result.count < 8 && (!movies.isEmpty || !series.isEmpty) {
            if !movies.isEmpty {
                let next = movies.removeFirst().candidate
                if seen.insert(next.key).inserted {
                    result.append(next.features.title)
                }
            }
            if result.count < 8, !series.isEmpty {
                let next = series.removeFirst().candidate
                if seen.insert(next.key).inserted {
                    result.append(next.features.title)
                }
            }
        }
        return result
    }

    // MARK: - Helpers

    private func normalizedTMDBKey() -> String {
        tmdbKeyProvider().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard seconds > 0 else {
            return try await operation()
        }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let nanoseconds = UInt64(max(0.001, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: nanoseconds)
                throw RecommendationServiceError.timeout
            }
            guard let value = try await group.next() else {
                throw RecommendationServiceError.timeout
            }
            group.cancelAll()
            return value
        }
    }

    private func withOptionalTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        operation: @escaping @Sendable () async -> T
    ) async -> T? {
        do {
            return try await withTimeout(seconds) {
                await operation()
            }
        } catch {
            return nil
        }
    }
}
