import Foundation

public struct SyncSummary: Sendable, Equatable {
    public var profileID: UUID
    public var syncedTrakt: Bool
    public var syncedSimkl: Bool
    public var mergedWatchProgressCount: Int
    public var mergedLibraryCount: Int
    public var errors: [String]

    public init(
        profileID: UUID,
        syncedTrakt: Bool = false,
        syncedSimkl: Bool = false,
        mergedWatchProgressCount: Int = 0,
        mergedLibraryCount: Int = 0,
        errors: [String] = []
    ) {
        self.profileID = profileID
        self.syncedTrakt = syncedTrakt
        self.syncedSimkl = syncedSimkl
        self.mergedWatchProgressCount = mergedWatchProgressCount
        self.mergedLibraryCount = mergedLibraryCount
        self.errors = errors
    }
}

/// Coordinates per-Profile two-way sync with Trakt and Simkl while keeping
/// local disk state as the source of truth (ADR-0004). Trackers without
/// credentials on the active Profile are skipped silently.
@MainActor
public final class SyncCoordinator {
    public let traktClient: TraktClient?
    public let simklClient: SimklClient?

    public init(
        traktClient: TraktClient? = nil,
        simklClient: SimklClient? = nil
    ) {
        self.traktClient = traktClient
        self.simklClient = simklClient
    }

    public func syncActiveProfile(using profileManager: ProfileManager) async throws -> SyncSummary {
        if !profileManager.isBootstrapped {
            try await profileManager.bootstrap()
        }
        guard let profileID = profileManager.activeProfileID else {
            throw ProfileManagerError.noActiveProfile
        }
        return try await sync(profileID: profileID, using: profileManager)
    }

    public func sync(profileID: UUID, using profileManager: ProfileManager) async throws -> SyncSummary {
        if !profileManager.isBootstrapped {
            try await profileManager.bootstrap()
        }
        guard let profile = profileManager.profiles.first(where: { $0.id == profileID }) else {
            throw ProfileManagerError.profileNotFound
        }

        var summary = SyncSummary(profileID: profile.id)
        let lastSyncedAt = profile.lastSyncedAt

        if let credentials = profile.traktCredentials,
           !credentials.accessToken.isEmpty,
           let client = traktClient {
            do {
                let result = try await syncTrakt(
                    profileID: profile.id,
                    credentials: credentials,
                    client: client,
                    manager: profileManager,
                    lastSyncedAt: lastSyncedAt
                )
                summary.syncedTrakt = true
                summary.mergedWatchProgressCount += result.progressMerged
                summary.mergedLibraryCount += result.libraryMerged
            } catch {
                summary.errors.append("Trakt: \(error.localizedDescription)")
            }
        }

        if let credentials = profile.simklCredentials,
           !credentials.accessToken.isEmpty,
           let client = simklClient {
            do {
                let result = try await syncSimkl(
                    profileID: profile.id,
                    credentials: credentials,
                    client: client,
                    manager: profileManager,
                    lastSyncedAt: lastSyncedAt
                )
                summary.syncedSimkl = true
                summary.mergedWatchProgressCount += result.progressMerged
                summary.mergedLibraryCount += result.libraryMerged
            } catch {
                summary.errors.append("Simkl: \(error.localizedDescription)")
            }
        }

        if summary.syncedTrakt || summary.syncedSimkl {
            var updatedProfile = profile
            updatedProfile.lastSyncedAt = Date()
            try await profileManager.updateProfile(updatedProfile)
        }
        return summary
    }

    // MARK: - Trakt

    private func syncTrakt(
        profileID: UUID,
        credentials: TrackerCredentials,
        client: TraktClient,
        manager: ProfileManager,
        lastSyncedAt: Date?
    ) async throws -> (progressMerged: Int, libraryMerged: Int) {
        let cutoff = lastSyncedAt ?? .distantPast
        let remotePlayback = try await client.fetchPlaybackProgress(accessToken: credentials.accessToken)

        let localBefore = manager.watchProgress(for: profileID)
        var localByTarget: [String: WatchProgress] = [:]
        for item in localBefore {
            localByTarget[item.target.id] = item
        }

        var mergedTargetIDs = Set<String>()
        var progressMerged = 0
        for remote in remotePlayback {
            if let existing = localByTarget[remote.target.id],
               existing.updatedAt >= remote.updatedAt {
                continue
            }
            let baseDuration = localByTarget[remote.target.id]?.durationSeconds ?? 0
            let duration = baseDuration > 0 ? baseDuration : 100
            let clampedPercent = min(100, max(0, remote.progressPercent))
            let position = duration * clampedPercent / 100
            let updated = WatchProgress(
                profileID: profileID,
                target: remote.target,
                positionSeconds: position,
                durationSeconds: duration,
                isCompleted: clampedPercent >= 90,
                updatedAt: remote.updatedAt
            )
            try await manager.upsertWatchProgress(updated)
            localByTarget[remote.target.id] = updated
            mergedTargetIDs.insert(remote.target.id)
            progressMerged += 1
        }

        let remoteWatchlist = try await client.fetchWatchlist(accessToken: credentials.accessToken)
        var localLibrary = manager.library(for: profileID)
        var localLibraryIDs = Set(localLibrary.map(\.title.id))
        let remoteIDs = Set(remoteWatchlist.map(\.id))
        var libraryMerged = 0
        for title in remoteWatchlist where !localLibraryIDs.contains(title.id) {
            let added = try await manager.addToLibrary(title, for: profileID)
            localLibrary.append(added)
            localLibraryIDs.insert(title.id)
            libraryMerged += 1
        }

        var titlesByID: [String: Title] = [:]
        for item in localLibrary { titlesByID[item.title.id] = item.title }
        for title in remoteWatchlist { titlesByID[title.id] = title }

        for progress in localByTarget.values
        where !mergedTargetIDs.contains(progress.target.id) && progress.updatedAt > cutoff {
            let title = titlesByID[progress.target.titleID]
            if progress.isCompleted {
                try await client.scrobble(
                    action: .stop,
                    target: progress.target,
                    progress: 100,
                    accessToken: credentials.accessToken,
                    title: title
                )
            } else if progress.positionSeconds > 0 {
                try await client.scrobble(
                    action: .pause,
                    target: progress.target,
                    progress: progress.progressFraction * 100,
                    accessToken: credentials.accessToken,
                    title: title
                )
            }
        }

        for item in localLibrary
        where item.addedAt > cutoff && !remoteIDs.contains(item.title.id) {
            try await client.addToWatchlist(
                title: item.title,
                accessToken: credentials.accessToken
            )
        }

        return (progressMerged, libraryMerged)
    }

    // MARK: - Simkl

    private func syncSimkl(
        profileID: UUID,
        credentials: TrackerCredentials,
        client: SimklClient,
        manager: ProfileManager,
        lastSyncedAt: Date?
    ) async throws -> (progressMerged: Int, libraryMerged: Int) {
        let cutoff = lastSyncedAt ?? .distantPast
        let remoteItems = try await client.fetchAllItems(accessToken: credentials.accessToken)

        let localBefore = manager.watchProgress(for: profileID)
        var localByTarget: [String: WatchProgress] = [:]
        for item in localBefore {
            localByTarget[item.target.id] = item
        }
        var mergedTargetIDs = Set<String>()
        var progressMerged = 0

        var localLibrary = manager.library(for: profileID)
        var localLibraryIDs = Set(localLibrary.map(\.title.id))
        var remoteLibraryIDs = Set<String>()
        var libraryMerged = 0
        var titlesByID: [String: Title] = [:]
        for item in localLibrary { titlesByID[item.title.id] = item.title }

        for item in remoteItems {
            titlesByID[item.title.id] = item.title
            let status = item.status?.lowercased()
            let isLibraryCandidate: Bool = {
                guard let status else { return false }
                return status != "completed" && status != "dropped" && status != "notinteresting"
            }()
            if isLibraryCandidate {
                remoteLibraryIDs.insert(item.title.id)
                if !localLibraryIDs.contains(item.title.id) {
                    let added = try await manager.addToLibrary(item.title, for: profileID)
                    localLibrary.append(added)
                    localLibraryIDs.insert(item.title.id)
                    libraryMerged += 1
                }
            }

            for episode in item.watchedEpisodes {
                let target = WatchTarget.episode(
                    titleID: item.title.id,
                    seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber
                )
                if let existing = localByTarget[target.id],
                   existing.updatedAt >= episode.watchedAt {
                    continue
                }
                let updated = WatchProgress(
                    profileID: profileID,
                    target: target,
                    positionSeconds: 0,
                    durationSeconds: 0,
                    isCompleted: true,
                    updatedAt: episode.watchedAt
                )
                try await manager.upsertWatchProgress(updated)
                localByTarget[target.id] = updated
                mergedTargetIDs.insert(target.id)
                progressMerged += 1
            }

            if item.title.kind == .movie,
               status == "completed" || item.lastWatchedAt != nil {
                let target = WatchTarget.title(titleID: item.title.id)
                let date = item.lastWatchedAt ?? item.addedToWatchlistAt ?? .distantPast
                if let existing = localByTarget[target.id], existing.updatedAt >= date {
                    continue
                }
                let updated = WatchProgress(
                    profileID: profileID,
                    target: target,
                    positionSeconds: 0,
                    durationSeconds: 0,
                    isCompleted: true,
                    updatedAt: date
                )
                try await manager.upsertWatchProgress(updated)
                localByTarget[target.id] = updated
                mergedTargetIDs.insert(target.id)
                progressMerged += 1
            }
        }

        let completedToPush = localByTarget.values.filter {
            !mergedTargetIDs.contains($0.target.id) && $0.updatedAt > cutoff && $0.isCompleted
        }
        if !completedToPush.isEmpty {
            try await client.syncHistory(
                accessToken: credentials.accessToken,
                watchProgress: Array(completedToPush),
                titlesByID: titlesByID
            )
        }
        for progress in localByTarget.values
        where !mergedTargetIDs.contains(progress.target.id)
            && progress.updatedAt > cutoff
            && !progress.isCompleted
            && progress.positionSeconds > 0 {
            try await client.scrobble(
                action: .pause,
                target: progress.target,
                progress: progress.progressFraction * 100,
                accessToken: credentials.accessToken,
                title: titlesByID[progress.target.titleID]
            )
        }

        for item in localLibrary
        where item.addedAt > cutoff && !remoteLibraryIDs.contains(item.title.id) {
            try await client.addToWatchlist(
                title: item.title,
                accessToken: credentials.accessToken
            )
        }

        return (progressMerged, libraryMerged)
    }
}
