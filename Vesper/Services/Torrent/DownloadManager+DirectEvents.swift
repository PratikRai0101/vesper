import Foundation

extension DownloadManager {
    // MARK: - Transport events

    func handleDirectEvent(_ event: DirectDownloadEvent) async {
        await ensureLoaded()
        switch event {
        case .progress(let itemID, let taskID, let downloadedBytes, let totalBytes, let timestamp):
            guard acceptProgressTask(itemID: itemID, taskID: taskID) else { return }
            await handleDirectProgress(
                itemID: itemID,
                downloadedBytes: downloadedBytes,
                totalBytes: totalBytes,
                timestamp: timestamp
            )
        case .restarted(let itemID, let taskID):
            guard acceptProgressTask(itemID: itemID, taskID: taskID) else { return }
            await handleDirectRestart(itemID: itemID)
        case .finished(let itemID, let taskID, let fileURL, let totalBytes):
            await handleDirectFinishedEvent(
                itemID: itemID,
                taskID: taskID,
                fileURL: fileURL,
                totalBytes: totalBytes
            )
        case .failed(let itemID, let taskID, let reason, let wasResume, let resumeData, let isTransient):
            guard acceptFailureTask(itemID: itemID, taskID: taskID) else { return }
            await handleDirectFailure(
                itemID: itemID,
                reason: reason,
                wasResume: wasResume,
                resumeData: resumeData,
                isTransient: isTransient
            )
        }
    }

    private func acceptProgressTask(itemID: String, taskID: Int) -> Bool {
        if let current = directCurrentTaskIDs[itemID] {
            return current == taskID
        }
        guard let item = downloads.first(where: { $0.id == itemID }) else { return false }
        guard directActiveIDs.contains(itemID) || item.state == .downloading || item.state == .queued else {
            return false
        }
        // An event can race `start` returning or arrive before restore adopts it.
        directCurrentTaskIDs[itemID] = taskID
        return true
    }

    private func acceptFailureTask(itemID: String, taskID: Int) -> Bool {
        if let current = directCurrentTaskIDs[itemID] {
            return current == taskID
        }
        guard let item = downloads.first(where: { $0.id == itemID }) else { return false }
        guard directActiveIDs.contains(itemID) || item.state == .downloading || item.state == .queued else {
            return false
        }
        directCurrentTaskIDs[itemID] = taskID
        return true
    }

    private func handleDirectFinishedEvent(
        itemID: String,
        taskID: Int,
        fileURL: URL,
        totalBytes: Int64
    ) async {
        if let current = directCurrentTaskIDs[itemID], current != taskID {
            // An older task finished with a valid file: keep it and stop the newer one.
            await directTransport.cancel(itemID: itemID)
            directActiveIDs.remove(itemID)
            directCurrentTaskIDs.removeValue(forKey: itemID)
            cancelDirectProgressTasks(itemID)
        } else if directCurrentTaskIDs[itemID] == nil, !directActiveIDs.contains(itemID) {
            // Finished after a pause/delete or already completed.
            guard let item = downloads.first(where: { $0.id == itemID }), item.state != .completed else {
                return
            }
        }
        await handleDirectFinished(itemID: itemID, fileURL: fileURL, totalBytes: totalBytes)
    }

    /// The link now leads to a different file, so the count starts again too.
    private func handleDirectRestart(itemID: String) async {
        cancelDirectProgressTasks(itemID)
        directPendingProgress.removeValue(forKey: itemID)
        directSpeedSamples[itemID] = DirectSpeedSample(bytes: 0, time: now(), speed: 0)
        directSpaceCheckedTotals.removeValue(forKey: itemID)
        directRetryBaselineBytes[itemID] = 0
        guard let index = downloads.firstIndex(where: { $0.id == itemID }),
              downloads[index].state == .downloading else { return }
        var item = downloads[index]
        item.downloadedBytes = 0
        try? await persist(item)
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

        let retryBaseline = directRetryBaselineBytes[itemID] ?? 0
        if downloadedBytes > retryBaseline {
            directRetryBaselineBytes[itemID] = downloadedBytes
            directRetryAttempts[itemID] = 0
        }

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
            // Reports can arrive milliseconds apart, and a rate worked out over
            // that short a gap jumps wildly. Measure over a second or more.
            if elapsed >= 1 {
                let instant = Int64(Double(delta) / elapsed)
                if delta == 0 {
                    speed = 0
                } else if sample.speed == 0 {
                    speed = instant
                } else {
                    speed = Int64(0.6 * Double(sample.speed) + 0.4 * Double(instant))
                }
                directSpeedSamples[itemID] = DirectSpeedSample(
                    bytes: max(sample.bytes, downloadedBytes),
                    time: timestamp,
                    speed: speed
                )
            } else if elapsed < 0 {
                directSpeedSamples[itemID] = DirectSpeedSample(
                    bytes: max(sample.bytes, downloadedBytes),
                    time: timestamp,
                    speed: speed
                )
            }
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

    func cancelDirectProgressTasks(_ itemID: String) {
        directPublishTasks[itemID]?.cancel()
        directPublishTasks.removeValue(forKey: itemID)
        directPersistTasks[itemID]?.cancel()
        directPersistTasks.removeValue(forKey: itemID)
        directRetryTasks[itemID]?.cancel()
        directRetryTasks.removeValue(forKey: itemID)
    }

    private func handleDirectFinished(
        itemID: String,
        fileURL: URL,
        totalBytes: Int64
    ) async {
        directActiveIDs.remove(itemID)
        directCurrentTaskIDs.removeValue(forKey: itemID)
        cancelDirectProgressTasks(itemID)
        directPendingProgress.removeValue(forKey: itemID)
        directSpeedSamples.removeValue(forKey: itemID)
        directSpaceCheckedTotals.removeValue(forKey: itemID)
        directResolvedAttempts.remove(itemID)
        directRestartedFresh.remove(itemID)
        resetDirectRetryState(for: itemID)
        cancelDirectResolution(for: itemID)
        directTransport.unregisterDestination(itemID: itemID)
        removeDirectSource(for: itemID)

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
        wasResume: Bool,
        resumeData: Data?,
        isTransient: Bool
    ) async {
        guard let index = downloads.firstIndex(where: { $0.id == itemID }),
              downloads[index].state == .downloading else { return }
        directActiveIDs.remove(itemID)
        directCurrentTaskIDs.removeValue(forKey: itemID)
        cancelDirectProgressTasks(itemID)
        directPendingProgress.removeValue(forKey: itemID)
        directSpeedSamples.removeValue(forKey: itemID)
        liveTransferStats.removeValue(forKey: itemID)
        if let resumeData, !resumeData.isEmpty {
            directStore.writeResumeData(resumeData, for: itemID)
        }

        if reason.isExpiredLink {
            let currentSource = directSources[itemID] ?? storedDirectSource(for: itemID)
            if !directResolvedAttempts.contains(itemID), streamResolver != nil {
                directResolvedAttempts.insert(itemID)
                cancelDirectResolution(for: itemID)
                let token = UUID()
                directResolutionTokens[itemID] = token
                let snapshot = downloads[index]
                directResolutionTasks[itemID] = Task { [weak self] in
                    await self?.resolveExpiredDirectLink(
                        itemID: itemID,
                        token: token,
                        item: snapshot,
                        previousSource: currentSource
                    )
                }
                return
            }
            await failDirectItem(
                id: itemID,
                message: "The download link has expired and no working Stream was found. Tap Try again to look for it again.",
                removeSource: true
            )
            await scheduleQueue()
            return
        }

        if isTransient {
            let retries = directRetryAttempts[itemID] ?? 0
            if retries < 5 {
                let attempt = retries + 1
                directRetryAttempts[itemID] = attempt
                if directRetryBaselineBytes[itemID] == nil,
                   let current = downloads.first(where: { $0.id == itemID }) {
                    directRetryBaselineBytes[itemID] = current.downloadedBytes
                }
                scheduleDirectRetry(itemID: itemID, attempt: attempt)
                return
            }
            directRetryAttempts.removeValue(forKey: itemID)
            directRetryBaselineBytes.removeValue(forKey: itemID)
            await failDirectItem(id: itemID, message: reason.message, removeSource: false)
            await scheduleQueue()
            return
        }

        if reason.isResumeFailure || (wasResume && !reason.isExpiredLink) {
            if case .wire = reason {
                // A refused body or playlist will not improve by starting over.
            } else if !directRestartedFresh.contains(itemID) {
                directRestartedFresh.insert(itemID)
                resetDirectRetryState(for: itemID)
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

    private func scheduleDirectRetry(itemID: String, attempt: Int) {
        directRetryTasks[itemID]?.cancel()
        let exponent = max(0, attempt - 1)
        let delay = min(60, directRetryBaseDelay * pow(2.0, Double(exponent)))
        directRetryTasks[itemID] = Task { [weak self] in
            let nanoseconds = UInt64(max(0.001, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await self?.performDirectRetry(itemID: itemID)
        }
    }

    private func performDirectRetry(itemID: String) async {
        directRetryTasks[itemID] = nil
        guard let item = downloads.first(where: { $0.id == itemID }),
              item.state == .downloading else { return }
        guard let source = directSources[itemID] ?? storedDirectSource(for: itemID) else {
            await failDirectItem(
                id: itemID,
                message: "The Download source is missing. Tap Try again to look for the Stream again.",
                removeSource: false
            )
            await scheduleQueue()
            return
        }
        let resumeData = directStore.resumeData(for: itemID)
        if resumeData == nil, PartialDownload.progress(in: downloadDirectory(forID: itemID)) == nil {
            directRetryBaselineBytes[itemID] = 0
        }
        await launchDirectTask(
            itemID: itemID,
            source: source,
            resumeData: resumeData,
            resetDownloadedBytes: resumeData == nil
        )
    }

    private func resolveExpiredDirectLink(
        itemID: String,
        token: UUID,
        item: DownloadItem,
        previousSource: DirectDownloadSource?
    ) async {
        defer {
            if directResolutionTokens[itemID] == token {
                directResolutionTokens.removeValue(forKey: itemID)
                directResolutionTasks.removeValue(forKey: itemID)
            }
        }
        guard let resolver = streamResolver else {
            await failExpiredDirectLink(itemID: itemID)
            return
        }
        let resolved = await resolver(item, previousSource)
        guard !Task.isCancelled,
              directResolutionTokens[itemID] == token,
              let index = downloads.firstIndex(where: { $0.id == itemID }) else { return }
        let current = downloads[index]
        guard current.state == .downloading else { return }

        guard let resolved else {
            await failDirectItem(
                id: itemID,
                message: "The download link has expired and no working Stream was found. Tap Try again to look for it again.",
                removeSource: true
            )
            await scheduleQueue()
            return
        }

        // The fresh link continues the partial file. Resume data can't be used:
        // it carries the expired URL inside it and would be refused again.
        storeDirectSource(resolved, for: itemID)
        directStore.removeResumeData(for: itemID)
        directTransport.unregisterDestination(itemID: itemID)
        await launchDirectTask(
            itemID: itemID,
            source: resolved,
            resumeData: nil,
            resetDownloadedBytes: true
        )
        await scheduleQueue()
    }

    private func failExpiredDirectLink(itemID: String) async {
        await failDirectItem(
            id: itemID,
            message: "The download link has expired and no working Stream was found. Tap Try again to look for it again.",
            removeSource: true
        )
        await scheduleQueue()
    }

    private func restartDirectFresh(id: String) async {
        if directSources[id] == nil,
           let stored = storedDirectSource(for: id) {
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
        directCurrentTaskIDs.removeValue(forKey: id)
        cancelDirectProgressTasks(id)
        directPendingProgress.removeValue(forKey: id)
        directSpeedSamples.removeValue(forKey: id)
        directSpaceCheckedTotals.removeValue(forKey: id)
        liveTransferStats.removeValue(forKey: id)
        directTransport.unregisterDestination(itemID: id)
        resetDirectRetryState(for: id)
        cancelDirectResolution(for: id)
        if removeSource {
            removeDirectSource(for: id)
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
        let loadResult = directStore.loadSources()
        switch loadResult {
        case .unreadable:
            directSourcesUnreadable = true
            directSources = directSources.filter { validIDs.contains($0.key) }
        case .missing, .loaded:
            directSourcesUnreadable = false
            let stored: [String: DirectDownloadSource]
            if case .loaded(let sources) = loadResult {
                stored = sources
            } else {
                stored = [:]
            }
            var merged: [String: DirectDownloadSource] = [:]
            for (id, source) in stored where validIDs.contains(id) {
                merged[id] = source
            }
            for (id, source) in directSources where validIDs.contains(id) && merged[id] == nil {
                merged[id] = source
            }
            let removedIDs = Set(directSources.keys).subtracting(Set(merged.keys))
            directSources = merged
            saveDirectSources()
            for id in removedIDs {
                directStore.removeResumeData(for: id)
            }
        }

        let hasUnfinishedDirect = downloads.contains {
            $0.magnetURI == nil && ($0.state == .downloading || $0.state == .queued)
        }
        var activeByID: [String: DirectDownloadActiveTask] = [:]
        if hasUnfinishedDirect {
            var tasks = await directTransport.activeTasks()
            if directRestoreDrainDelay > 0 {
                // The first session creation can deliver cancellation/completion
                // events with resume data; let them run before starting from zero.
                let nanoseconds = UInt64(directRestoreDrainDelay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                tasks = await directTransport.activeTasks()
            }
            for task in tasks where task.state.isActive {
                activeByID[task.itemID] = task
            }
        }

        let unfinishedIDs = downloads.map(\.id)
        for id in unfinishedIDs {
            guard let index = downloads.firstIndex(where: { $0.id == id }) else { continue }
            let item = downloads[index]
            if item.magnetURI == nil {
                switch item.state {
                case .downloading, .queued:
                    if directRetryTasks[id] != nil || directResolutionTokens[id] != nil {
                        continue
                    }
                    if let task = activeByID[id] {
                        var updated = item
                        updated.state = .downloading
                        updated.waitingReason = nil
                        updated.errorMessage = nil
                        updated.downloadedBytes = max(updated.downloadedBytes, task.downloadedBytes)
                        if let total = task.totalBytes {
                            updated.totalBytes = max(updated.totalBytes, total)
                        }
                        if let source = directSources[id] {
                            directTransport.registerDestination(
                                destination(for: source, itemID: id)
                            )
                        }
                        downloads[index] = updated
                        directActiveIDs.insert(id)
                        directCurrentTaskIDs[id] = task.taskID
                        directSpeedSamples[id] = DirectSpeedSample(
                            bytes: updated.downloadedBytes,
                            time: now(),
                            speed: 0
                        )
                        directLastPublished[id] = .distantPast
                        directLastPersisted[id] = now()
                        if updated.totalBytes > 0 {
                            directSpaceCheckedTotals[id] = updated.totalBytes
                        }
                        liveTransferStats[id] = DownloadLiveStats(downloadSpeedBps: 0)
                        try? await profileManager.upsertDownload(updated)
                    } else {
                        var updated = item
                        updated.state = .queued
                        updated.waitingReason = nil
                        downloads[index] = updated
                        if let source = directSources[id] {
                            directTransport.registerDestination(
                                destination(for: source, itemID: id)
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
        for task in active where task.state.isActive { byID[task.itemID] = task }
        for index in downloads.indices where directActiveIDs.contains(downloads[index].id) {
            let id = downloads[index].id
            guard let task = byID[id] else { continue }
            if let current = directCurrentTaskIDs[id], current != task.taskID { continue }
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
