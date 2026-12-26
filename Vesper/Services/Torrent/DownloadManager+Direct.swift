import Foundation

extension DownloadManager {
    // MARK: - Enqueueing

    @discardableResult
    public func enqueueDirectDownload(
        url: URL,
        titleID: String,
        episodeID: String? = nil,
        displayName: String,
        headers: [String: String] = [:]
    ) async throws -> DownloadItem {
        try await enqueueDirectDownload(
            url: url,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            headers: headers,
            streamTitle: nil,
            providerID: nil,
            quality: nil,
            expectedSizeBytes: nil,
            remembered: nil
        )
    }

    @discardableResult
    public func enqueueDirectDownload(
        stream: Stream,
        titleID: String,
        episodeID: String? = nil,
        displayName: String
    ) async throws -> DownloadItem {
        guard case .direct(let url) = stream.source else {
            throw DownloadManagerError.invalidStream
        }
        let remembered = RememberedStream(
            stream: stream,
            titleID: titleID,
            episodeID: episodeID
        )
        return try await enqueueDirectDownload(
            url: url,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            headers: stream.headers,
            streamTitle: stream.title,
            providerID: stream.providerID,
            quality: stream.quality,
            expectedSizeBytes: stream.sizeBytes,
            remembered: remembered
        )
    }

    private func enqueueDirectDownload(
        url: URL,
        titleID: String,
        episodeID: String?,
        displayName: String,
        headers: [String: String],
        streamTitle: String?,
        providerID: String?,
        quality: String?,
        expectedSizeBytes: Int64?,
        remembered: RememberedStream?
    ) async throws -> DownloadItem {
        await ensureLoaded()
        didMutateDownloads = true
        let itemID = "\(titleID):\(episodeID ?? displayName)"
        let newSource = DirectDownloadSource(
            itemID: itemID,
            url: url,
            headers: headers,
            displayName: displayName,
            streamTitle: streamTitle,
            providerID: providerID,
            quality: quality,
            expectedSizeBytes: expectedSizeBytes,
            remembered: remembered
        )

        if let existing = downloads.first(where: { $0.id == itemID }) {
            if existing.state == .completed {
                return existing
            }
            if existing.magnetURI == nil,
               existing.state == .downloading || existing.state == .queued {
                return existing
            }

            let existingSource = existing.magnetURI == nil
                ? (directSources[itemID] ?? storedDirectSource(for: itemID))
                : nil
            let sameStream = existing.magnetURI == nil
                && Self.isSameDirectStream(existingSource, providerID: providerID, streamTitle: streamTitle, quality: quality, url: url)
            let alreadyDownloaded = sameStream ? existing.downloadedBytes : 0
            try preflightDirectChoice(
                url: url,
                expectedSizeBytes: expectedSizeBytes,
                alreadyDownloaded: alreadyDownloaded
            )
            return try await replaceWithDirectDownload(
                existing: existing,
                source: newSource,
                sameStream: sameStream,
                displayName: displayName,
                expectedSizeBytes: expectedSizeBytes
            )
        }

        try preflightDirectChoice(url: url, expectedSizeBytes: expectedSizeBytes, alreadyDownloaded: 0)
        return try await createDirectDownload(
            itemID: itemID,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            source: newSource,
            expectedSizeBytes: expectedSizeBytes
        )
    }

    private func preflightDirectChoice(
        url: URL,
        expectedSizeBytes: Int64?,
        alreadyDownloaded: Int64
    ) throws {
        if let failure = DirectDownloadRules.preflightError(for: url) {
            throw DownloadManagerError.directDownloadRejected(failure.message)
        }
        guard let expected = expectedSizeBytes, expected > 0 else { return }
        let remaining = max(0, expected - min(max(0, alreadyDownloaded), expected))
        if let available = availableDiskSpace(),
           let message = DirectDownloadRules.spaceFailureMessage(
               requiredBytes: remaining,
               availableBytes: available
           ) {
            throw DownloadManagerError.directDownloadRejected(message)
        }
    }

    static func isSameDirectStream(
        _ source: DirectDownloadSource?,
        providerID: String?,
        streamTitle: String?,
        quality: String?,
        url: URL
    ) -> Bool {
        guard let source else { return false }
        let sameIdentity = source.providerID == providerID
            && source.streamTitle == streamTitle
            && source.quality == quality
        let hasIdentity = providerID != nil || streamTitle != nil || quality != nil
        let samePath = source.url.host?.lowercased() == url.host?.lowercased()
            && source.url.path == url.path
        return sameIdentity && (hasIdentity || samePath)
    }

    private func createDirectDownload(
        itemID: String,
        titleID: String,
        episodeID: String?,
        displayName: String,
        source: DirectDownloadSource,
        expectedSizeBytes: Int64?
    ) async throws -> DownloadItem {
        let directory = downloadDirectory(forID: itemID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        PartialDownload.remove(in: directory)
        let initialName = DirectDownloadRules.resolvedFileName(
            response: nil,
            url: source.url,
            displayName: displayName,
            streamTitle: source.streamTitle
        )
        let item = DownloadItem(
            id: itemID,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            infoHash: nil,
            magnetURI: nil,
            fileIndex: nil,
            outputPath: directory.appendingPathComponent(initialName).path,
            totalBytes: expectedSizeBytes ?? 0,
            downloadedBytes: 0,
            state: .queued,
            createdAt: now()
        )
        storeDirectSource(source, for: itemID)
        directStore.removeResumeData(for: itemID)
        directResolvedAttempts.remove(itemID)
        directRestartedFresh.remove(itemID)
        resetDirectRetryState(for: itemID)
        directTransport.registerDestination(destination(for: source, itemID: itemID))
        enqueuingIDs.insert(itemID)
        do {
            try await persist(item)
        } catch {
            enqueuingIDs.remove(itemID)
            throw error
        }
        enqueuingIDs.remove(itemID)
        await scheduleQueue()
        let latest = downloads.first(where: { $0.id == itemID }) ?? item
        if latest.state == .failed {
            throw DownloadManagerError.directDownloadRejected(
                latest.errorMessage ?? "Direct Download failed. Try again."
            )
        }
        return latest
    }

    private func replaceWithDirectDownload(
        existing: DownloadItem,
        source: DirectDownloadSource,
        sameStream: Bool,
        displayName: String,
        expectedSizeBytes: Int64?
    ) async throws -> DownloadItem {
        let itemID = existing.id
        if existing.magnetURI != nil {
            await removeTorrentForReplacement(item: existing)
            wipeDownloadDirectory(forID: itemID)
        } else if !sameStream {
            await clearDirectTransferState(for: itemID, cancelTransport: true)
            removeDirectSource(for: itemID)
            wipeDownloadDirectory(forID: itemID)
        } else {
            await clearDirectTransferState(for: itemID, cancelTransport: true)
        }
        let directory = downloadDirectory(forID: itemID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let initialName = DirectDownloadRules.resolvedFileName(
            response: nil,
            url: source.url,
            displayName: displayName,
            streamTitle: source.streamTitle
        )
        var item = existing
        item.displayName = displayName
        item.infoHash = nil
        item.magnetURI = nil
        item.fileIndex = nil
        item.outputPath = directory.appendingPathComponent(initialName).path
        if !sameStream || existing.magnetURI != nil {
            item.downloadedBytes = 0
            item.totalBytes = expectedSizeBytes ?? 0
            directStore.removeResumeData(for: itemID)
        } else if let expected = expectedSizeBytes {
            item.totalBytes = expected
        }
        item.state = .queued
        item.errorMessage = nil
        item.waitingReason = nil
        item.completedAt = nil
        storeDirectSource(source, for: itemID)
        directResolvedAttempts.remove(itemID)
        directRestartedFresh.remove(itemID)
        resetDirectRetryState(for: itemID)
        directTransport.registerDestination(destination(for: source, itemID: itemID))
        enqueuingIDs.insert(itemID)
        do {
            try await persist(item)
        } catch {
            enqueuingIDs.remove(itemID)
            throw error
        }
        enqueuingIDs.remove(itemID)
        await scheduleQueue()
        let latest = downloads.first(where: { $0.id == itemID }) ?? item
        if latest.state == .failed {
            throw DownloadManagerError.directDownloadRejected(
                latest.errorMessage ?? "Direct Download failed. Try again."
            )
        }
        return latest
    }

    func storedDirectSource(for itemID: String) -> DirectDownloadSource? {
        switch directStore.loadSources() {
        case .missing:
            return nil
        case .loaded(let sources):
            return sources[itemID]
        case .unreadable:
            directSourcesUnreadable = true
            return nil
        }
    }

    func storeDirectSource(_ source: DirectDownloadSource, for itemID: String) {
        if directSourcesUnreadable, case .loaded(let stored) = directStore.loadSources() {
            // The file was locked earlier and can be read now: keep its entries.
            directSources.merge(stored) { current, _ in current }
        }
        directSources[itemID] = source
        directSourcesUnreadable = false
        directStore.saveSources(directSources)
    }

    func saveDirectSources() {
        guard !directSourcesUnreadable else { return }
        directStore.saveSources(directSources)
    }

    func removeDirectSource(for itemID: String) {
        if directSourcesUnreadable {
            directSources.removeValue(forKey: itemID)
            directStore.removeResumeData(for: itemID)
        } else {
            directStore.removeEverything(for: itemID, from: &directSources)
        }
    }

    func wipeDownloadDirectory(forID itemID: String) {
        let directory = downloadDirectory(forID: itemID)
        if FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func clearDirectTransferState(for itemID: String, cancelTransport: Bool) async {
        directActiveIDs.remove(itemID)
        directCurrentTaskIDs.removeValue(forKey: itemID)
        cancelDirectProgressTasks(itemID)
        directPendingProgress.removeValue(forKey: itemID)
        directSpeedSamples.removeValue(forKey: itemID)
        directSpaceCheckedTotals.removeValue(forKey: itemID)
        liveTransferStats.removeValue(forKey: itemID)
        directResolvedAttempts.remove(itemID)
        directRestartedFresh.remove(itemID)
        resetDirectRetryState(for: itemID)
        cancelDirectResolution(for: itemID)
        if cancelTransport {
            await directTransport.cancel(itemID: itemID)
            directTransport.unregisterDestination(itemID: itemID)
        }
    }

    func resetDirectRetryState(for itemID: String) {
        directRetryTasks[itemID]?.cancel()
        directRetryTasks.removeValue(forKey: itemID)
        directRetryAttempts.removeValue(forKey: itemID)
        directRetryBaselineBytes.removeValue(forKey: itemID)
    }

    func cancelDirectResolution(for itemID: String) {
        directResolutionTasks[itemID]?.cancel()
        directResolutionTasks.removeValue(forKey: itemID)
        directResolutionTokens.removeValue(forKey: itemID)
    }

    func removeTorrentForReplacement(item: DownloadItem) async {
        let itemID = item.id
        if let torrentID = torrentIDsByDownloadID[itemID] {
            try? await torrentEngine.remove(torrentID: torrentID, deleteFiles: true)
            torrentIDsByDownloadID.removeValue(forKey: itemID)
            downloadIDsByTorrentID.removeValue(forKey: torrentID)
            liveTransferStats.removeValue(forKey: itemID)
        } else if let hash = StreamCacheManager.normalizedInfoHash(item.infoHash),
                  let managed = try? await torrentEngine.list() {
            for existing in managed where
                existing.infoHash.lowercased() == hash
                    && matchesDownloadFolder(existing.outputFolder, item: item, id: itemID) {
                try? await torrentEngine.remove(torrentID: existing.id, deleteFiles: true)
            }
        }
        liveTransferStats.removeValue(forKey: itemID)
    }

    // MARK: - Starting and resuming

    func startDirectItem(_ candidate: DownloadItem) async {
        let id = candidate.id
        guard let current = downloads.first(where: { $0.id == id }),
              current.state == .queued else { return }
        if directSources[id] == nil,
           let stored = storedDirectSource(for: id) {
            directSources[id] = stored
        }
        if directSources[id] == nil {
            if !directResolvedAttempts.contains(id), let resolver = streamResolver {
                directResolvedAttempts.insert(id)
                if let resolved = await resolver(current, nil) {
                    storeDirectSource(resolved, for: id)
                }
            }
            guard directSources[id] != nil else {
                await failDirectItem(
                    id: id,
                    message: "The Download source is missing. Tap Try again to look for the Stream again.",
                    removeSource: false
                )
                return
            }
        }
        guard let source = directSources[id] else { return }
        guard let latest = downloads.first(where: { $0.id == id }),
              latest.state == .queued else { return }
        let resumeData = directStore.resumeData(for: id)
        await launchDirectTask(
            itemID: id,
            source: source,
            resumeData: resumeData,
            resetDownloadedBytes: resumeData == nil
        )
    }

    func launchDirectTask(
        itemID: String,
        source: DirectDownloadSource,
        resumeData: Data?,
        resetDownloadedBytes: Bool
    ) async {
        guard let index = downloads.firstIndex(where: { $0.id == itemID }) else { return }
        var item = downloads[index]

        if let failure = DirectDownloadRules.preflightError(for: source.url) {
            await failDirectItem(id: itemID, message: failure.message, removeSource: false)
            return
        }

        // Bytes already saved in the folder always count, whatever stopped the
        // Download and whichever link continues it.
        let kept = resumeData == nil
            ? PartialDownload.progress(in: downloadDirectory(forID: itemID))
            : nil
        let resetDownloadedBytes = resetDownloadedBytes && kept == nil
        if let kept {
            item.downloadedBytes = kept.savedBytes
            item.totalBytes = kept.totalBytes
        }

        let expectedTotal = kept?.totalBytes
            ?? source.expectedSizeBytes
            ?? (resetDownloadedBytes ? nil : (item.totalBytes > 0 ? item.totalBytes : nil))
        if let expected = expectedTotal, expected > 0 {
            let alreadyDownloaded = resumeData != nil || kept != nil
                ? min(max(0, item.downloadedBytes), expected)
                : 0
            let remaining = max(0, expected - alreadyDownloaded)
            if let available = availableDiskSpace(),
               let message = DirectDownloadRules.spaceFailureMessage(
                   requiredBytes: remaining,
                   availableBytes: available
               ) {
                await failDirectItem(id: itemID, message: message, removeSource: false)
                return
            }
            directSpaceCheckedTotals[itemID] = expected
        } else {
            directSpaceCheckedTotals.removeValue(forKey: itemID)
        }

        if resumeData == nil, resetDownloadedBytes {
            item.downloadedBytes = 0
            item.totalBytes = source.expectedSizeBytes ?? 0
        } else if item.totalBytes == 0, let expected = source.expectedSizeBytes {
            item.totalBytes = expected
        }
        if resumeData == nil, resetDownloadedBytes {
            directRetryAttempts[itemID] = 0
            directRetryBaselineBytes[itemID] = 0
        } else if directRetryBaselineBytes[itemID] == nil {
            directRetryBaselineBytes[itemID] = item.downloadedBytes
        }
        item.state = .downloading
        item.errorMessage = nil
        item.waitingReason = nil
        item.completedAt = nil
        downloads[index] = item
        try? await persist(item)

        // A pause or delete may have run while the state was being persisted.
        guard let current = downloads.first(where: { $0.id == itemID }),
              current.state == .downloading else { return }

        let directory = downloadDirectory(forID: itemID)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directTransport.registerDestination(destination(for: source, itemID: itemID))

        var request = URLRequest(url: source.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 120
        for (key, value) in source.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        directSpeedSamples[itemID] = DirectSpeedSample(
            bytes: item.downloadedBytes,
            time: now(),
            speed: 0
        )
        directLastPublished[itemID] = .distantPast
        directLastPersisted[itemID] = now()
        directPendingProgress.removeValue(forKey: itemID)
        cancelDirectProgressTasks(itemID)
        directActiveIDs.insert(itemID)
        do {
            let taskID = try await directTransport.start(
                itemID: itemID,
                request: request,
                resumeData: resumeData
            )
            directCurrentTaskIDs[itemID] = taskID
        } catch {
            directActiveIDs.remove(itemID)
            directCurrentTaskIDs.removeValue(forKey: itemID)
            await failDirectItem(
                id: itemID,
                message: error.localizedDescription,
                removeSource: false
            )
            return
        }
        if let latest = downloads.first(where: { $0.id == itemID }), latest.state != .downloading {
            await directTransport.cancel(itemID: itemID)
            directActiveIDs.remove(itemID)
            directCurrentTaskIDs.removeValue(forKey: itemID)
        }
    }

    func pauseDirect(id: String) async throws {
        guard let existing = downloads.first(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        guard existing.state != .completed, existing.state != .paused else { return }
        cancelDirectResolution(for: id)

        let wasActive = directActiveIDs.contains(id) || startingDownloadIDs.contains(id)
        directPendingProgress.removeValue(forKey: id)
        cancelDirectProgressTasks(id)
        directSpeedSamples.removeValue(forKey: id)
        directSpaceCheckedTotals.removeValue(forKey: id)

        if wasActive {
            let outcome = await directTransport.pause(itemID: id)
            directActiveIDs.remove(id)
            directCurrentTaskIDs.removeValue(forKey: id)

            guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
            var item = downloads[index]
            guard item.state == .downloading else { return }
            if outcome.isKeptOnDisk {
                directStore.removeResumeData(for: id)
                item.downloadedBytes = outcome.downloadedBytes
                item.totalBytes = outcome.totalBytes ?? item.totalBytes
            } else if let data = outcome.resumeData, !data.isEmpty {
                directStore.writeResumeData(data, for: id)
                item.downloadedBytes = max(item.downloadedBytes, outcome.downloadedBytes)
                if let total = outcome.totalBytes {
                    item.totalBytes = max(item.totalBytes, total)
                }
            } else {
                directStore.removeResumeData(for: id)
                item.downloadedBytes = 0
            }
            item.state = .paused
            item.waitingReason = nil
            item.errorMessage = nil
            downloads[index] = item
            liveTransferStats.removeValue(forKey: id)
            try await persist(item)
        } else {
            guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
            var item = downloads[index]
            guard item.state != .completed, item.state != .paused else { return }
            item.state = .paused
            item.waitingReason = nil
            item.errorMessage = nil
            downloads[index] = item
            liveTransferStats.removeValue(forKey: id)
            try await persist(item)
        }
        updatePolling()
        refreshKeepAlive()
    }

    func resumeDirect(id: String) async throws {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        var item = downloads[index]
        guard item.state == .paused || item.state == .failed || item.state == .queued else {
            return
        }
        directResolvedAttempts.remove(id)
        directRestartedFresh.remove(id)
        directPendingProgress.removeValue(forKey: id)
        cancelDirectProgressTasks(id)
        resetDirectRetryState(for: id)
        cancelDirectResolution(for: id)
        directRetryBaselineBytes[id] = item.downloadedBytes
        item.state = .queued
        item.errorMessage = nil
        item.waitingReason = nil
        item.completedAt = nil
        downloads[index] = item
        try await persist(item)
    }

    func cancelDirectDownload(id: String) async {
        directActiveIDs.remove(id)
        directCurrentTaskIDs.removeValue(forKey: id)
        cancelDirectProgressTasks(id)
        directPendingProgress.removeValue(forKey: id)
        directSpeedSamples.removeValue(forKey: id)
        directSpaceCheckedTotals.removeValue(forKey: id)
        liveTransferStats.removeValue(forKey: id)
        await directTransport.cancel(itemID: id)
        directTransport.unregisterDestination(itemID: id)
        removeDirectSource(for: id)
        directResolvedAttempts.remove(id)
        directRestartedFresh.remove(id)
        resetDirectRetryState(for: id)
        cancelDirectResolution(for: id)
    }
}
