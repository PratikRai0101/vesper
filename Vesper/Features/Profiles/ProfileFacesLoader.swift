import Foundation
import Observation

/// Finds faces for the picture grid in the cast of what was watched lately.
@MainActor
@Observable
final class ProfileFacesLoader {
    private(set) var people: [CastMember] = []

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    func load(watched: [WatchProgress], library: [LibraryItem], tmdb: TMDBClient) async {
        let wanted = Self.titles(watched: watched, library: library)
        guard !wanted.isEmpty else { return }
        var casts: [Int: [CastMember]] = [:]
        await withTaskGroup(of: (Int, [CastMember]).self) { group in
            for (index, title) in wanted.enumerated() {
                group.addTask {
                    let details = try? await tmdb.titleDetails(tmdbID: title.tmdbID, kind: title.kind)
                    return (index, details?.cast ?? [])
                }
            }
            for await (index, cast) in group { casts[index] = cast }
        }
        guard !Task.isCancelled else { return }
        people = Self.pick(from: wanted.indices.map { casts[$0] ?? [] })
    }

    /// The latest watched Titles whose kind is certain, newest first.
    nonisolated static func titles(
        watched: [WatchProgress],
        library: [LibraryItem],
        limit: Int = 6
    ) -> [(tmdbID: Int, kind: TitleKind)] {
        var seen = Set<String>()
        var result: [(tmdbID: Int, kind: TitleKind)] = []
        for progress in watched.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let titleID = progress.target.titleID
            guard seen.insert(titleID).inserted,
                  titleID.hasPrefix("tmdb:"),
                  let tmdbID = Int(titleID.dropFirst("tmdb:".count)), tmdbID > 0 else { continue }
            let kind: TitleKind
            if case .episode = progress.target {
                kind = .series
            } else {
                kind = library.first { $0.title.id == titleID }?.title.kind ?? .movie
            }
            result.append((tmdbID, kind))
            if result.count == limit { break }
        }
        return result
    }

    /// Goes round the casts, so one film does not fill the whole grid.
    nonisolated static func pick(from casts: [[CastMember]], limit: Int = 9) -> [CastMember] {
        var seen = Set<Int>()
        var result: [CastMember] = []
        let withFaces = casts.map { $0.filter { $0.profilePath?.isEmpty == false } }
        for place in 0..<(withFaces.map(\.count).max() ?? 0) {
            for cast in withFaces where place < cast.count {
                guard result.count < limit else { return result }
                if seen.insert(cast[place].id).inserted { result.append(cast[place]) }
            }
        }
        return result
    }
}
