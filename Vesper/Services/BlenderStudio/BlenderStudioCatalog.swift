import Foundation

/// One film from Blender Studio's open films. Fixed in the app so the films
/// work with no Addon, no TMDB key and no setup.
struct BlenderStudioFilm: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let year: Int
    let minutes: Int
    let overview: String
    let tmdbID: Int
    let imdbID: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String
    let genres: [String]
    /// Blender's PeerTube video id. Nil for the Caminandes pilot, whose file
    /// is an official Wikimedia Commons copy.
    let uuid: String?
    let licence: String
    let credit: String
    /// Episodes that belong together on the Studio page, e.g. "caminandes".
    let seriesID: String?
    let episodeNumber: Int?

    var fileKey: String { uuid ?? id }
}

/// A small series of films shown as one tile and one page.
struct BlenderStudioSeries: Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let startYear: Int
    let endYear: Int
    let overview: String
    let genres: [String]
    let backdropPath: String?
    let episodes: [BlenderStudioFilm]

    var posterPath: String? { episodes.last?.posterPath }
}

/// One tile in the Studio page's poster grid.
enum BlenderStudioGridItem: Identifiable, Hashable, Sendable {
    case film(BlenderStudioFilm)
    case series(BlenderStudioSeries)

    var id: String {
        switch self {
        case .film(let film): return "film:\(film.id)"
        case .series(let series): return "series:\(series.id)"
        }
    }

    var title: String {
        switch self {
        case .film(let film): return film.title
        case .series(let series): return series.title
        }
    }

    var subtitle: String {
        switch self {
        case .film(let film):
            return "\(film.year) · \(film.minutes) min"
        case .series(let series):
            let count = series.episodes.count
            return "\(series.startYear) · \(count == 1 ? "1 episode" : "\(count) episodes")"
        }
    }

    var posterPath: String? {
        switch self {
        case .film(let film): return film.posterPath
        case .series(let series): return series.posterPath
        }
    }

    var film: BlenderStudioFilm? {
        if case .film(let film) = self { return film }
        return nil
    }

    var series: BlenderStudioSeries? {
        if case .series(let series) = self { return series }
        return nil
    }
}

/// A card on Home's "Free from Blender Studio" shelf and on a film page's
/// "More from Blender Studio" shelf.
struct BlenderStudioShelfItem: Identifiable, Hashable, Sendable {
    enum Destination: Hashable, Sendable {
        case film(BlenderStudioFilm)
        case series(BlenderStudioSeries)
    }

    let id: String
    let title: String
    let subtitle: String
    let imageURL: URL?
    let destination: Destination
}

/// The fixed Blender Studio catalogue: 15 short films and Caminandes.
enum BlenderStudioCatalog {
    /// The attribution the licence asks for.
    static let attribution = "© Blender Foundation | studio.blender.org, CC BY; "
        + "Singularity is CC BY-SA and Agent 327 is CC BY-ND"

    static func credit(licence: String) -> String {
        "© Blender Foundation | studio.blender.org, \(licence)"
    }

    // MARK: - Films

    static let films: [BlenderStudioFilm] = [
        film(
            id: "charge",
            title: "Charge",
            year: 2022,
            minutes: 4,
            overview: "A quick, high-impact chase through a bright future world.",
            tmdbID: 1062079,
            imdbID: "tt24787066",
            posterPath: "/rwtz71mOYHp7JbTVOzRCfveWNzq.jpg",
            backdropPath: "/hwvuivrtKFA4tPkW81txs7oKJOx.jpg",
            releaseDate: "2022-12-15",
            genres: ["Action"],
            uuid: "04da454b-9893-4184-98f3-248d00625efe",
            licence: "CC BY"
        ),
        film(
            id: "sprite-fright",
            title: "Sprite Fright",
            year: 2021,
            minutes: 10,
            overview: "Rowdy teenagers trek into a quiet forest in 1980s Britain. The cheerful mushroom creatures there are not as peaceful as they look.",
            tmdbID: 891761,
            imdbID: "tt15804252",
            posterPath: "/AjWJQOogG4Irpff6K49tzrUTb1s.jpg",
            backdropPath: "/aCMT1okuiKFnyKHdCOez66rJKyT.jpg",
            releaseDate: "2021-10-29",
            genres: ["Comedy"],
            uuid: "a69d68a5-a0e0-4a80-9d66-49f093c97aaf",
            licence: "CC BY"
        ),
        film(
            id: "coffee-run",
            title: "Coffee Run",
            year: 2020,
            minutes: 3,
            overview: "Fueled by caffeine, a young woman runs through the memories of a past relationship.",
            tmdbID: 717986,
            imdbID: "tt13716914",
            posterPath: "https://images.metahub.space/poster/medium/tt13716914/img",
            backdropPath: "https://images.metahub.space/background/medium/tt13716914/img",
            releaseDate: "2020-05-29",
            genres: ["Comedy"],
            uuid: "ff8fe61b-026f-4f07-b66b-2a790d6f6ab1",
            licence: "CC BY"
        ),
        film(
            id: "spring",
            title: "Spring",
            year: 2019,
            minutes: 8,
            overview: "A shepherd girl and her dog meet ancient spirits on the mountain. They have to see the cycle of life through.",
            tmdbID: 593048,
            imdbID: "tt9249278",
            posterPath: "/54FSWiBp7FvutyhuhR1EaGnveac.jpg",
            backdropPath: "/lL04DVOu1b64Xoj1EuWHZdtcfaZ.jpg",
            releaseDate: "2019-04-04",
            genres: ["Fantasy"],
            uuid: "3d95fb3d-c866-42c8-9db1-fe82f48ccb95",
            licence: "CC BY"
        ),
        film(
            id: "the-daily-dweebs",
            title: "The Daily Dweebs",
            year: 2017,
            minutes: 1,
            overview: "A pet called Dixey gets up to trouble in 1950s suburbia. One minute, one small disaster.",
            tmdbID: 498482,
            imdbID: "tt7994726",
            posterPath: "https://images.metahub.space/poster/medium/tt7994726/img",
            backdropPath: "https://images.metahub.space/background/medium/tt7994726/img",
            releaseDate: "2017-06-01",
            genres: ["Comedy"],
            uuid: "7b2eff2a-35f2-4403-9d88-d0dd6e4b5ba1",
            licence: "CC BY"
        ),
        film(
            id: "caminandes-1",
            title: "Caminandes 1: Llama Drama",
            year: 2013,
            minutes: 2,
            overview: "Koro meets a road he cannot cross.",
            tmdbID: 253777,
            imdbID: "tt6059374",
            posterPath: "/66VPke0YSiyfe97aobbcZ55ts56.jpg",
            backdropPath: "/mjkoC8Vo7fSHuqrbVQdI6cNwKA2.jpg",
            releaseDate: "2013-11-16",
            genres: ["Comedy"],
            uuid: nil,
            licence: "CC BY 3.0",
            seriesID: "caminandes",
            episodeNumber: 1
        ),
        film(
            id: "caminandes-2",
            title: "Caminandes 2: Gran Dillama",
            year: 2013,
            minutes: 2,
            overview: "The best grass has an electric fence.",
            tmdbID: 253774,
            imdbID: "tt3434172",
            posterPath: "/7YtEiEzRBVCr8Sbgo1kVsr3OCMk.jpg",
            backdropPath: "/206A3X9EH42kmdQMECq90SbjHCn.jpg",
            releaseDate: "2013-01-01",
            genres: ["Comedy"],
            uuid: "fb70d459-48d2-4db5-adba-813c84f9200a",
            licence: "CC BY",
            seriesID: "caminandes",
            episodeNumber: 2
        ),
        film(
            id: "caminandes-3",
            title: "Caminandes 3: Llamigos",
            year: 2016,
            minutes: 2,
            overview: "A hungry penguin wants the same berries.",
            tmdbID: 406956,
            imdbID: "tt7993892",
            posterPath: "/753kJbZ5iS7DUomTKX9qF5Cs5NY.jpg",
            backdropPath: "/tIX2BIhkhoFq1iwtHYzTSbHbe82.jpg",
            releaseDate: "2016-01-30",
            genres: ["Comedy"],
            uuid: "23f3ef79-15dc-44c5-aa45-cf92e78a4509",
            licence: "CC BY",
            seriesID: "caminandes",
            episodeNumber: 3
        ),
        film(
            id: "cosmos-laundromat",
            title: "Cosmos Laundromat",
            year: 2015,
            minutes: 12,
            overview: "On a lonely island, a sheep called Franck wants it all to end. Then a salesman offers him any life he likes.",
            tmdbID: 358332,
            imdbID: "tt4957236",
            posterPath: "/5ZXi0oitpEgAdoJglFTc5SZF9nt.jpg",
            backdropPath: "/f2wABsgj2lIR2dkDEfBZX8p4Iyk.jpg",
            releaseDate: "2015-08-10",
            genres: ["Fantasy"],
            uuid: "f507dfdc-e73e-45a4-9778-d758cbe1ce96",
            licence: "CC BY"
        ),
        film(
            id: "glass-half",
            title: "Glass Half",
            year: 2015,
            minutes: 3,
            overview: "Two amateur art critics argue their way around a gallery. One painting finally gets them to agree.",
            tmdbID: 420577,
            imdbID: "tt5243642",
            posterPath: "https://images.metahub.space/poster/medium/tt5243642/img",
            backdropPath: "https://images.metahub.space/background/medium/tt5243642/img",
            releaseDate: "2015-01-01",
            genres: ["Comedy"],
            uuid: "64222c8a-c4c7-4b3b-9850-7fb2078edcf6",
            licence: "CC BY"
        ),
        film(
            id: "tears-of-steel",
            title: "Tears of Steel",
            year: 2012,
            minutes: 12,
            overview: "A team tries to save Amsterdam from robots by rebuilding a moment from the past. It all depends on one old recording.",
            tmdbID: 133701,
            imdbID: "tt2285752",
            posterPath: "/8qy3jRmaHR7f8VZh3iXCqCWfFsH.jpg",
            backdropPath: "/fOy6SL5Zs2PFcNXwqEPIDPrLB1q.jpg",
            releaseDate: "2012-01-01",
            genres: ["Sci-Fi"],
            uuid: "8533ea43-4271-4a57-9694-e9d0b35e1aa1",
            licence: "CC BY"
        ),
        film(
            id: "sintel",
            title: "Sintel",
            year: 2010,
            minutes: 15,
            overview: "A lone girl named Sintel searches a frozen world for the dragon she raised. Finding Scales takes longer than she planned.",
            tmdbID: 45745,
            imdbID: "tt1727587",
            posterPath: "/4BMG9hk9NvSBeQvC82sVmVRK140.jpg",
            backdropPath: "/msqeiEyIRpPAtrCeRGFNZQ9tkJL.jpg",
            releaseDate: "2010-09-27",
            genres: ["Fantasy"],
            uuid: "0eb052d0-fd51-43e6-aa33-ecdbf77a5d40",
            licence: "CC BY"
        ),
        film(
            id: "big-buck-bunny",
            title: "Big Buck Bunny",
            year: 2008,
            minutes: 10,
            overview: "Big Buck wakes up to three forest critters set on making his day miserable. After they hurt a butterfly, he settles it with a few clever traps.",
            tmdbID: 10378,
            imdbID: "tt1254207",
            posterPath: "/i9jJzvoXET4D9pOkoEwncSdNNER.jpg",
            backdropPath: "/xtdybjRRZ15mCrPOvEld305myys.jpg",
            releaseDate: "2008-01-01",
            genres: ["Comedy"],
            uuid: "6402b77c-b61f-4a06-96ca-c8420a2becf4",
            licence: "CC BY"
        ),
        film(
            id: "elephants-dream",
            title: "Elephants Dream",
            year: 2006,
            minutes: 11,
            overview: "Emo and Proog walk through a strange machine world that keeps rebuilding itself. Proog says it is safe; Emo is not so sure.",
            tmdbID: 9761,
            imdbID: "tt0807840",
            posterPath: "https://images.metahub.space/poster/medium/tt0807840/img",
            backdropPath: "/9bJDwuhza19HQcYA99FeslLYmUm.jpg",
            releaseDate: "2006-03-24",
            genres: ["Sci-Fi"],
            uuid: "cccc3e60-0291-4ecc-aa56-39b2e2c7d0d5",
            licence: "CC BY"
        ),
        film(
            id: "agent-327",
            title: "Agent 327: Operation Barbershop",
            year: 2017,
            minutes: 4,
            overview: "Agent 327 follows a clue into a shady barbershop in Amsterdam. A mercenary is already on his tail.",
            tmdbID: 457784,
            imdbID: "tt6914802",
            posterPath: "/tSIMZK9XZSIb1dL3iQeTESEZvHw.jpg",
            backdropPath: "/aupI9kV5CawUp02XWnI2l7Ym9SH.jpg",
            releaseDate: "2017-05-15",
            genres: ["Action"],
            uuid: "264ff760-803e-430e-8d81-15648e904183",
            licence: "CC BY-ND"
        ),
        film(
            id: "hero",
            title: "HERO",
            year: 2018,
            minutes: 4,
            overview: "A fighter faces a simple question: what does it mean to be a true hero? Made with Blender’s Grease Pencil.",
            tmdbID: 615324,
            imdbID: "tt9129976",
            posterPath: "/udWCrPAYCzZh6rp48dGr90ohJ2v.jpg",
            backdropPath: "/7poXZZ6JZA0AN9nhXvt8JbzlX7T.jpg",
            releaseDate: "2018-04-16",
            genres: ["Animation"],
            uuid: "3eb93cab-79a2-4fd5-a636-d42e5c59ddea",
            licence: "CC BY"
        ),
        film(
            id: "wing-it",
            title: "Wing It!",
            year: 2023,
            minutes: 4,
            overview: "An uptight engineer gets an unexpected visit from a would-be pilot. Soon both are stuck inside an out-of-control space shuttle.",
            tmdbID: 1177628,
            imdbID: "tt29100749",
            posterPath: "https://images.metahub.space/poster/medium/tt29100749/img",
            backdropPath: "https://images.metahub.space/background/medium/tt29100749/img",
            releaseDate: "2023-01-01",
            genres: ["Comedy"],
            uuid: "bd0084a5-1d26-4816-ab5e-1bad9e2fb990",
            licence: "CC BY"
        ),
        film(
            id: "singularity",
            title: "Singularity",
            year: 2026,
            minutes: 6,
            overview: "A small creature’s icy home is swallowed by a cosmic event. It must find refuge among a group of luminous beings.",
            tmdbID: 1687677,
            imdbID: "tt42582042",
            posterPath: "/tsTGGB6NGVzHMuNXEV328jU0Eyx.jpg",
            backdropPath: "/kO1leUeopPmJRTeRxThR0eo15GE.jpg",
            releaseDate: "2026-05-08",
            genres: ["Sci-Fi"],
            uuid: "1ba07bbb-1456-4293-99a6-833fa450eda0",
            licence: "CC BY-SA"
        )
    ]

    private static func film(
        id: String,
        title: String,
        year: Int,
        minutes: Int,
        overview: String,
        tmdbID: Int,
        imdbID: String?,
        posterPath: String?,
        backdropPath: String?,
        releaseDate: String,
        genres: [String],
        uuid: String?,
        licence: String,
        seriesID: String? = nil,
        episodeNumber: Int? = nil
    ) -> BlenderStudioFilm {
        BlenderStudioFilm(
            id: id,
            title: title,
            year: year,
            minutes: minutes,
            overview: overview,
            tmdbID: tmdbID,
            imdbID: imdbID,
            posterPath: posterPath,
            backdropPath: backdropPath,
            releaseDate: releaseDate,
            genres: genres,
            uuid: uuid,
            licence: licence,
            credit: credit(licence: licence),
            seriesID: seriesID,
            episodeNumber: episodeNumber
        )
    }

    // MARK: - The little series

    static let caminandes = BlenderStudioSeries(
        id: "caminandes",
        title: "Caminandes",
        startYear: 2013,
        endYear: 2016,
        overview: "Koro the llama crosses Patagonia, and every meal comes with a fight.",
        genres: ["Comedy"],
        backdropPath: "/206A3X9EH42kmdQMECq90SbjHCn.jpg",
        episodes: films
            .filter { $0.seriesID == "caminandes" }
            .sorted { ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0) }
    )

    static let series: [BlenderStudioSeries] = [caminandes]

    // MARK: - Lookup

    static func film(id: String) -> BlenderStudioFilm? {
        films.first { $0.id == id }
    }

    static func series(id: String) -> BlenderStudioSeries? {
        series.first { $0.id == id }
    }

    /// The catalogue film that matches a Title opened from anywhere, by TMDB
    /// or IMDb id.
    static func film(matching title: Title) -> BlenderStudioFilm? {
        // TMDB numbers films and series separately, so a series can share a
        // film's number.
        guard title.kind == .movie else { return nil }
        if title.tmdbID > 0, let byTMDB = films.first(where: { $0.tmdbID == title.tmdbID }) {
            return byTMDB
        }
        guard let raw = title.externalIDs.imdbID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return films.first { $0.imdbID?.caseInsensitiveCompare(raw) == .orderedSame }
    }

    /// True when a Title is one of the built-in Blender Studio films.
    static func isBuiltIn(_ title: Title) -> Bool {
        film(matching: title) != nil
    }

    static func title(for film: BlenderStudioFilm) -> Title {
        Title(
            tmdbID: film.tmdbID,
            externalIDs: ExternalIDs(imdbID: film.imdbID),
            name: film.title,
            kind: .movie,
            overview: film.overview,
            posterPath: film.posterPath,
            backdropPath: film.backdropPath,
            releaseDate: film.releaseDate,
            genres: film.genres,
            runtimeMinutes: film.minutes
        )
    }

    /// What the film page shows when TMDB cannot be asked.
    static func details(for film: BlenderStudioFilm) -> TitleDetails {
        TitleDetails(title: title(for: film))
    }

    static func titles(enabled: Bool) -> [Title] {
        guard enabled else { return [] }
        return films.map(title(for:))
    }

    // MARK: - Studio page grid and shelves

    static var gridItems: [BlenderStudioGridItem] {
        var items: [BlenderStudioGridItem] = []
        let seriesAnchor = "the-daily-dweebs"
        for film in films {
            if film.seriesID == "caminandes" {
                if !items.contains(where: { $0.id == "series:caminandes" }) {
                    items.append(.series(caminandes))
                }
                continue
            }
            items.append(.film(film))
            if film.id == seriesAnchor {
                items.append(.series(caminandes))
            }
        }
        if !items.contains(where: { $0.id == "series:caminandes" }) {
            items.append(.series(caminandes))
        }
        return items
    }

    /// Headline on the Studio page, with the real count.
    static func headline(films: [BlenderStudioFilm] = BlenderStudioCatalog.films) -> String {
        let standalone = films.filter { $0.seriesID == nil }.count
        let hasSeries = films.contains { $0.seriesID != nil }
        let number = numberWord(standalone)
        if hasSeries {
            return "\(number) short films and a little series, free for everyone. They come with Vesper, so they play even before you add a source."
        }
        return "\(number) short films, free for everyone. They come with Vesper, so they play even before you add a source."
    }

    static func numberWord(_ value: Int) -> String {
        let words = [
            0: "No", 1: "One", 2: "Two", 3: "Three", 4: "Four", 5: "Five",
            6: "Six", 7: "Seven", 8: "Eight", 9: "Nine", 10: "Ten", 11: "Eleven",
            12: "Twelve", 13: "Thirteen", 14: "Fourteen", 15: "Fifteen",
            16: "Sixteen", 17: "Seventeen", 18: "Eighteen", 19: "Nineteen", 20: "Twenty"
        ]
        return words[value] ?? "\(value)"
    }

    private static func shelfItem(_ film: BlenderStudioFilm) -> BlenderStudioShelfItem {
        BlenderStudioShelfItem(
            id: "film:\(film.id)",
            title: film.title,
            subtitle: "\(film.year) · \(film.minutes) min",
            imageURL: TMDBImageURL.backdrop(film.backdropPath, size: "w780")
                ?? TMDBImageURL.poster(film.posterPath, size: "w500"),
            destination: .film(film)
        )
    }

    private static func shelfItem(_ series: BlenderStudioSeries) -> BlenderStudioShelfItem {
        let count = series.episodes.count
        return BlenderStudioShelfItem(
            id: "series:\(series.id)",
            title: series.title,
            subtitle: "\(series.genres.first ?? "Comedy") · \(count == 1 ? "1 episode" : "\(count) episodes")",
            imageURL: TMDBImageURL.backdrop(series.backdropPath, size: "w780"),
            destination: .series(series)
        )
    }

    /// Home's shelf starts with the four films the board shows.
    static var homeShelfItems: [BlenderStudioShelfItem] {
        let first = ["coffee-run", "glass-half", "sprite-fright", "sintel"]
        var items: [BlenderStudioShelfItem] = first.compactMap { film(id: $0).map(shelfItem) }
        items.insert(shelfItem(caminandes), at: min(4, items.count))
        for film in films where !first.contains(film.id) && film.seriesID == nil {
            items.append(shelfItem(film))
        }
        return items
    }

    /// "More from Blender Studio" on a film page.
    static func moreFromItems(excluding film: BlenderStudioFilm) -> [BlenderStudioShelfItem] {
        let boardOrder = [
            "coffee-run", "caminandes-3", "glass-half", "big-buck-bunny",
            "spring", "charge", "sintel", "cosmos-laundromat",
            "tears-of-steel", "elephants-dream", "sprite-fright", "agent-327",
            "hero", "wing-it", "singularity", "the-daily-dweebs", "caminandes-2", "caminandes-1"
        ]
        var items: [BlenderStudioShelfItem] = []
        for id in boardOrder {
            if id.hasPrefix("caminandes-") {
                if film.seriesID != "caminandes",
                   !items.contains(where: { $0.id == "series:caminandes" }) {
                    items.append(shelfItem(caminandes))
                }
                continue
            }
            guard let candidate = BlenderStudioCatalog.film(id: id),
                  candidate.id != film.id,
                  !(film.seriesID == "caminandes" && candidate.seriesID == "caminandes") else { continue }
            items.append(shelfItem(candidate))
        }
        return items
    }

    // MARK: - Search

    /// Every word typed so far starts a word of the title, or the query is
    /// the studio's own name.
    static func search(_ query: String, enabled: Bool = true) -> [Title] {
        guard enabled else { return [] }
        let typed = words(query)
        guard !typed.isEmpty else { return [] }
        let phrase = typed.joined(separator: " ")
        if phrase.count >= 4, "blender studio".hasPrefix(phrase) {
            return films.map(title(for:))
        }
        return films.filter { film in
            let names = words(film.title)
            return typed.allSatisfy { word in names.contains { $0.hasPrefix(word) } }
        }
        .map(title(for:))
    }

    /// Built-in films among what the internet found: the same film keeps its
    /// place, one it missed comes first when it is exactly what was typed and
    /// otherwise after the best four.
    static func merge(_ builtIn: [Title], into found: [Title], query: String) -> [Title] {
        var merged = found
        var exact: [Title] = []
        var others: [Title] = []
        for title in builtIn {
            if let same = merged.firstIndex(where: { isSame($0, title) }) {
                merged[same] = title
            } else if words(title.name) == words(query) {
                exact.append(title)
            } else {
                others.append(title)
            }
        }
        let firstIsExact = merged.first.map { words($0.name) == words(query) } ?? false
        merged.insert(contentsOf: exact, at: firstIsExact ? 1 : 0)
        merged.insert(contentsOf: others, at: min(4, merged.count))
        return merged
    }

    private static func isSame(_ lhs: Title, _ rhs: Title) -> Bool {
        if lhs.id == rhs.id { return true }
        guard let left = film(matching: lhs), let right = film(matching: rhs) else { return false }
        return left.id == right.id
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    // MARK: - Home

    /// What Home chooses "Three for tonight" from: every third day one of
    /// these films is third in line, otherwise they wait behind the rest.
    static func mixed(into found: [Title], finishedTitleIDs: Set<String>, day: Int) -> [Title] {
        let all = films.map(title(for:))
        let unfinished = all.filter { !finishedTitleIDs.contains($0.id) }
        let pool = unfinished.isEmpty ? all : unfinished
        let start = day % pool.count
        let turned = Array(pool[start...] + pool[..<start])
        guard day % 3 == 0, found.count > 2 else { return found + turned }
        var mixed = found
        mixed.insert(turned[0], at: 2)
        return mixed + turned.dropFirst()
    }
}
