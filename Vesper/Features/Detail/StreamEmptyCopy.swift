import Foundation

/// Wording for the Stream page's live status and the two empty states.
enum StreamEmptyCopy {
    static func pendingLabel(_ pending: Int) -> String {
        if pending == 1 { return "Still checking 1 source" }
        if pending > 1 { return "Still checking \(pending) sources" }
        return "Still checking sources"
    }

    static func allStreamsTitle(_ count: Int) -> String {
        count == 1 ? "All 1 stream" : "All \(count) streams"
    }

    static func streamCountLabel(_ count: Int) -> String {
        count == 1 ? "1 stream" : "\(count) streams"
    }

    static func subtitle(title: Title, episode: Episode?) -> String {
        guard let episode else { return title.name }
        return "\(title.name), episode \(episode.episodeNumber): \(episode.name)"
    }

    static func noStreamsTitle(title: Title) -> String {
        "No streams for \(title.name) yet"
    }

    static func vpnTitle() -> String {
        "Turn on your VPN first"
    }

    static func vpnMessage(title: Title) -> String {
        "Every stream for \(title.name) is a torrent, and you asked Vesper to use those only with a VPN on."
    }

    static func vpnFootnote() -> String {
        "Open your VPN app, then come back. It starts by itself."
    }

    /// "Two of your sources had nothing, and My home server didn’t answer."
    static func emptyMessage(statuses: [StreamSourceStatus], hasSources: Bool) -> String {
        guard hasSources else {
            return "You don’t have any sources yet. Add an Addon or Plugin in Sources."
        }
        let empty = statuses.filter(\.hadNothing)
        let silent = statuses.filter(\.didNotAnswer)
        guard !empty.isEmpty || !silent.isEmpty else {
            return "None of your sources returned a stream."
        }

        let emptyClause: String?
        if empty.isEmpty {
            emptyClause = nil
        } else if empty.count == 1 {
            emptyClause = "\(empty[0].name) had nothing"
        } else {
            emptyClause = "\(numberWord(empty.count)) of your sources had nothing"
        }

        let silentClause: String?
        if silent.isEmpty {
            silentClause = nil
        } else {
            let names = joinedNames(silent.map(\.name))
            silentClause = "\(names) didn’t answer"
        }

        switch (emptyClause, silentClause) {
        case (.some(let left), .some(let right)):
            return "\(left), and \(right)."
        case (.some(let left), nil):
            return "\(left)."
        case (nil, .some(let right)):
            return "\(right)."
        case (nil, nil):
            return "None of your sources returned a stream."
        }
    }

    private static func joinedNames(_ names: [String]) -> String {
        if names.count <= 1 { return names.first ?? "A source" }
        if names.count == 2 { return "\(names[0]) and \(names[1])" }
        return names.dropLast().joined(separator: ", ") + " and \(names.last ?? "")"
    }

    private static func numberWord(_ count: Int) -> String {
        let words = [
            0: "No", 1: "One", 2: "Two", 3: "Three", 4: "Four", 5: "Five",
            6: "Six", 7: "Seven", 8: "Eight", 9: "Nine", 10: "Ten"
        ]
        return words[count] ?? "\(count)"
    }
}

/// A Title offered under "Three you can play now" in the no-Streams empty
/// state. Finished Downloads come first.
struct PlayableNowItem: Identifiable, Equatable, Hashable {
    enum Kind: Equatable, Hashable {
        case download
        case streams(Int)
    }

    let title: Title
    let kind: Kind

    var id: String { title.id }

    var eyebrow: String {
        switch kind {
        case .download:
            return "On this iPad"
        case .streams(let count):
            return StreamEmptyCopy.streamCountLabel(count)
        }
    }
}

struct PlayableNowCandidate: Equatable {
    let title: Title
    let streamCount: Int
}

enum PlayableNowPlanner {
    /// Finished Downloads first, then Titles with playable Streams; never the
    /// current Title twice and never more than three.
    static func plan(
        downloads: [Title],
        available: [PlayableNowCandidate],
        excludingTitleID: String
    ) -> [PlayableNowItem] {
        var seen = Set<String>([excludingTitleID])
        var items: [PlayableNowItem] = []
        func canAdd(_ title: Title) -> Bool {
            guard !seen.contains(title.id) else { return false }
            // At most one Blender Studio film among the three.
            if BlenderStudioCatalog.isBuiltIn(title),
               items.contains(where: { BlenderStudioCatalog.isBuiltIn($0.title) }) {
                return false
            }
            return true
        }
        for title in downloads {
            guard canAdd(title) else { continue }
            seen.insert(title.id)
            items.append(PlayableNowItem(title: title, kind: .download))
            if items.count == 3 { return items }
        }
        for candidate in available {
            guard candidate.streamCount > 0, canAdd(candidate.title) else { continue }
            seen.insert(candidate.title.id)
            items.append(PlayableNowItem(title: candidate.title, kind: .streams(candidate.streamCount)))
            if items.count == 3 { return items }
        }
        return items
    }
}
