import Foundation

/// The sentences Picks explain themselves with. Each one is only said when it
/// is true.
enum PicksWords {
    /// "Why this is here", three at most.
    static func reasons(for video: PickVideo, state: PicksState, now: Date) -> [String] {
        var lines: [String] = []
        if let about = PickChannels.channel(id: video.channelID, in: state)?.about {
            lines.append(about)
        } else if state.addedChannels.contains(where: { $0.id == video.channelID }) {
            lines.append("You added \(video.channelName) yourself")
        }
        if let personal = personalReason(for: video, state: state, now: now) { lines.append(personal) }
        if let seconds = video.seconds { lines.append(lengthReason(seconds)) }
        return lines
    }

    private static func personalReason(for video: PickVideo, state: PicksState, now: Date) -> String? {
        if video.isOutside { return "From outside your usual, so your picks never get narrow" }
        let month = state.events.filter { now.timeIntervalSince($0.date) < 30 * 86_400 && $0.video.id != video.id }
        if month.contains(where: { $0.video.channelID == video.channelID && $0.kind == .loved }) {
            return "You loved another one from \(video.channelName)"
        }
        let sameChannel = month.filter { $0.video.channelID == video.channelID && $0.kind == .finished }.count
        if sameChannel == 1 { return "You finished another one from \(video.channelName) this month" }
        if sameChannel > 1 { return "You finished \(word(sameChannel)) from \(video.channelName) this month" }
        if month.contains(where: { $0.video.channelID == video.channelID && $0.kind == .saved }) {
            return "You saved another one from \(video.channelName)"
        }
        let sameTheme = month.filter { $0.video.theme == video.theme && !$0.video.isOutside && $0.kind == .finished }.count
        if sameTheme > 1 { return "You finished \(word(sameTheme)) \(video.theme.plural) this month" }
        if state.amount(of: video.theme) == .more { return "You asked for more \(video.theme.plural)" }
        if let published = video.published {
            let days = Calendar.current.dateComponents(
                [.day], from: Calendar.current.startOfDay(for: published), to: Calendar.current.startOfDay(for: now)
            ).day ?? .max
            switch days {
            case ...0: return "New today"
            case 1: return "New since yesterday"
            case 2...7: return "New this week"
            case 730...: return "From \(Calendar.current.component(.year, from: published)), and still worth it"
            default: break
            }
        }
        return nil
    }

    static func lengthReason(_ seconds: Int) -> String {
        switch PickLength(seconds: seconds) {
        case .short: return "Short enough for a weeknight"
        case .half: return "About as long as an episode"
        case .long: return "Long enough to be your evening"
        }
    }

    static func word(_ number: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return words.indices.contains(number) ? words[number] : "\(number)"
    }

    /// "Today", "Yesterday", "Monday", "3 Dec".
    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        switch days {
        case ...0: return "Today"
        case 1: return "Yesterday"
        case 2...6: return date.formatted(.dateTime.weekday(.wide))
        default: return date.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    /// "What it has worked out". Empty until there is enough to go on.
    static func workedOut(_ state: PicksState, now: Date = Date(), calendar: Calendar = .current) -> [String] {
        var lines: [String] = []
        let finished = state.events.filter { $0.kind == .finished }
        let byTheme = Dictionary(grouping: finished.filter { !$0.video.isOutside }, by: \.video.theme).mapValues(\.count)
        if let best = byTheme.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }), best.value >= 2 {
            lines.append("You finish \(best.key.plural).")
        }
        let byChannel = Dictionary(grouping: finished, by: \.video.channelName).mapValues(\.count)
        if let best = byChannel.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value >= 2 {
            lines.append("You come back to \(best.key).")
        }
        // Something stopped this week may still be finished.
        let dropped = state.events.filter {
            $0.kind == .notForMe || ($0.kind == .stopped && now.timeIntervalSince($0.date) > 7 * 86_400)
        }
        let droppedThemes = Dictionary(grouping: dropped.filter { !$0.video.isOutside }, by: \.video.theme).mapValues(\.count)
        if let worst = droppedThemes.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }),
           worst.value >= 3, worst.value > byTheme[worst.key, default: 0] {
            lines.append("You often drop \(worst.key.plural).")
        }
        let weeknights = finished.filter { !calendar.isDateInWeekend($0.date) }.compactMap(\.video.seconds).sorted()
        if weeknights.count >= 3 {
            lines.append("On weekdays you finish videos of about \(PickLength.text(weeknights[weeknights.count / 2])).")
        }
        return lines
    }
}
