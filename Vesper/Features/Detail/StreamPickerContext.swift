import Foundation

enum StreamPickerPurpose: String, Hashable, Sendable {
    case play
    case download
}

/// What the Stream page is choosing a Stream for.
struct StreamPickerContext: Identifiable, Hashable {
    let id = UUID()
    let title: Title
    let episode: Episode?
    let nextEpisode: Episode?
    let purpose: StreamPickerPurpose
    var initialMessage: String? = nil
    var fromBeginning = false
    /// Play was pressed and failed only because the VPN-only rule blocks
    /// every torrent; once the VPN is on it starts by itself.
    var resumesPlaybackOnVPN = false
}
