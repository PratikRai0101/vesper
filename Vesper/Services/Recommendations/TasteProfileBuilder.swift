import Foundation

/// Builds local taste signals and exclusions from a Profile's Watch Progress,
/// Library, and explicit feedback. Pure and deterministic for an injected date.
public enum TasteSignalBuilder {
    // MARK: - Identity helpers

    public static func tmdbID(from titleID: String) -> Int? {
        let parts = titleID.split(separator: ":")
        guard parts.count >= 2, parts[0].lowercased() == "tmdb" else { return nil }
        return Int(parts[1])
    }

    /// Snapshot lookup key combining kind and tmdbID so a movie and a series
    /// with the same numeric TMDB ID never collide.
    private static func snapshotIndex(from state: ProfileState) -> [String: Title] {
        var index: [String: Title] = [:]
        for title in state.watchedTitles {
            index[TitleIdentity(title: title).key] = title
        }
        for item in state.library {
            index[TitleIdentity(title: item.title).key] = item.title
        }
        for feedback in state.recommendations.feedback {
            if let title = feedback.title {
                let key = feedback.identity.key
                if index[key] == nil { index[key] = title }
            }
        }
        return index
    }

    /// Resolves the kind-aware identity for a Watch Progress target.
    /// Episode progress is always a series; title-level progress is a movie
    /// (Vesper only records `.title` targets for movies). Cinemeta fallback
    /// Titles use negative synthetic tmdbIDs, so their kind comes from any
    /// local snapshot with the same `tmdb:<n>` ID.
    public static func progressIdentity(
        for target: WatchTarget,
        snapshotIndex: [String: Title]
    ) -> TitleIdentity? {
        guard let tmdbID = tmdbID(from: target.titleID) else { return nil }
        switch target {
        case .episode:
            let snapshot = snapshotIndex[TitleIdentity(kind: .series, tmdbID: tmdbID).key]
            return TitleIdentity(kind: .series, tmdbID: tmdbID, imdbID: snapshot?.imdbID)
        case .title:
            if tmdbID < 0 {
                let movie = snapshotIndex[TitleIdentity(kind: .movie, tmdbID: tmdbID).key]
                let series = snapshotIndex[TitleIdentity(kind: .series, tmdbID: tmdbID).key]
                if let chosen = movie ?? series {
                    return TitleIdentity(kind: chosen.kind, tmdbID: tmdbID, imdbID: chosen.imdbID)
                }
            }
            let snapshot = snapshotIndex[TitleIdentity(kind: .movie, tmdbID: tmdbID).key]
            return TitleIdentity(kind: .movie, tmdbID: tmdbID, imdbID: snapshot?.imdbID)
        }
    }

    // MARK: - Signals

    public static func decay(ageDays: Double, halfLifeDays: Double) -> Double {
        guard ageDays > 0 else { return 1 }
        guard halfLifeDays > 0 else { return 0 }
        return pow(0.5, ageDays / halfLifeDays)
    }

    /// Derives weighted taste signals from local state. Weights are before
    /// recency decay; `TasteProfileBuilder` applies the half-life decay.
    public static func signals(
        from state: ProfileState,
        now: Date,
        config: RecommendationConfiguration = .default
    ) -> [TasteSignal] {
        let snapshots = snapshotIndex(from: state)
        let abandThreshold = config.abandonedProgressThreshold

        // Group Watch Progress by kind-aware identity.
        var progressGroups: [String: (identity: TitleIdentity, records: [WatchProgress])] = [:]
        var groupOrder: [String] = []
        for record in state.watchProgress {
            guard let identity = progressIdentity(for: record.target, snapshotIndex: snapshots) else { continue }
            if progressGroups[identity.key] == nil {
                groupOrder.append(identity.key)
                progressGroups[identity.key] = (identity, [])
            }
            progressGroups[identity.key]?.records.append(record)
        }

        var signals: [TasteSignal] = []
        var positiveProgressBase: [String: Double] = [:]

        for key in groupOrder {
            guard let group = progressGroups[key] else { continue }
            let records = group.records
            let snapshot = snapshots[key]
            let latestDate = records.map(\.updatedAt).max() ?? now

            let meaningful = records.filter { $0.isCompleted || $0.positionSeconds > 0 || $0.durationSeconds > 0 }
            guard !meaningful.isEmpty else { continue }

            if group.identity.kind == .movie {
                // Latest record wins if legacy data ever has duplicates.
                let record = meaningful.max { $0.updatedAt < $1.updatedAt } ?? meaningful[0]
                let idleDays = max(0, now.timeIntervalSince(record.updatedAt)) / 86_400
                if record.isCompleted {
                    let weight = config.completedMovieWeight
                    signals.append(TasteSignal(
                        identity: group.identity,
                        kind: .completedMovie,
                        baseWeight: weight,
                        recencyDate: record.updatedAt,
                        titleSnapshot: snapshot
                    ))
                    positiveProgressBase[key, default: 0] += weight
                } else {
                    let fraction = record.progressFraction
                    let weight: Double
                    let kind: SignalKind
                    if fraction >= abandThreshold {
                        weight = config.partialMovieBase + config.partialMovieProgress * fraction
                        kind = .partialMovie
                    } else if idleDays >= config.abandonedIdleDays {
                        weight = config.abandonedPenalty
                        kind = .abandoned
                    } else {
                        weight = config.justStartedWeight + 0.20 * fraction
                        kind = .partialMovie
                    }
                    signals.append(TasteSignal(
                        identity: group.identity,
                        kind: kind,
                        baseWeight: weight,
                        recencyDate: record.updatedAt,
                        titleSnapshot: snapshot
                    ))
                    if weight > 0 { positiveProgressBase[key, default: 0] += weight }
                }
            } else {
                let completedEpisodes = Set(
                    meaningful.filter(\.isCompleted).compactMap { record -> String? in
                        guard case .episode(_, let season, let episode) = record.target else { return nil }
                        return "s\(season)e\(episode)"
                    }
                )
                let partial = meaningful
                    .filter { !$0.isCompleted && $0.progressFraction > 0 }
                    .map(\.progressFraction)
                    .max() ?? 0
                let idleDays = max(0, now.timeIntervalSince(latestDate)) / 86_400

                let weight: Double
                let kind: SignalKind
                if !completedEpisodes.isEmpty {
                    let base = config.completedSeriesEpisodeBase
                        + config.completedSeriesEpisodeStep * Double(completedEpisodes.count)
                    weight = min(config.completedSeriesMaxWeight, base) + 0.15 * partial
                    kind = .seriesEpisodes
                } else if partial >= abandThreshold {
                    weight = config.partialSeriesBase + config.partialSeriesProgress * partial
                    kind = .seriesEpisodes
                } else if partial > 0, idleDays >= config.abandonedIdleDays {
                    weight = config.abandonedPenalty
                    kind = .abandoned
                } else if partial > 0 {
                    weight = config.justStartedWeight + 0.20 * partial
                    kind = .seriesEpisodes
                } else {
                    // Only zero-progress episode records exist; nothing to learn.
                    continue
                }

                signals.append(TasteSignal(
                    identity: group.identity,
                    kind: kind,
                    baseWeight: weight,
                    recencyDate: latestDate,
                    titleSnapshot: snapshot
                ))
                if weight > 0 { positiveProgressBase[key, default: 0] += weight }
            }
        }

        // Library additions: an intent signal, smaller when already watched.
        for item in state.library {
            let identity = TitleIdentity(title: item.title)
            let base = positiveProgressBase[identity.key] == nil
                ? config.libraryOnlyWeight
                : config.libraryAlsoWatchedBonus
            signals.append(TasteSignal(
                identity: identity,
                kind: .library,
                baseWeight: base,
                recencyDate: item.addedAt,
                titleSnapshot: item.title
            ))
        }

        // Explicit feedback.
        for feedback in state.recommendations.feedback {
            let identity = feedback.identity
            switch feedback.kind {
            case .liked:
                signals.append(TasteSignal(
                    identity: identity,
                    kind: .liked,
                    baseWeight: config.likedWeight,
                    recencyDate: feedback.updatedAt,
                    titleSnapshot: feedback.title
                ))
            case .disliked:
                signals.append(TasteSignal(
                    identity: identity,
                    kind: .disliked,
                    baseWeight: config.dislikedWeight,
                    recencyDate: feedback.updatedAt,
                    titleSnapshot: feedback.title
                ))
            case .watched:
                // Do not double-count a Title that already has a completed
                // Watch Progress signal of at least equal strength.
                let existing = positiveProgressBase[identity.key] ?? 0
                let threshold: Double = identity.kind == .series ? 0.7 : 0.99
                if existing < threshold {
                    signals.append(TasteSignal(
                        identity: identity,
                        kind: .watchedMarked,
                        baseWeight: config.watchedMarkedWeight,
                        recencyDate: feedback.updatedAt,
                        titleSnapshot: feedback.title
                    ))
                }
            case .dismissed:
                // Dismissal only excludes the Title; it never shapes taste.
                continue
            }
        }

        return signals
    }

    // MARK: - Exclusions

    public static func exclusions(
        from state: ProfileState,
        library: [LibraryItem]? = nil
    ) -> RecommendationExclusions {
        let snapshots = snapshotIndex(from: state)
        var result = RecommendationExclusions()
        for record in state.watchProgress {
            guard let identity = progressIdentity(for: record.target, snapshotIndex: snapshots) else { continue }
            result.watchedOrInProgress.insert(identity)
        }
        for feedback in state.recommendations.feedback {
            switch feedback.kind {
            case .liked: result.liked.insert(feedback.identity)
            case .disliked: result.disliked.insert(feedback.identity)
            case .dismissed: result.dismissed.insert(feedback.identity)
            case .watched: result.watchedOrInProgress.insert(feedback.identity)
            }
        }
        for item in library ?? state.library {
            result.library.insert(TitleIdentity(title: item.title))
        }
        return result
    }
}

// MARK: - Taste profile builder

public enum TasteProfileBuilder {
    /// Aggregates decayed local signals into a normalized `TasteProfile`.
    public static func build(
        signals: [TasteSignal],
        featuresByKey: [String: TitleTasteFeatures],
        now: Date,
        config: RecommendationConfiguration = .default
    ) -> TasteProfile {
        struct Accumulator {
            var identity: TitleIdentity
            var features: TitleTasteFeatures?
            var totalWeight: Double = 0
            var positiveWeight: Double = 0
            var latestDate: Date
            var hasWatchedEvidence = false
            var hasLikedEvidence = false
            var hasLibraryEvidence = false
        }

        var accumulators: [String: Accumulator] = [:]
        var genreRaw: [String: Double] = [:]
        var keywordRaw: [String: Double] = [:]
        var peopleRaw: [String: Double] = [:]
        var languageRaw: [String: Double] = [:]
        var eraRaw: [String: Double] = [:]
        var movieRaw: Double = 0
        var seriesRaw: Double = 0
        var positiveMovieWeight: Double = 0
        var positiveSeriesWeight: Double = 0
        var totalPositive: Double = 0
        var totalNegative: Double = 0
        var strongestSignal: Double = 0

        for signal in signals {
            let ageDays = max(0, now.timeIntervalSince(signal.recencyDate)) / 86_400
            let decayed = signal.baseWeight * TasteSignalBuilder.decay(
                ageDays: ageDays,
                halfLifeDays: config.halfLifeDays
            )
            let key = signal.identity.key
            let features = featuresByKey[key]
                ?? signal.titleSnapshot.map { TitleTasteFeatures.base(from: $0) }
                ?? accumulators[key]?.features

            var acc = accumulators[key] ?? Accumulator(
                identity: signal.identity,
                features: features,
                latestDate: signal.recencyDate
            )
            if acc.features == nil { acc.features = features }
            acc.totalWeight += decayed
            if decayed > 0 { acc.positiveWeight += decayed }
            if signal.recencyDate > acc.latestDate { acc.latestDate = signal.recencyDate }
            switch signal.kind {
            case .completedMovie, .partialMovie, .seriesEpisodes, .watchedMarked:
                if decayed > 0 { acc.hasWatchedEvidence = true }
            case .liked:
                if decayed > 0 { acc.hasLikedEvidence = true }
            case .library:
                if decayed > 0 { acc.hasLibraryEvidence = true }
            case .abandoned, .disliked:
                break
            }
            accumulators[key] = acc

            if decayed > 0 {
                totalPositive += decayed
                strongestSignal = max(strongestSignal, decayed)
            } else if decayed < 0 {
                totalNegative += -decayed
            }

            // Kind affinity exists even without enriched features.
            switch signal.identity.kind {
            case .movie:
                movieRaw += decayed
                if decayed > 0 { positiveMovieWeight += decayed }
            case .series:
                seriesRaw += decayed
                if decayed > 0 { positiveSeriesWeight += decayed }
            }

            guard let features else { continue }
            for genre in features.genres {
                genreRaw[genre, default: 0] += decayed
            }
            for keyword in features.keywords where !keyword.normalizedName.isEmpty {
                keywordRaw[keyword.normalizedName, default: 0] += decayed
            }
            for person in features.people where !person.normalizedName.isEmpty {
                peopleRaw[person.normalizedName, default: 0] += decayed
            }
            if let language = features.originalLanguage?.lowercased(),
               !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                languageRaw[language, default: 0] += decayed
            }
            if features.releaseYear != nil {
                eraRaw[features.eraBucket, default: 0] += decayed
            }
        }

        let genreAffinities = normalize(genreRaw)
        let keywordAffinities = normalize(keywordRaw)
        let peopleAffinities = normalize(peopleRaw)
        let languageAffinities = normalize(languageRaw)
        let eraAffinities = normalize(eraRaw)
        let kindMax = max(abs(movieRaw), abs(seriesRaw))

        // Seeds: positive titles ordered by total decayed weight.
        let seedCandidates = accumulators.values.filter { $0.positiveWeight > 0 && $0.features != nil }
        let sortedSeeds = seedCandidates.sorted { lhs, rhs in
            if lhs.positiveWeight != rhs.positiveWeight { return lhs.positiveWeight > rhs.positiveWeight }
            if lhs.latestDate != rhs.latestDate { return lhs.latestDate > rhs.latestDate }
            return lhs.identity.key < rhs.identity.key
        }
        let maxPositive = sortedSeeds.first?.positiveWeight ?? 0
        let seeds: [TasteSeed] = sortedSeeds.prefix(12).compactMap { acc in
            guard let features = acc.features else { return nil }
            let orderedGenres = features.genres.sorted { lhs, rhs in
                let lw = genreAffinities[lhs] ?? 0
                let rw = genreAffinities[rhs] ?? 0
                if lw != rw { return lw > rw }
                return lhs < rhs
            }
            return TasteSeed(
                identity: acc.identity,
                title: features.title,
                decayedWeight: acc.positiveWeight,
                normalizedWeight: maxPositive > 0 ? acc.positiveWeight / maxPositive : 0,
                primaryGenre: orderedGenres.first,
                genres: features.genres,
                hasWatchedEvidence: acc.hasWatchedEvidence,
                hasLikedEvidence: acc.hasLikedEvidence,
                hasLibraryEvidence: acc.hasLibraryEvidence
            )
        }

        return TasteProfile(
            genreAffinities: genreAffinities,
            keywordAffinities: keywordAffinities,
            peopleAffinities: peopleAffinities,
            languageAffinities: languageAffinities,
            eraAffinities: eraAffinities,
            movieAffinity: kindMax > 0 ? movieRaw / kindMax : 0,
            seriesAffinity: kindMax > 0 ? seriesRaw / kindMax : 0,
            rawGenreWeights: genreRaw,
            seeds: seeds,
            signalCount: accumulators.count,
            totalPositiveWeight: totalPositive,
            totalNegativeWeight: totalNegative,
            strongestSignalWeight: strongestSignal,
            positiveMovieWeight: positiveMovieWeight,
            positiveSeriesWeight: positiveSeriesWeight
        )
    }

    /// Normalizes a raw affinity map by its largest absolute entry so every
    /// category lives in [-1, 1].
    static func normalize(_ raw: [String: Double]) -> [String: Double] {
        let maxAbs = raw.values.map(abs).max() ?? 0
        guard maxAbs > 0 else { return [:] }
        var result: [String: Double] = [:]
        for (key, value) in raw where abs(value) > 1e-12 {
            result[key] = value / maxAbs
        }
        return result
    }
}
