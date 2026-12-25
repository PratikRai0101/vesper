import Foundation

/// Shared magnet-link helper: bare magnets get a short list of well-known
/// public trackers, while magnets that already carry any `tr=` parameter are
/// left untouched so private trackers are never leaked to public ones.
public enum TorrentMagnet {
    public static let defaultPublicTrackers: [String] = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://exodus.desync.com:6969/announce",
        "udp://tracker.openbittorrent.com:6969/announce"
    ]

    public static func addingDefaultTrackersIfNeeded(to magnet: String) -> String {
        let trimmed = magnet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hasTrackerParameter(trimmed) else {
            return trimmed
        }
        let strictAllowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~"))
        let separator = trimmed.contains("?") ? "&" : "?"
        var result = trimmed
        for tracker in defaultPublicTrackers {
            let encoded = tracker.addingPercentEncoding(withAllowedCharacters: strictAllowed) ?? tracker
            result += "\(separator)tr=\(encoded)"
        }
        return result
    }

    private static func hasTrackerParameter(_ magnet: String) -> Bool {
        guard let queryStart = magnet.firstIndex(of: "?") else { return false }
        let query = magnet[magnet.index(after: queryStart)...]
        for component in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = component.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if let key = pair.first, key.lowercased() == "tr" {
                return true
            }
        }
        return false
    }
}

/// Stremio Addon HTTP protocol client: manifest, catalog, meta, stream, and
/// subtitles resources with per-Addon timeout fan-out.
public struct StremioAddonClient: Sendable {
    public let session: URLSession
    public let perAddonTimeout: TimeInterval

    public init(session: URLSession = .shared, perAddonTimeout: TimeInterval = 15) {
        self.session = session
        self.perAddonTimeout = perAddonTimeout
    }

    // MARK: - Manifest

    public func fetchManifest(from manifestURL: URL) async throws -> Addon {
        let normalizedURL = AddonURLNormalizer.normalizedManifestURL(
            AddonURLNormalizer.normalize(manifestURL.absoluteString) ?? manifestURL
        )
        let data = try await fetchData(url: normalizedURL, allowNotFound: false)
        guard let data else { throw StremioError.invalidResponse }
        let json = try Self.jsonObject(from: data)

        let id = Self.nonEmptyString(json["id"])
            ?? normalizedURL.host
            ?? normalizedURL.absoluteString
        let name = Self.nonEmptyString(json["name"])
            ?? normalizedURL.host
            ?? "Addon"
        let version = Self.nonEmptyString(json["version"]) ?? "1.0.0"
        let description = Self.nonEmptyString(json["description"])
        let resources = Self.parseResources(json["resources"])
        let types = Self.parseTypes(json["types"])
        let catalogs = Self.parseCatalogs(json["catalogs"], fallbackType: types.first)

        return Addon(
            id: id,
            name: name,
            manifestURL: normalizedURL,
            version: version,
            description: description,
            resources: resources,
            types: types,
            catalogs: catalogs
        )
    }

    // MARK: - Catalog

    public func fetchCatalog(
        addon: Addon,
        type: String,
        catalogID: String,
        extra: [String: String] = [:]
    ) async throws -> [StremioMetaPreview] {
        let url = try resourceURL(
            addon: addon,
            segments: ["catalog", type, catalogID],
            extra: extra
        )
        let data = try await fetchData(url: url, allowNotFound: true)
        guard let data else { return [] }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw StremioError.invalidResponse
        }

        let metas: [[String: Any]]
        if let dictionary = root as? [String: Any] {
            metas = Self.dictionaryArray(dictionary["metas"])
        } else if let array = root as? [[String: Any]] {
            metas = array
        } else {
            throw StremioError.invalidResponse
        }
        return metas.compactMap(Self.metaPreview(from:))
    }

    // MARK: - Meta

    public func fetchMeta(addon: Addon, type: String, id: String) async throws -> StremioMeta? {
        let url = try resourceURL(addon: addon, segments: ["meta", type, id])
        let data = try await fetchData(url: url, allowNotFound: true)
        guard let data else { return nil }
        let json = try Self.jsonObject(from: data)
        guard let meta = json["meta"] as? [String: Any] else { return nil }
        return Self.meta(from: meta)
    }

    // MARK: - Streams

    public func fetchStreams(addon: Addon, type: String, id: String) async throws -> [Stream] {
        let url = try resourceURL(addon: addon, segments: ["stream", type, id])
        let data = try await fetchData(url: url, allowNotFound: true)
        guard let data else { return [] }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw StremioError.invalidResponse
        }

        let rawStreams: [[String: Any]]
        if let dictionary = root as? [String: Any] {
            rawStreams = Self.dictionaryArray(dictionary["streams"])
        } else if let array = root as? [[String: Any]] {
            rawStreams = array
        } else {
            throw StremioError.invalidResponse
        }

        return rawStreams.enumerated().compactMap { index, item in
            Self.stream(from: item, addon: addon, type: type, id: id, index: index)
        }
    }

    // MARK: - Subtitles

    public func fetchSubtitles(
        addon: Addon,
        type: String,
        id: String,
        videoHash: String? = nil,
        videoSize: Int64? = nil
    ) async throws -> [StreamSubtitle] {
        var extra: [String: String] = [:]
        if let videoHash, !videoHash.isEmpty {
            extra["videoHash"] = videoHash
        }
        if let videoSize, videoSize > 0 {
            extra["videoSize"] = String(videoSize)
        }
        let url = try resourceURL(
            addon: addon,
            segments: ["subtitles", type, id],
            extra: extra
        )
        let data = try await fetchData(url: url, allowNotFound: true)
        guard let data else { return [] }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw StremioError.invalidResponse
        }
        let rawSubtitles: [[String: Any]]
        if let dictionary = root as? [String: Any] {
            rawSubtitles = Self.dictionaryArray(dictionary["subtitles"])
        } else if let array = root as? [[String: Any]] {
            rawSubtitles = array
        } else {
            throw StremioError.invalidResponse
        }

        return rawSubtitles.compactMap { item -> StreamSubtitle? in
            guard let urlString = Self.nonEmptyString(item["url"]),
                  let url = Self.httpURL(urlString) else {
                return nil
            }
            let language = Self.nonEmptyString(item["lang"])
                ?? Self.nonEmptyString(item["language"])
                ?? "und"
            let label = Self.nonEmptyString(item["label"])
                ?? Self.nonEmptyString(item["name"])
                ?? Self.nonEmptyString(item["lang"])
                ?? Self.nonEmptyString(item["id"])
            return StreamSubtitle(url: url, language: language, label: label)
        }
    }

    // MARK: - Parallel fan-out

    /// Queries every eligible Addon in parallel, enforcing a per-Addon timeout
    /// so one slow or broken Addon cannot stall the Stream Picker.
    public func fetchStreams(
        from addons: [Addon],
        type: String,
        id: String
    ) async -> [Stream] {
        let eligible = addons.filter { $0.isEnabled && Self.supports($0, resource: "stream") }
        guard !eligible.isEmpty else { return [] }

        let timeout = max(0.01, perAddonTimeout)
        let indexedResults = await withTaskGroup(of: (Int, [Stream]).self) { group in
            for (index, addon) in eligible.enumerated() {
                group.addTask {
                    do {
                        let streams = try await Self.withTimeout(timeout) {
                            try await self.fetchStreams(addon: addon, type: type, id: id)
                        }
                        return (index, streams)
                    } catch {
                        return (index, [])
                    }
                }
            }
            var collected: [(Int, [Stream])] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
        return indexedResults
            .sorted { $0.0 < $1.0 }
            .flatMap { $0.1 }
    }

    public func fetchSubtitles(
        from addons: [Addon],
        type: String,
        id: String,
        videoHash: String? = nil,
        videoSize: Int64? = nil
    ) async -> [StreamSubtitle] {
        let eligible = addons.filter { $0.isEnabled && Self.supports($0, resource: "subtitles") }
        guard !eligible.isEmpty else { return [] }

        let timeout = max(0.01, perAddonTimeout)
        let indexedResults = await withTaskGroup(of: (Int, [StreamSubtitle]).self) { group in
            for (index, addon) in eligible.enumerated() {
                group.addTask {
                    do {
                        let subtitles = try await Self.withTimeout(timeout) {
                            try await self.fetchSubtitles(
                                addon: addon,
                                type: type,
                                id: id,
                                videoHash: videoHash,
                                videoSize: videoSize
                            )
                        }
                        return (index, subtitles)
                    } catch {
                        return (index, [])
                    }
                }
            }
            var collected: [(Int, [StreamSubtitle])] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        var seen = Set<String>()
        var merged: [StreamSubtitle] = []
        for subtitle in indexedResults.sorted(by: { $0.0 < $1.0 }).flatMap({ $0.1 }) {
            let key = "\(subtitle.url.absoluteString)|\(subtitle.language)"
            if seen.insert(key).inserted {
                merged.append(subtitle)
            }
        }
        return merged
    }

    // MARK: - URL construction

    private func baseURL(for addon: Addon) -> URL {
        let url = addon.manifestURL
        if url.lastPathComponent == "manifest.json" {
            return url.deletingLastPathComponent()
        }
        return url
    }

    private func resourceURL(
        addon: Addon,
        segments: [String],
        extra: [String: String] = [:]
    ) throws -> URL {
        let base = baseURL(for: addon)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw StremioError.invalidResourceURL
        }
        var path = components.percentEncodedPath
        if path.isEmpty {
            path = "/"
        } else if !path.hasSuffix("/") {
            path += "/"
        }

        let allowedPathSegment = CharacterSet.urlPathAllowed
            .subtracting(CharacterSet(charactersIn: "/?#%"))
        let strictValueAllowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~"))

        let encodedSegments = segments.map { segment -> String in
            segment.addingPercentEncoding(withAllowedCharacters: allowedPathSegment) ?? segment
        }
        path += encodedSegments.joined(separator: "/")

        if !extra.isEmpty {
            let extraSegment = extra.keys.sorted().map { key -> String in
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: strictValueAllowed) ?? key
                let value = extra[key] ?? ""
                let encodedValue = value.addingPercentEncoding(withAllowedCharacters: strictValueAllowed) ?? value
                return "\(encodedKey)=\(encodedValue)"
            }.joined(separator: "&")
            path += "/" + extraSegment
        }
        path += ".json"
        components.percentEncodedPath = path

        guard let url = components.url else {
            throw StremioError.invalidResourceURL
        }
        return url
    }

    private func fetchData(url: URL, allowNotFound: Bool) async throws -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = max(1, perAddonTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AddonURLNormalizer.browserUserAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            throw StremioError.invalidResponse
        }
        if http.statusCode == 404, allowNotFound {
            return nil
        }
        guard (200...299).contains(http.statusCode) else {
            throw StremioError.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: - Manifest parsing

    private static func parseResources(_ value: Any?) -> [String] {
        if let single = value as? String {
            return [single]
        }
        if let dictionary = value as? [String: Any], let name = nonEmptyString(dictionary["name"]) {
            return [name]
        }
        guard let array = value as? [Any] else { return [] }
        var resources: [String] = []
        for item in array {
            if let string = nonEmptyString(item) {
                resources.append(string)
            } else if let dictionary = item as? [String: Any],
                      let name = nonEmptyString(dictionary["name"]) {
                resources.append(name)
            }
        }
        return resources
    }

    private static func parseTypes(_ value: Any?) -> [String] {
        if let single = value as? String {
            return [single]
        }
        if let dictionary = value as? [String: Any] {
            if let name = nonEmptyString(dictionary["name"]) ?? nonEmptyString(dictionary["type"]) {
                return [name]
            }
            return dictionary.keys.sorted()
        }
        guard let array = value as? [Any] else { return [] }
        var types: [String] = []
        for item in array {
            if let string = nonEmptyString(item) {
                types.append(string)
            } else if let dictionary = item as? [String: Any],
                      let name = nonEmptyString(dictionary["name"]) ?? nonEmptyString(dictionary["type"]) {
                types.append(name)
            }
        }
        return types
    }

    private static func parseCatalogs(_ value: Any?, fallbackType: String?) -> [AddonCatalog] {
        guard let array = value as? [Any] else { return [] }
        var catalogs: [AddonCatalog] = []
        for item in array {
            if let string = nonEmptyString(item) {
                catalogs.append(
                    AddonCatalog(id: string, type: fallbackType ?? "movie", name: nil)
                )
            } else if let dictionary = item as? [String: Any],
                      let id = nonEmptyString(dictionary["id"]) {
                let type = nonEmptyString(dictionary["type"]) ?? fallbackType ?? "movie"
                let name = nonEmptyString(dictionary["name"])
                catalogs.append(AddonCatalog(id: id, type: type, name: name))
            }
        }
        return catalogs
    }

    // MARK: - Model mapping

    private static func metaPreview(from dict: [String: Any]) -> StremioMetaPreview? {
        guard let id = nonEmptyString(dict["id"]) else { return nil }
        let name = nonEmptyString(dict["name"]) ?? nonEmptyString(dict["title"]) ?? id
        let people = Array(stringArray(dict["cast"]).prefix(8)) + stringArray(dict["director"])
        return StremioMetaPreview(
            id: id,
            type: nonEmptyString(dict["type"]),
            name: name,
            poster: url(dict["poster"]),
            background: url(dict["background"]),
            logo: url(dict["logo"]),
            description: nonEmptyString(dict["description"]),
            releaseInfo: nonEmptyString(dict["releaseInfo"]) ?? nonEmptyString(dict["release_info"]),
            imdbRating: double(dict["imdbRating"]) ?? double(dict["imdb_rating"]),
            genres: stringArray(dict["genres"]),
            people: people.isEmpty ? nil : people
        )
    }

    private static func meta(from dict: [String: Any]) -> StremioMeta {
        let id = nonEmptyString(dict["id"]) ?? ""
        let videos = dictionaryArray(dict["videos"]).compactMap { video -> StremioVideo? in
            guard let videoID = nonEmptyString(video["id"]) else { return nil }
            return StremioVideo(
                id: videoID,
                title: nonEmptyString(video["title"]) ?? nonEmptyString(video["name"]),
                season: int(video["season"]),
                episode: int(video["episode"]) ?? int(video["number"]),
                overview: nonEmptyString(video["overview"]),
                thumbnail: url(video["thumbnail"]),
                released: nonEmptyString(video["released"])
            )
        }
        return StremioMeta(
            id: id,
            type: nonEmptyString(dict["type"]),
            name: nonEmptyString(dict["name"]) ?? nonEmptyString(dict["title"]) ?? id,
            poster: url(dict["poster"]),
            background: url(dict["background"]),
            logo: url(dict["logo"]),
            description: nonEmptyString(dict["description"]),
            releaseInfo: nonEmptyString(dict["releaseInfo"]),
            imdbRating: double(dict["imdbRating"]),
            genres: stringArray(dict["genres"]),
            runtime: nonEmptyString(dict["runtime"]),
            cast: stringArray(dict["cast"]),
            director: stringArray(dict["director"]),
            videos: videos,
            writer: stringArray(dict["writer"]).isEmpty ? nil : stringArray(dict["writer"]),
            country: nonEmptyString(dict["country"]),
            language: nonEmptyString(dict["language"])
        )
    }

    private static func stream(
        from dict: [String: Any],
        addon: Addon,
        type: String,
        id: String,
        index: Int
    ) -> Stream? {
        let urlString = nonEmptyString(dict["url"])
        let infoHash = nonEmptyString(dict["infoHash"])
        let behaviorHints = dict["behaviorHints"] as? [String: Any] ?? [:]

        var headers: [String: String] = [:]
        if let directHeaders = dict["headers"] as? [String: Any] {
            for (key, value) in directHeaders {
                if let string = stringValue(value) { headers[key] = string }
            }
        }
        if let proxyHeaders = behaviorHints["proxyHeaders"] as? [String: Any],
           let requestHeaders = proxyHeaders["request"] as? [String: Any] {
            for (key, value) in requestHeaders {
                if let string = stringValue(value) { headers[key] = string }
            }
        }

        let source: StreamSource
        if let urlString, let url = Self.httpURL(urlString) {
            source = .direct(url: url)
        } else if let infoHash {
            let fileIndex = int(dict["fileIdx"]) ?? int(dict["fileIndex"])
            let fileName = nonEmptyString(behaviorHints["filename"])
                ?? nonEmptyString(behaviorHints["fileName"])
            let magnetURI = Self.magnetURI(
                infoHash: infoHash,
                sources: stringArray(dict["sources"])
            )
            source = .torrent(
                magnetURI: magnetURI,
                infoHash: infoHash,
                fileIndex: fileIndex,
                fileName: fileName
            )
        } else {
            return nil
        }

        let streamName = nonEmptyString(dict["name"])
        let streamTitle = nonEmptyString(dict["title"])
        let streamDescription = nonEmptyString(dict["description"])
        let displayTitle = streamTitle ?? streamName ?? streamDescription
        let metadataText = [streamName, streamTitle, streamDescription]
            .compactMap { $0 }
            .joined(separator: " ")
        let parsed = StreamMetadataParser.parse(metadataText)

        let explicitSize = behaviorHints["videoSize"].flatMap { value -> Int64? in
            if let number = value as? NSNumber { return number.int64Value }
            if let string = value as? String { return Int64(string) }
            return nil
        }
        let sizeBytes = explicitSize ?? parsed.sizeBytes

        let subtitles = dictionaryArray(dict["subtitles"]).compactMap { item -> StreamSubtitle? in
            guard let subtitleURLString = nonEmptyString(item["url"]),
                  let subtitleURL = URL(string: subtitleURLString) else {
                return nil
            }
            let language = nonEmptyString(item["lang"]) ?? nonEmptyString(item["language"]) ?? "und"
            let label = nonEmptyString(item["label"]) ?? nonEmptyString(item["name"])
            return StreamSubtitle(url: subtitleURL, language: language, label: label)
        }

        return Stream(
            id: "addon:\(addon.id):\(type):\(id):\(index)",
            title: displayTitle,
            source: source,
            providerKind: .addon,
            providerID: addon.id,
            quality: parsed.quality,
            seeders: parsed.seeders,
            sizeBytes: sizeBytes,
            headers: headers,
            subtitles: subtitles,
            hdrFormat: parsed.hdrFormat,
            codec: parsed.codec,
            audioFormat: parsed.audioFormat
        )
    }

    private static func magnetURI(infoHash: String, sources: [String]) -> String {
        var magnet = "magnet:?xt=urn:btih:\(infoHash)"
        let strictAllowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~"))
        for source in sources {
            var tracker = source.trimmingCharacters(in: .whitespacesAndNewlines)
            if tracker.isEmpty { continue }
            if tracker.lowercased().hasPrefix("tracker:") {
                tracker = String(tracker.dropFirst("tracker:".count))
            }
            if tracker.lowercased().hasPrefix("dht:") {
                continue
            }
            let encoded = tracker.addingPercentEncoding(withAllowedCharacters: strictAllowed) ?? tracker
            magnet += "&tr=\(encoded)"
        }
        return TorrentMagnet.addingDefaultTrackersIfNeeded(to: magnet)
    }

    // MARK: - Timeout helper

    private static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let nanos = UInt64(max(0.001, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: nanos)
                throw StremioError.timeout
            }
            do {
                guard let first = try await group.next() else {
                    group.cancelAll()
                    throw StremioError.invalidResponse
                }
                group.cancelAll()
                return first
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    private static func supports(_ addon: Addon, resource: String) -> Bool {
        if addon.resources.isEmpty { return true }
        return addon.resources.contains { $0.lowercased() == resource }
    }

    // MARK: - JSON helpers

    private static func jsonObject(from data: Data) throws -> [String: Any] {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw StremioError.invalidResponse
        }
        guard let dictionary = root as? [String: Any] else {
            throw StremioError.invalidResponse
        }
        return dictionary
    }

    private static func dictionaryArray(_ value: Any?) -> [[String: Any]] {
        (value as? [[String: Any]]) ?? []
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func stringArray(_ value: Any?) -> [String] {
        if let array = value as? [String] { return array }
        if let array = value as? [Any] {
            return array.compactMap { nonEmptyString($0) }
        }
        if let single = nonEmptyString(value) { return [single] }
        return []
    }

    private static func url(_ value: Any?) -> URL? {
        guard let string = nonEmptyString(value) else { return nil }
        return httpURL(string)
    }

    private static func httpURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}
