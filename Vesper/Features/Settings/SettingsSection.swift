import Foundation

/// The seven pages behind the list on the left of Settings.
enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case watching
    case suggestions
    case torrents
    case space
    case filmInformation
    case trackers
    case backup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .watching: return "Watching"
        case .suggestions: return "Suggestions"
        case .torrents: return "VPN and torrents"
        case .space: return "Space"
        case .filmInformation: return "Film information"
        case .trackers: return "Trakt and Simkl"
        case .backup: return "Backup"
        }
    }
}

/// Languages offered for sound and subtitles.
enum LanguageChoice {
    static let common: [(code: String, name: String)] = [
        ("en", "English"), ("hi", "Hindi"), ("es", "Spanish"), ("fr", "French"),
        ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"), ("ja", "Japanese"),
        ("ko", "Korean"), ("zh", "Chinese"), ("ar", "Arabic"), ("ru", "Russian")
    ]

    static func audioName(_ code: String?) -> String {
        code.map(name) ?? "Original"
    }

    static func subtitleName(_ code: String?) -> String {
        guard let code else { return "Same as this iPad" }
        return code == SubtitleTrackMatcher.offPreference ? "Off" : name(code)
    }

    private static func name(_ code: String) -> String {
        common.first { $0.code == code }?.name
            ?? Locale(identifier: "en").localizedString(forLanguageCode: code)
            ?? code
    }
}

/// What the Space page and its bar show.
struct SpaceSummary: Equatable {
    let downloadsBytes: Int64
    let cacheBytes: Int64
    let freeBytes: Int64

    private var total: Double { Double(max(1, downloadsBytes + cacheBytes + freeBytes)) }
    var downloadsFraction: Double { fraction(downloadsBytes) }
    var cacheFraction: Double { fraction(cacheBytes) }

    /// A sliver stays visible even when it is tiny next to the free space.
    private func fraction(_ bytes: Int64) -> Double {
        bytes > 0 ? max(0.01, Double(bytes) / total) : 0
    }

    static let limitChoicesGB = [5, 10, 20, 30, 50, 100]

    /// The usual sizes plus the one in use, so an older choice is never lost.
    static func limitChoices(current: Int) -> [Int] {
        Array(Set(limitChoicesGB + [current])).sorted()
    }
}

enum TrackerCopy {
    static func status(isSignedIn: Bool, lastSyncedAt: Date?, now: Date = Date()) -> String {
        guard isSignedIn else { return "Not signed in." }
        guard let lastSyncedAt else { return "Signed in. Not synced yet." }
        guard now.timeIntervalSince(lastSyncedAt) >= 60 else { return "Signed in. Synced just now." }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.unitsStyle = .full
        return "Signed in. Synced \(formatter.localizedString(for: lastSyncedAt, relativeTo: now))."
    }
}
