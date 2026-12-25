import Foundation

/// The round face that stands for a Profile.
public enum ProfilePicture: Codable, Sendable, Hashable {
    /// A face from one of Blender Studio's open films, shipped with the app.
    case builtIn(String)
    /// Someone from the cast of a Title this Profile has watched.
    case person(path: String, name: String)
    /// A photo the viewer picked, stored small so backups can carry it.
    case photo(Data)

    /// Names of the faces in the asset catalog, in the order they are offered.
    public static let builtInNames = ["franck", "llama", "penguin", "spring", "sintel", "charge"]

    /// The Profile's own choice, or the first built-in face no other Profile
    /// uses, so two Profiles never look the same by accident.
    public static func shown(for profile: Profile, among profiles: [Profile]) -> ProfilePicture {
        if let picture = profile.picture { return picture }
        let undecided = profiles
            .filter { $0.picture == nil }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .firstIndex { $0.id == profile.id } ?? 0
        let free = unusedBuiltInNames(among: profiles)
        guard !free.isEmpty else {
            return .builtIn(builtInNames[undecided % builtInNames.count])
        }
        return .builtIn(free[undecided % free.count])
    }

    /// What a new Profile starts with.
    public static func suggestion(among profiles: [Profile]) -> ProfilePicture {
        let shown = Set(profiles.map { Self.shown(for: $0, among: profiles) })
        let free = builtInNames.map(ProfilePicture.builtIn).first { !shown.contains($0) }
        return free ?? .builtIn(builtInNames[profiles.count % builtInNames.count])
    }

    private static func unusedBuiltInNames(among profiles: [Profile]) -> [String] {
        let used = Set(profiles.compactMap(\.picture))
        return builtInNames.filter { !used.contains(.builtIn($0)) }
    }
}
