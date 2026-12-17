import Foundation

// MARK: - Kind-aware Title identity

/// Kind-aware identity for a Title. `Title.id` is `tmdb:<n>` for both movies
/// and series, so a movie and a series can share the same numeric `tmdbID`.
/// Recommendations therefore key everything by kind + tmdbID, plus IMDb ID
/// when known. `Title.id` itself is left untouched because persisted Watch
/// Progress and Library records depend on it.
public struct TitleIdentity: Codable, Sendable, Hashable {
    public var kind: TitleKind
    public var tmdbID: Int
    public var imdbID: String?

    /// Stable string key, e.g. `movie:550` or `series:550`.
    public var key: String { "\(kind.rawValue):\(tmdbID)" }

    /// Lowercased IMDb ID used for cross-source equality checks.
    public var normalizedIMDbID: String? {
        guard let imdbID else { return nil }
        let trimmed = imdbID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    public init(kind: TitleKind, tmdbID: Int, imdbID: String? = nil) {
        self.kind = kind
        self.tmdbID = tmdbID
        self.imdbID = imdbID
    }

    public init(title: Title) {
        self.init(kind: title.kind, tmdbID: title.tmdbID, imdbID: title.imdbID)
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case tmdbID
        case imdbID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decodeIfPresent(TitleKind.self, forKey: .kind) ?? .movie
        self.tmdbID = try container.decodeIfPresent(Int.self, forKey: .tmdbID) ?? 0
        self.imdbID = try container.decodeIfPresent(String.self, forKey: .imdbID)
    }
}

// MARK: - Explicit feedback

public enum RecommendationFeedbackKind: String, Codable, Sendable, CaseIterable, Hashable {
    /// Explicit thumbs-up ("Love it").
    case liked
    /// Explicit thumbs-down ("Not for me").
    case disliked
    /// "Not Interested" from a shelf or detail page. Excludes the Title.
    case dismissed
    /// Manually marked watched from a card menu.
    case watched
}

/// A Profile's explicit signal for one Title. At most one record exists per
/// kind-aware identity; the latest action replaces the previous one.
public struct RecommendationFeedback: Codable, Sendable, Hashable, Identifiable {
    public var kind: RecommendationFeedbackKind
    public var titleKind: TitleKind
    public var tmdbID: Int
    public var imdbID: String?
    public var name: String
    /// Snapshot of the Title so feedback keeps working offline and for cold
    /// start even when TMDB/Cinemeta cannot be reached.
    public var title: Title?
    public var updatedAt: Date

    public var identity: TitleIdentity {
        TitleIdentity(kind: titleKind, tmdbID: tmdbID, imdbID: imdbID)
    }

    public var titleKey: String { identity.key }
    public var id: String { titleKey }

    public init(
        kind: RecommendationFeedbackKind,
        title: Title,
        updatedAt: Date = Date()
    ) {
        self.kind = kind
        self.titleKind = title.kind
        self.tmdbID = title.tmdbID
        self.imdbID = title.imdbID
        self.name = title.name
        self.title = title
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case titleKind
        case tmdbID
        case imdbID
        case name
        case title
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decodeIfPresent(RecommendationFeedbackKind.self, forKey: .kind) ?? .dismissed
        self.title = try container.decodeIfPresent(Title.self, forKey: .title)
        self.titleKind = try container.decodeIfPresent(TitleKind.self, forKey: .titleKind)
            ?? title?.kind
            ?? .movie
        self.tmdbID = try container.decodeIfPresent(Int.self, forKey: .tmdbID)
            ?? title?.tmdbID
            ?? 0
        self.imdbID = try container.decodeIfPresent(String.self, forKey: .imdbID)
            ?? title?.imdbID
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
            ?? title?.name
            ?? "Untitled"
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(titleKind, forKey: .titleKind)
        try container.encode(tmdbID, forKey: .tmdbID)
        try container.encodeIfPresent(imdbID, forKey: .imdbID)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

// MARK: - Onboarding / preference state

/// Per-Profile recommendation preferences and onboarding progress.
public struct RecommendationOnboardingState: Codable, Sendable, Hashable {
    /// "Personalized recommendations" switch in Settings.
    public var isEnabled: Bool
    /// Whether the cold-start "Pick a few you like" card was dismissed.
    public var isPickerDismissed: Bool
    /// When the Profile first provided an explicit preference.
    public var seededAt: Date?

    public init(
        isEnabled: Bool = true,
        isPickerDismissed: Bool = false,
        seededAt: Date? = nil
    ) {
        self.isEnabled = isEnabled
        self.isPickerDismissed = isPickerDismissed
        self.seededAt = seededAt
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case isPickerDismissed
        case seededAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.isPickerDismissed = try container.decodeIfPresent(Bool.self, forKey: .isPickerDismissed) ?? false
        self.seededAt = try container.decodeIfPresent(Date.self, forKey: .seededAt)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(isPickerDismissed, forKey: .isPickerDismissed)
        try container.encodeIfPresent(seededAt, forKey: .seededAt)
    }
}

/// All recommendation state owned by one Profile: explicit feedback and
/// onboarding preferences. Stored inside the Profile's `state.json`, so it is
/// isolated between Profiles, included in backups, and removed with the
/// Profile.
public struct ProfileRecommendationState: Codable, Sendable, Hashable {
    public var feedback: [RecommendationFeedback]
    public var onboarding: RecommendationOnboardingState

    public init(
        feedback: [RecommendationFeedback] = [],
        onboarding: RecommendationOnboardingState = RecommendationOnboardingState()
    ) {
        self.feedback = feedback
        self.onboarding = onboarding
    }

    public var feedbackByKey: [String: RecommendationFeedback] {
        Dictionary(feedback.map { ($0.titleKey, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    public func feedback(for identity: TitleIdentity) -> RecommendationFeedback? {
        feedback.first { $0.titleKey == identity.key }
    }

    public func feedback(for identity: TitleIdentity, kind: RecommendationFeedbackKind) -> RecommendationFeedback? {
        feedback.first { $0.titleKey == identity.key && $0.kind == kind }
    }

    private enum CodingKeys: String, CodingKey {
        case feedback
        case onboarding
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.feedback = try container.decodeIfPresent([RecommendationFeedback].self, forKey: .feedback) ?? []
        self.onboarding = try container.decodeIfPresent(RecommendationOnboardingState.self, forKey: .onboarding)
            ?? RecommendationOnboardingState()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(feedback, forKey: .feedback)
        try container.encode(onboarding, forKey: .onboarding)
    }
}
