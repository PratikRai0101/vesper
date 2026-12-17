import Foundation

/// Decides whether the torrent engine (and with it DHT) may be warmed up in
/// the background after launch.
public enum TorrentPrewarmPolicy {
    public static func hasTorrentCapableSource(addons: [Addon], plugins: [Plugin]) -> Bool {
        let hasStreamAddon = addons.contains { addon in
            guard addon.isEnabled else { return false }
            return addon.resources.isEmpty
                || addon.resources.contains { $0.lowercased() == "stream" }
        }
        return hasStreamAddon || plugins.contains(where: \.isEnabled)
    }

    public static func shouldPrewarm(
        settings: AppSettings,
        guard networkGuard: P2PNetworkGuard,
        addons: [Addon],
        plugins: [Plugin]
    ) -> Bool {
        guard hasTorrentCapableSource(addons: addons, plugins: plugins) else {
            return false
        }
        return networkGuard.decision(settings: settings).isAllowed
    }
}
