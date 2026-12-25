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

    // MARK: - Transport events

    func handleDirectEvent(_ event: DirectDownloadEvent) async {
        await ensureLoaded()
        switch event {
        case .progress(let itemID, let downloadedBytes, let totalBytes, let timestamp):
            await handleDirectProgress(
                itemID: itemID,
                downloadedBytes: downloadedBytes,
                totalBytes: totalBytes,
                timestamp: timestamp
            )
        case .finished(let itemID, let fileURL, let totalBytes):
            await handleDirectFinished(itemID: itemID, fileURL: fileURL, totalBytes: totalBytes)
        case .failed(let itemID, let reason, let wasResume):
            await handleDirectFailure(itemID: itemID, reason: reason, wasResume: wasResume)
        }
    }

    private func handleDirectProgress(
        itemID: String,
        downloadedBytes: Int64,
        totalBytes: Int64?,
        timestamp: Date
    ) async {
        guard directActiveIDs.contains(itemID),
              let index = downloads.firstIndex(where: { $0.id == itemID }),
              downloads[index].state == .downloading else { return }

        if let totalBytes, totalBytes > 0,
           directSpaceCheckedTotals[itemID] != totalBytes {
            directSpaceCheckedTotals[itemID] = totalBytes
            let remaining = max(0, totalBytes - downloadedBytes)
            if let available = availableDiskSpace(),
               let message = DirectDownloadRules.spaceFailureMessage(
                   requiredBytes: remaining,
                   availableBytes: available
               ) {
                await directTransport.cancel(itemID: itemID)
                await failDirectItem(id: itemID, message: message, removeSource: false)
                await scheduleQueue()
                return
            }
        }

        var speed = directSpeedSamples[itemID]?.speed ?? 0
        if let sample = directSpeedSamples[itemID] {
            let delta = max(0, downloadedBytes - sample.bytes)
            let elapsed = timestamp.timeIntervalSince(sample.time)
            if elapsed > 0, delta > 0 {
                let instant = Int64(Double(delta) / elapsed)
                speed = sample.speed == 0
                    ? instant
                    : Int64(0.6 * Double(sample.speed) + 0.4 * Double(instant))
            } else if elapsed > 1.5, delta == 0 {
                speed = 0
            }
            directSpeedSamples[itemID] = DirectSpeedSample(
                bytes: max(sample.bytes, downloadedBytes),
                time: elapsed > 0 ? timestamp : sample.time,
                speed: speed
            )
        } else {
            directSpeedSamples[itemID] = DirectSpeedSample(
                bytes: downloadedBytes,
                time: timestamp,
                speed: 0
            )
        }

        let previous = directPendingProgress[itemID]
        directPendingProgress[itemID] = DirectPendingProgress(
            downloadedBytes: max(previous?.downloadedBytes ?? 0, downloadedBytes),
            totalBytes: totalBytes ?? previous?.totalBytes,
            speedBps: speed
        )

        let currentTime = now()
        let lastPublish = directLastPublished[itemID] ?? .distantPast
        if currentTime.timeIntervalSince(lastPublish) >= directProgressInterval {
            await applyPendingDirectProgress(itemID: itemID)
        } else if directPublishTasks[itemID] == nil {
            let delay = max(0.01, directProgressInterval - currentTime.timeIntervalSince(lastPublish))
            directPublishTasks[itemID] = Task { [weak self] in
                let nanoseconds = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                await self?.flushPendingDirectProgress(itemID: itemID)
            }
        }
    }

    private func flushPendingDirectProgress(itemID: String) async {
        directPublishTasks[itemID] = nil
        await applyPendingDirectProgress(itemID: itemID)
    }

    private func applyPendingDirectProgress(itemID: String) async {
        guard let update = directPendingProgress.removeValue(forKey: itemID) else { return }
        guard let index = downloads.firstIndex(where: { $0.id == itemID }),
              downloads[index].state == .downloading else { return }
        var item = downloads[index]
        item.downloadedBytes = max(item.downloadedBytes, update.downloadedBytes)
        if let total = update.totalBytes, total > 0 {
            item.totalBytes = total
        }
        downloads[index] = item
        liveTransferStats[itemID] = DownloadLiveStats(
            downloadSpeedBps: update.speedBps,
            uploadSpeedBps: 0,
            livePeers: 0,
            seenPeers: 0
        )
        let currentTime = now()
        directLastPublished[itemID] = currentTime
        let lastPersist = directLastPersisted[itemID] ?? .distantPast
        if currentTime.timeIntervalSince(lastPersist) >= directPersistInterval {
            directLastPersisted[itemID] = currentTime
            try? await profileManager.upsertDownload(item)
        } else if directPersistTasks[itemID] == nil {
            let delay = max(0.01, directPersistInterval - currentTime.timeIntervalSince(lastPersist))
            directPersistTasks[itemID] = Task { [weak self] in
                let nanoseconds = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                await self?.flushDeferredDirectPersist(itemID: itemID)
            }
        }
    }

    private func flushDeferredDirectPersist(itemID: String) async {
        directPersistTasks[itemID] = nil
        guard let index = downloads.firstIndex(where: { $0.id == itemID }),
              downloads[index].state == .downloading else { return }
        directLastPersisted[itemID] = now()
        try? await profileManager.upsertDownload(downloads[index])
    }

    private func cancelDirectProgressTasks(_ itemID: String) {
        directPublishTasks[itemID]?.cancel()
        directPublishTasks.removeValue(forKey: itemID)
        directPersistTasks[itemID]?.cancel()
        directPersistTasks.removeValue(forKey: itemID)
    }

    private func handleDirectFinished(
        itemID: String,
        fileURL: URL,
        totalBytes: Int64
    ) async {
        directActiveIDs.remove(itemID)
        cancelDirectProgressTasks(itemID)
        directPendingProgress.removeValue(forKey: itemID)
        directSpeedSamples.removeValue(forKey: itemID)
        directSpaceCheckedTotals.removeValue(forKey: itemID)
        directResolvedAttempts.remove(itemID)
        directRestartedFresh.remove(itemID)
        directTransport.unregisterDestination(itemID: itemID)
        directStore.removeEverything(for: itemID, from: &directSources)

        guard let index = downloads.firstIndex(where: { $0.id == itemID }) else { return }
        var item = downloads[index]
        if item.state == .completed { return }
        let oldPath = item.outputPath
        let fileSize = totalBytes > 0
            ? totalBytes
            : (((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0)
        item.outputPath = fileURL.path
        item.totalBytes = fileSize
        item.downloadedBytes = fileSize
        item.state = .completed
        item.completedAt = now()
        item.errorMessage = nil
        item.waitingReason = nil
        if oldPath != fileURL.path {
            let directory = downloadDirectory(forID: itemID).standardizedFileURL.path
            let oldURL = URL(fileURLWithPath: oldPath).standardizedFileURL
            if oldURL.deletingLastPathComponent().path == directory,
               FileManager.default.fileExists(atPath: oldURL.path) {
                try? FileManager.default.removeItem(at: oldURL)
            }
        }
        liveTransferStats.removeValue(forKey: itemID)
        // Persist before publishing `.completed`, so a crash right after the
        // finish event cannot leave the Download looking unfinished.
        try? await profileManager.upsertDownload(item)
        if let latestIndex = downloads.firstIndex(where: { $0.id == itemID }) {
            downloads[latestIndex] = item
        }
        updatePolling()
        await scheduleQueue()
        refreshKeepAlive()
    }

    private func handleDirectFailure(
        itemID: String,
        reason: DirectDownloadFailureReason,
        wasResume: Bool
    ) async {
        guard let index = downloads.firstIndex(where: { $0.id == itemID }),
              downloads[index].state == .downloading else { return }
        directActiveIDs.remove(itemID)
        cancelDirectProgressTasks(itemID)
        directPendingProgress.removeValue(forKey: itemID)
        directSpeedSamples.removeValue(forKey: itemID)
        liveTransferStats.removeValue(forKey: itemID)

        if reason.isExpiredLink {
            directStore.removeResumeData(for: itemID)
            let currentSource = directSources[itemID] ?? directStore.loadSources()[itemID]
            if !directResolvedAttempts.contains(itemID), let resolver = streamResolver {
                directResolvedAttempts.insert(itemID)
                if let resolved = await resolver(downloads[index], currentSource) {
                    directSources[itemID] = resolved
                    directStore.saveSources(directSources)
                    directTransport.unregisterDestination(itemID: itemID)
                    await launchDirectTask(
                        itemID: itemID,
                        source: resolved,
                        resumeData: nil,
                        resetDownloadedBytes: true
                    )
                    await scheduleQueue()
                    return
                }
            }
            await failDirectItem(
                id: itemID,
                message: "The download link has expired and no working Stream was found. Tap Try again to look for it again.",
                removeSource: true
            )
            await scheduleQueue()
            return
        }

        if reason.isResumeFailure || (wasResume && !reason.isExpiredLink) {
            if case .wire = reason {
                // A refused body or playlist will not improve by starting over.
            } else if !directRestartedFresh.contains(itemID) {
                directRestartedFresh.insert(itemID)
                directStore.removeResumeData(for: itemID)
                directTransport.unregisterDestination(itemID: itemID)
                await restartDirectFresh(id: itemID)
                await scheduleQueue()
                return
            }
        }

        await failDirectItem(id: itemID, message: reason.message, removeSource: false)
        await scheduleQueue()
    }

    private func restartDirectFresh(id: String) async {
        if directSources[id] == nil,
           let stored = directStore.loadSources()[id] {
            directSources[id] = stored
        }
        guard let source = directSources[id] else {
            await failDirectItem(
                id: id,
                message: "The Download source is missing. Tap Try again to look for the Stream again.",
                removeSource: false
            )
            return
        }
        await launchDirectTask(
            itemID: id,
            source: source,
            resumeData: nil,
            resetDownloadedBytes: true
        )
    }

    func failDirectItem(id: String, message: String, removeSource: Bool) async {
        directActiveIDs.remove(id)
        cancelDirectProgressTasks(id)
        directPendingProgress.removeValue(forKey: id)
        directSpeedSamples.removeValue(forKey: id)
        directSpaceCheckedTotals.removeValue(forKey: id)
        liveTransferStats.removeValue(forKey: id)
        directTransport.unregisterDestination(itemID: id)
        if removeSource {
            directStore.removeEverything(for: id, from: &directSources)
        }
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        if downloads[index].state == .completed || downloads[index].state == .paused { return }
        var item = downloads[index]
        item.state = .failed
        item.errorMessage = message
        item.waitingReason = nil
        downloads[index] = item
        try? await persist(item)
        updatePolling()
        refreshKeepAlive()
    }

    // MARK: - Launch recovery and sync

    func restoreUnfinishedOnLaunch() async {
        didRestoreUnfinishedDownloads = true
        didMutateDownloads = true

        let validIDs = Set(downloads.map(\.id))
        var merged: [String: DirectDownloadSource] = [:]
        for (id, source) in directStore.loadSources() where validIDs.contains(id) {
            merged[id] = source
        }
        for (id, source) in directSources where validIDs.contains(id) && merged[id] == nil {
            merged[id] = source
        }
        let removedIDs = Set(directSources.keys).subtracting(Set(merged.keys))
        directSources = merged
        directStore.saveSources(directSources)
        for id in removedIDs {
            directStore.removeResumeData(for: id)
        }

        let hasUnfinishedDirect = downloads.contains {
            $0.magnetURI == nil && ($0.state == .downloading || $0.state == .queued)
        }
        var activeByID: [String: DirectDownloadActiveTask] = [:]
        if hasUnfinishedDirect {
            for task in await directTransport.activeTasks() {
                activeByID[task.itemID] = task
            }
        }

        var index = 0
        while index < downloads.count {
            let item = downloads[index]
            if item.magnetURI == nil {
                switch item.state {
                case .downloading, .queued:
                    if let task = activeByID[item.id] {
                        var updated = item
                        updated.state = .downloading
                        updated.waitingReason = nil
                        updated.errorMessage = nil
                        updated.downloadedBytes = max(updated.downloadedBytes, task.downloadedBytes)
                        if let total = task.totalBytes {
                            updated.totalBytes = max(updated.totalBytes, total)
                        }
                        if let source = directSources[item.id] {
                            directTransport.registerDestination(
                                destination(for: source, itemID: item.id)
                            )
                        }
                        downloads[index] = updated
                        directActiveIDs.insert(updated.id)
                        directSpeedSamples[updated.id] = DirectSpeedSample(
                            bytes: updated.downloadedBytes,
                            time: now(),
                            speed: 0
                        )
                        directLastPublished[updated.id] = .distantPast
                        directLastPersisted[updated.id] = now()
                        if updated.totalBytes > 0 {
                            directSpaceCheckedTotals[updated.id] = updated.totalBytes
                        }
                        liveTransferStats[updated.id] = DownloadLiveStats(downloadSpeedBps: 0)
                        try? await profileManager.upsertDownload(updated)
                    } else {
                        var updated = item
                        updated.state = .queued
                        updated.waitingReason = nil
                        downloads[index] = updated
                        if let source = directSources[updated.id] {
                            directTransport.registerDestination(
                                destination(for: source, itemID: updated.id)
                            )
                        }
                        try? await profileManager.upsertDownload(updated)
                    }
                case .completed, .paused, .failed:
                    break
                }
            } else if item.state == .downloading || item.state == .queued {
                var updated = item
                updated.state = .queued
                updated.waitingReason = p2pBlockReason()
                downloads[index] = updated
                try? await profileManager.upsertDownload(updated)
            }
            index += 1
        }
        await scheduleQueue()
        updatePolling()
        refreshKeepAlive()
    }

    func syncActiveDirectProgress() async {
        guard !directActiveIDs.isEmpty else { return }
        let active = await directTransport.activeTasks()
        guard !active.isEmpty else { return }
        var byID: [String: DirectDownloadActiveTask] = [:]
        for task in active { byID[task.itemID] = task }
        for index in downloads.indices where directActiveIDs.contains(downloads[index].id) {
            let id = downloads[index].id
            guard let task = byID[id] else { continue }
            var updated = downloads[index]
            if task.downloadedBytes > updated.downloadedBytes {
                updated.downloadedBytes = task.downloadedBytes
            }
            if let total = task.totalBytes, total > updated.totalBytes {
                updated.totalBytes = total
            }
            if updated != downloads[index] {
                downloads[index] = updated
            }
        }
    }

    func registerDestinations(for sources: [String: DirectDownloadSource]) {
        for (id, source) in sources {
            directTransport.registerDestination(destination(for: source, itemID: id))
        }
    }

    func destination(
        for source: DirectDownloadSource,
        itemID: String
    ) -> DirectDownloadDestination {
        DirectDownloadDestination(
            itemID: itemID,
            directory: downloadDirectory(forID: itemID),
            displayName: source.displayName,
            originalURL: source.url,
            streamTitle: source.streamTitle
        )
    }
}
