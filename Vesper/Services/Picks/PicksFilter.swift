import Foundation

/// What never becomes a Pick: Shorts, livestreams, gameplay, full courses,
/// tool updates and shouty titles.
enum PicksFilter {
    static let shortest = 5 * 60
    static let longest = 3 * 60 * 60

    static func allows(title: String) -> Bool {
        !isLeftOut(title) && !isShouty(title)
    }

    static func allows(seconds: Int) -> Bool {
        (shortest...longest).contains(seconds)
    }

    private static let leftOut: [String] = [
        // Shorts and livestreams
        "#shorts", "#short", "livestream", "live stream", "live q&a", "live now", "🔴", "24/7",
        // Gameplay
        "gameplay", "let's play", "lets play", "walkthrough", "playthrough", "speedrun attempt",
        // Full courses
        "full course", "crash course", "complete course", "for beginners", "full tutorial",
        "complete tutorial", "tutorial", "free masterclass", "bootcamp", "how to install", "how to use",
        // Tool updates
        "just released", "new update", "changes everything", "just dropped", "ai tools", "ai tool",
        "chatgpt", "claude", "gemini", "midjourney", "cursor ai", "gpt-", "copilot",
        // Not a video of its own
        "official trailer", "official teaser", "trailer |", "| trailer", "teaser", "giveaway",
        "#ad", "#sponsored", "merch", "coming soon", "announcement", "podcast ep", "unboxing",
        "live premiere", "compilation", "ambient", "hours of", "hour of", "side by side", "reacts to",
        "reaction", "full review", "camera review", "lens review", "vs.", "giving away"
    ]

    private static func isLeftOut(_ title: String) -> Bool {
        let text = title.lowercased().replacingOccurrences(of: "’", with: "'")
        return leftOut.contains { text.contains($0) }
    }

    private static let shouting: [String] = [
        "insane", "crazy", "shocking", "you won't believe", "game changer", "absurd", "mind-blowing",
        "mind blowing", "must watch", "gone wrong", "do this now", "watch before", "get rich", "$$"
    ]

    /// A whole headline in capitals, or a bait word shouted. A short title such
    /// as "DO HARD THINGS" is just a title.
    static func isShouty(_ title: String) -> Bool {
        let words = title.split { !$0.isLetter && $0 != "'" && $0 != "’" }
        let long = words.filter { $0.count > 3 }
        let capitals = long.filter { $0 == $0.uppercased() && $0 != $0.lowercased() }
        if words.count > 4, long.count >= 3, capitals.count * 10 >= long.count * 7 { return true }
        if title.contains("!!") { return true }

        let text = title.lowercased().replacingOccurrences(of: "’", with: "'")
        guard shouting.contains(where: { text.contains($0) }) else { return false }
        return title.contains("!") || !capitals.isEmpty
    }
}
