import Foundation

public enum ScrobbleAction: String, Codable, Sendable, CaseIterable {
    case start
    case pause
    case stop
}

public enum TrackerAPIError: Error, LocalizedError, Equatable {
    case missingClientCredentials
    case invalidURL
    case invalidTarget
    case invalidResponse
    case httpStatus(Int, String?)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingClientCredentials:
            return "Tracker client credentials are not configured."
        case .invalidURL:
            return "Could not build a tracker request URL."
        case .invalidTarget:
            return "This Watch Progress target cannot be sent to the tracker."
        case .invalidResponse:
            return "The tracker returned an unexpected response."
        case .httpStatus(let status, let message):
            if let message, !message.isEmpty {
                return "Tracker request failed with HTTP status \(status): \(message)"
            }
            return "Tracker request failed with HTTP status \(status)."
        case .decodingFailed(let message):
            return "Could not decode tracker response: \(message)"
        }
    }
}

public struct TraktDeviceCode: Codable, Sendable, Equatable {
    public var deviceCode: String
    public var userCode: String
    public var verificationURL: URL?
    public var expiresIn: Int
    public var interval: Int

    public init(
        deviceCode: String,
        userCode: String,
        verificationURL: URL? = nil,
        expiresIn: Int = 600,
        interval: Int = 5
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

public enum TraktDevicePollResult: Sendable, Equatable {
    case authorized(TrackerCredentials)
    case pending
    case slowDown
    case expired
    case denied
}

public struct TraktPlaybackProgress: Codable, Sendable, Equatable {
    public var target: WatchTarget
    public var progressPercent: Double
    public var updatedAt: Date

    public init(target: WatchTarget, progressPercent: Double, updatedAt: Date) {
        self.target = target
        self.progressPercent = progressPercent
        self.updatedAt = updatedAt
    }
}

public struct SimklPinCode: Codable, Sendable, Equatable {
    public var userCode: String
    public var verificationURL: URL?
    public var expiresIn: Int
    public var interval: Int

    public init(
        userCode: String,
        verificationURL: URL? = nil,
        expiresIn: Int = 900,
        interval: Int = 5
    ) {
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

public enum SimklPinPollResult: Sendable, Equatable {
    case authorized(TrackerCredentials)
    case pending
    case expired
}

public struct SimklWatchedEpisode: Codable, Sendable, Equatable {
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var watchedAt: Date

    public init(seasonNumber: Int, episodeNumber: Int, watchedAt: Date) {
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.watchedAt = watchedAt
    }
}

public struct SimklMediaItem: Codable, Sendable, Equatable {
    public var title: Title
    public var status: String?
    public var addedToWatchlistAt: Date?
    public var lastWatchedAt: Date?
    public var watchedEpisodes: [SimklWatchedEpisode]

    public init(
        title: Title,
        status: String? = nil,
        addedToWatchlistAt: Date? = nil,
        lastWatchedAt: Date? = nil,
        watchedEpisodes: [SimklWatchedEpisode] = []
    ) {
        self.title = title
        self.status = status
        self.addedToWatchlistAt = addedToWatchlistAt
        self.lastWatchedAt = lastWatchedAt
        self.watchedEpisodes = watchedEpisodes
    }
}

// MARK: - Shared internal helpers

enum TrackerParsing {
    static func tmdbID(from titleID: String) -> Int? {
        let parts = titleID.split(separator: ":")
        if parts.count >= 2, parts[0].lowercased() == "tmdb", let id = Int(parts[1]) {
            return id
        }
        if let last = parts.last, let id = Int(last) {
            return id
        }
        return nil
    }

    static func year(from releaseDate: String?) -> Int? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        return Int(releaseDate.prefix(4))
    }

    static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func int64(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let number = value as? NSNumber { return number.int64Value }
        if let string = value as? String { return Int64(string) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func parseDate(_ value: Any?) -> Date? {
        guard let string = nonEmptyString(value) else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: string) { return date }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: string)
    }

    static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func errorMessage(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let message = nonEmptyString(root["error_description"])
            ?? nonEmptyString(root["message"])
            ?? nonEmptyString(root["error"])
        guard let message else { return nil }
        return String(message.prefix(200))
    }

    static func jsonObject(from data: Data) throws -> [String: Any] {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw TrackerAPIError.decodingFailed("Invalid JSON")
        }
        guard let dictionary = root as? [String: Any] else {
            throw TrackerAPIError.invalidResponse
        }
        return dictionary
    }

    static func jsonArray(from data: Data) throws -> [[String: Any]] {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw TrackerAPIError.decodingFailed("Invalid JSON")
        }
        guard let array = root as? [[String: Any]] else {
            throw TrackerAPIError.invalidResponse
        }
        return array
    }
}
