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

        if let existing = downloads.first(where: { $0.id == itemID }) {
            switch existing.state {
            case .completed, .downloading, .queued:
                return existing
            case .paused, .failed:
                directResolvedAttempts.remove(itemID)
                directRestartedFresh.remove(itemID)
                var item = existing
                item.state = .queued
                item.errorMessage = nil
                item.waitingReason = nil
                item.completedAt = nil
                if let index = downloads.firstIndex(where: { $0.id == itemID }) {
                    downloads[index] = item
                }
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
        }

        if let failure = DirectDownloadRules.preflightError(for: url) {
            throw DownloadManagerError.directDownloadRejected(failure.message)
        }
        if let expected = expectedSizeBytes, expected > 0,
           let available = availableDiskSpace(),
           let message = DirectDownloadRules.spaceFailureMessage(
               requiredBytes: expected,
               availableBytes: available
           ) {
            throw DownloadManagerError.directDownloadRejected(message)
        }

        let directory = downloadDirectory(forID: itemID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let initialName = DirectDownloadRules.resolvedFileName(
            response: nil,
            url: url,
            displayName: displayName,
            streamTitle: streamTitle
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
        let source = DirectDownloadSource(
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
        directSources[itemID] = source
        directStore.saveSources(directSources)
        directStore.removeResumeData(for: itemID)
        directResolvedAttempts.remove(itemID)
        directRestartedFresh.remove(itemID)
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

    // MARK: - Starting and resuming

    func startDirectItem(_ candidate: DownloadItem) async {
        let id = candidate.id
        guard let current = downloads.first(where: { $0.id == id }),
              current.state == .queued else { return }
        if directSources[id] == nil,
           let stored = directStore.loadSources()[id] {
            directSources[id] = stored
        }
        if directSources[id] == nil {
            if !directResolvedAttempts.contains(id), let resolver = streamResolver {
                directResolvedAttempts.insert(id)
                if let resolved = await resolver(current, nil) {
                    directSources[id] = resolved
                    directStore.saveSources(directSources)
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

        let expectedTotal = source.expectedSizeBytes
            ?? (resetDownloadedBytes ? nil : (item.totalBytes > 0 ? item.totalBytes : nil))
        if let expected = expectedTotal, expected > 0 {
            let alreadyDownloaded = resumeData != nil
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
            try await directTransport.start(itemID: itemID, request: request, resumeData: resumeData)
        } catch {
            directActiveIDs.remove(itemID)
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
        }
    }

    func pauseDirect(id: String) async throws {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        var item = downloads[index]
        guard item.state != .completed, item.state != .paused else { return }

        directPendingProgress.removeValue(forKey: id)
        cancelDirectProgressTasks(id)
        directSpeedSamples.removeValue(forKey: id)
        directSpaceCheckedTotals.removeValue(forKey: id)

        if directActiveIDs.contains(id) || startingDownloadIDs.contains(id) {
            let outcome = await directTransport.pause(itemID: id)
            directActiveIDs.remove(id)
            if let data = outcome.resumeData, !data.isEmpty {
                directStore.writeResumeData(data, for: id)
                item.downloadedBytes = max(item.downloadedBytes, outcome.downloadedBytes)
                if let total = outcome.totalBytes {
                    item.totalBytes = max(item.totalBytes, total)
                }
            } else {
                directStore.removeResumeData(for: id)
                item.downloadedBytes = 0
            }
        }

        item.state = .paused
        item.waitingReason = nil
        item.errorMessage = nil
        downloads[index] = item
        liveTransferStats.removeValue(forKey: id)
        try await persist(item)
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
        item.state = .queued
        item.errorMessage = nil
        item.waitingReason = nil
        item.completedAt = nil
        downloads[index] = item
        try await persist(item)
    }

    func cancelDirectDownload(id: String) async {
        directActiveIDs.remove(id)
        cancelDirectProgressTasks(id)
        directPendingProgress.removeValue(forKey: id)
        directSpeedSamples.removeValue(forKey: id)
        directSpaceCheckedTotals.removeValue(forKey: id)
        liveTransferStats.removeValue(forKey: id)
        await directTransport.cancel(itemID: id)
        directTransport.unregisterDestination(itemID: id)
        directStore.removeEverything(for: id, from: &directSources)
        directResolvedAttempts.remove(id)
        directRestartedFresh.remove(id)
    }
}
