import Foundation

/// The words Sources uses for what each one brings.
enum SourceCopy {
    static let blenderStudioGives = "Short films, free to watch"

    static func gives(_ addon: Addon) -> String {
        let resources = Set(addon.resources.map { $0.lowercased() })
        let hasStreams = resources.contains("stream")
        let hasCatalogs = resources.contains("catalog") || !addon.catalogs.isEmpty
        var parts: [String] = []
        if resources.contains("meta") && !hasStreams {
            parts = ["posters", "descriptions"]
        } else if hasCatalogs {
            parts = kinds(addon)
        }
        if hasStreams { parts.append("streams") }
        if resources.contains("subtitles") { parts.append("subtitles") }
        return parts.isEmpty ? "Addon" : sentence(parts)
    }

    private static func kinds(_ addon: Addon) -> [String] {
        let types = (addon.types + addon.catalogs.map(\.type)).map { $0.lowercased() }
        var kinds: [String] = []
        for type in types {
            let name: String
            switch type {
            case "movie": name = "films"
            case "series": name = "series"
            case let anime where anime.hasPrefix("anime"): name = "anime"
            case "tv", "channel", "events": name = "live TV"
            default: continue
            }
            if !kinds.contains(name) { kinds.append(name) }
        }
        return kinds
    }

    static func gives(_ plugin: Plugin, repositories: [PluginRepository]) -> String {
        guard let repository = repositories.first(where: { $0.id == plugin.repositoryID }) else { return "Streams" }
        return "Streams, from “\(repository.name)”"
    }

    /// "Addon · films and streams"
    static func preview(_ addon: Addon) -> String {
        let text = gives(addon)
        guard text != "Addon" else { return text }
        return "Addon · " + text.prefix(1).lowercased() + text.dropFirst()
    }

    static func preview(pluginCount: Int) -> String {
        "Plugin repository · " + count(pluginCount, "plugin")
    }

    /// "Added 3 addons", "Added 2 sources" for a mix.
    static func doneTitle(_ result: SourceImportResult) -> String {
        let added = result.items.filter { $0.outcome == .installed }
        guard !added.isEmpty else {
            return result.failedCount == 0 ? "Nothing new to add" : "Nothing was added"
        }
        let word: String
        if added.allSatisfy({ $0.kind == .stremioAddon }) {
            word = "addon"
        } else if added.allSatisfy({ $0.kind == .pluginRepository }) {
            word = "plugin repository"
        } else {
            word = "source"
        }
        return "Added " + count(added.count, word)
    }

    static func doneSubtitle(_ result: SourceImportResult) -> String? {
        var lines: [String] = []
        if result.items.contains(where: { $0.outcome == .installed && $0.kind == .stremioAddon }) {
            lines.append("Turn off any you don’t want.")
        }
        if result.tmdbAPIKeyApplied { lines.append("Your TMDB key came with it.") }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// The address without "https://" and a manifest's file name.
    static func shortAddress(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host else { return address }
        let path = url.path.replacingOccurrences(of: "/manifest.json", with: "")
        return path.count > 1 ? host + path : host
    }

    private static func count(_ value: Int, _ word: String) -> String {
        if value == 1 { return "1 \(word)" }
        return word.hasSuffix("y") ? "\(value) \(word.dropLast())ies" : "\(value) \(word)s"
    }

    private static func sentence(_ parts: [String]) -> String {
        let text = parts.count > 1
            ? parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
            : parts[0]
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
