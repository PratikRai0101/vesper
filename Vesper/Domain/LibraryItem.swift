import Foundation

/// A Profile's personal saved collection of Titles to watch or track.
public struct LibraryItem: Codable, Sendable, Identifiable, Hashable {
    public var profileID: UUID
    public var title: Title
    public var addedAt: Date
    public var lastOpenedAt: Date?
    public var note: String?

    public var id: String { "\(profileID.uuidString.lowercased()):\(title.id)" }

    public init(
        profileID: UUID,
        title: Title,
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        note: String? = nil
    ) {
        self.profileID = profileID
        self.title = title
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.note = note
    }
}
