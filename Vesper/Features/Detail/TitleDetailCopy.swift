import Foundation

struct TitleFactRow: Identifiable, Equatable {
    let label: String
    let value: String
    var id: String { "\(label)|\(value)" }
}

struct MoreFromTarget: Equatable, Hashable {
    let source: MoreListSource
    let name: String
}

/// Board wording and the rows for the film/series pages. Pure so it can be
/// tested without a view.
enum TitleDetailCopy {
    // MARK: - Hero line of facts

    static func factsLine(
        title: Title,
        details: TitleDetails?,
        summary: TitlePlaybackSummary,
        episodeCount: Int
    ) -> String {
        var parts: [String] = []
        if let genre = title.genres.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            parts.append(genre)
        }
        if let date = dateLine(title: title, details: details) {
            parts.append(date)
        }
        if title.kind == .movie {
            if let runtime = StreamRowText.runtimeLongLabel(title.runtimeMinutes) {
                parts.append(runtime)
            }
        } else {
            let count = totalEpisodes(details: details, loadedCount: episodeCount)
            if count > 0 {
                parts.append(count == 1 ? "1 episode" : "\(count) episodes")
            }
        }
        if let stream = summary.stream?.stream {
            parts.append(StreamRowText.qualityLabel(stream))
        }
        return parts.joined(separator: " · ")
    }

    static func dateLine(title: Title, details: TitleDetails?) -> String? {
        let raw = title.releaseDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw, raw.range(of: #"\d{4}\s*[–-]\s*\d{4}"#, options: .regularExpression) != nil {
            return raw.replacingOccurrences(of: "-", with: "–")
        }
        guard let start = VesperFormat.year(from: title.releaseDate) else { return nil }
        if title.kind == .series,
           let end = VesperFormat.year(from: details?.lastAirDate),
           end != start {
            return "\(start)–\(end)"
        }
        return start
    }

    static func totalEpisodes(details: TitleDetails?, loadedCount: Int) -> Int {
        let summed = (details?.seasons ?? []).reduce(0) { $0 + ($1.episodeCount ?? 0) }
        if summed > 0 { return summed }
        return max(0, loadedCount)
    }

    // MARK: - Primary action title

    static func primaryButtonTitle(
        title: Title,
        episode: Episode?,
        movieHasProgress: Bool,
        episodeProgress: WatchProgress?
    ) -> String {
        if title.kind == .movie {
            return movieHasProgress ? "Resume" : "Play"
        }
        guard let episode else { return "Play" }
        if let progress = episodeProgress, !progress.isCompleted, progress.positionSeconds > 0 {
            return "Resume Episode \(episode.episodeNumber)"
        }
        return "Play Episode \(episode.episodeNumber)"
    }

    // MARK: - Who made it

    static func whoMadeItRows(details: TitleDetails?) -> [TitleFactRow] {
        guard let details else { return [] }
        var rows: [TitleFactRow] = []
        let directors = details.directors.map(\.name).filter { !$0.isEmpty }
        if !directors.isEmpty {
            rows.append(TitleFactRow(label: "Director", value: directors.joined(separator: ", ")))
        }
        let writers = details.writers.map(\.name).filter { !$0.isEmpty }
        if !writers.isEmpty {
            rows.append(TitleFactRow(label: "Writer", value: writers.joined(separator: ", ")))
        }
        let withCharacters = details.cast.filter { cast in
            guard let character = cast.character?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return false
            }
            return !character.isEmpty
        }
        if !withCharacters.isEmpty {
            for member in withCharacters.prefix(4) {
                let character = member.character?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                rows.append(TitleFactRow(label: character, value: member.name))
            }
        } else if !details.cast.isEmpty {
            rows.append(TitleFactRow(
                label: "Cast",
                value: details.cast.prefix(4).map(\.name).joined(separator: ", ")
            ))
        }
        return rows
    }

    // MARK: - Good to know

    static func goodToKnowRows(
        title: Title,
        details: TitleDetails?,
        ranked: [RankedStream]
    ) -> [TitleFactRow] {
        var rows: [TitleFactRow] = []
        if let year = VesperFormat.year(from: title.releaseDate) {
            if let country = details?.countries.first, !country.isEmpty {
                rows.append(TitleFactRow(label: "Released", value: "\(year), \(country)"))
            } else {
                rows.append(TitleFactRow(label: "Released", value: year))
            }
        }
        if let language = details?.languages.first, !language.isEmpty {
            rows.append(TitleFactRow(label: "Language", value: language))
        }
        if let subtitles = subtitleSummary(ranked: ranked) {
            rows.append(TitleFactRow(label: "Subtitles", value: subtitles))
        }
        if let smallest = smallestVersion(ranked: ranked) {
            rows.append(TitleFactRow(label: "Smallest version", value: smallest))
        }
        return rows
    }

    static func subtitleSummary(ranked: [RankedStream]) -> String? {
        var seen = Set<String>()
        var languages: [String] = []
        for ranked in ranked {
            for subtitle in ranked.stream.subtitles {
                let name = languageName(subtitle.language)
                guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
                languages.append(name)
            }
        }
        guard let first = languages.first else { return nil }
        if languages.count == 1 { return first }
        return "\(first) and \(languages.count - 1) more"
    }

    static func smallestVersion(ranked: [RankedStream]) -> String? {
        let allowed = ranked.filter {
            $0.isAllowed && !$0.opensWebPage && ($0.stream.sizeBytes ?? 0) > 0
        }
        let pool = allowed.isEmpty
            ? ranked.filter { !$0.opensWebPage && ($0.stream.sizeBytes ?? 0) > 0 }
            : allowed
        guard let smallest = pool.min(by: { ($0.stream.sizeBytes ?? 0) < ($1.stream.sizeBytes ?? 0) }) else {
            return nil
        }
        guard let size = StreamRowText.sizeLabel(smallest.stream.sizeBytes) else { return nil }
        return "\(StreamRowText.qualityLabel(smallest.stream)), \(size)"
    }

    /// Maps subtitle language codes ("en", "eng", "English") to a readable name.
    static func languageName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count > 3 { return trimmed.prefix(1).uppercased() + trimmed.dropFirst() }
        let code = trimmed.lowercased()
        let iso3: [String: String] = [
            "eng": "en", "spa": "es", "fre": "fr", "fra": "fr", "ger": "de", "deu": "de",
            "ita": "it", "por": "pt", "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh",
            "hin": "hi", "ara": "ar", "rus": "ru", "dut": "nl", "nld": "nl", "swe": "sv",
            "nor": "no", "dan": "da", "fin": "fi", "pol": "pl", "tur": "tr", "und": ""
        ]
        let normalized = iso3[code] ?? code
        if normalized.isEmpty { return "" }
        if normalized == "und" { return "" }
        let locale = Locale(identifier: "en_US")
        if let name = locale.localizedString(forLanguageCode: normalized), !name.isEmpty {
            return name.prefix(1).uppercased() + name.dropFirst()
        }
        return normalized.uppercased()
    }

    // MARK: - More from

    static func moreFromTarget(title: Title, details: TitleDetails?) -> MoreFromTarget? {
        guard let details else { return nil }
        if let collection = details.collection, !collection.name.isEmpty {
            return MoreFromTarget(
                source: .collection(id: collection.id, name: collection.name),
                name: collection.name
            )
        }
        if let company = details.productionCompanies.first(where: {
            $0.id != nil && !$0.name.isEmpty
        }), let id = company.id {
            return MoreFromTarget(
                source: .company(kind: title.kind, id: id, name: company.name),
                name: company.name
            )
        }
        if let director = details.directors.first(where: { !$0.name.isEmpty }) {
            if let id = director.id {
                return MoreFromTarget(
                    source: .person(kind: title.kind, id: id, name: director.name),
                    name: director.name
                )
            }
            return MoreFromTarget(
                source: .personName(kind: title.kind, name: director.name),
                name: director.name
            )
        }
        return nil
    }

    static func shelfSubtitle(for title: Title) -> String {
        var parts: [String] = []
        if let genre = title.genres.first(where: { !$0.isEmpty }) {
            parts.append(genre)
        }
        if let runtime = StreamRowText.runtimeLongLabel(title.runtimeMinutes) {
            parts.append(runtime)
        } else if title.kind == .series, let seasons = title.numberOfSeasons, seasons > 0 {
            parts.append(seasons == 1 ? "1 season" : "\(seasons) seasons")
        } else if let year = VesperFormat.year(from: title.releaseDate) {
            parts.append(year)
        }
        return parts.joined(separator: " · ")
    }
}

/// Marking one Episode as watched or unwatched never touches the whole series.
enum EpisodeWatchActions {
    static func target(titleID: String, episode: Episode) -> WatchTarget {
        .episode(
            titleID: titleID,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber
        )
    }

    @MainActor
    static func markWatched(
        episode: Episode,
        title: Title,
        in manager: ProfileManager
    ) async throws {
        guard let profileID = manager.activeProfileID else { return }
        let target = target(titleID: title.id, episode: episode)
        let existing = manager.watchProgress.first { $0.target == target }
        let duration: Double
        if let existing, existing.durationSeconds > 0 {
            duration = existing.durationSeconds
        } else {
            duration = max(1, Double(episode.runtimeMinutes ?? 1) * 60)
        }
        let progress = WatchProgress(
            profileID: profileID,
            target: target,
            positionSeconds: duration,
            durationSeconds: duration,
            isCompleted: true,
            updatedAt: Date()
        )
        try await manager.upsertWatchProgress(progress, title: title)
    }

    @MainActor
    static func markUnwatched(
        episode: Episode,
        title: Title,
        in manager: ProfileManager
    ) async throws {
        try await manager.removeWatchProgress(
            target: target(titleID: title.id, episode: episode)
        )
    }
}
