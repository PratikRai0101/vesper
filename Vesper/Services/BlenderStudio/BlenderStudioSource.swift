import Foundation

// MARK: - File list

/// One video file PeerTube offers for a film.
struct BlenderStudioFile: Codable, Sendable, Hashable {
    let label: String
    let width: Int
    let height: Int
    let sizeBytes: Int64
    let fps: Double?
    let url: URL

    init(label: String, width: Int, height: Int, sizeBytes: Int64, fps: Double?, url: URL) {
        self.label = label
        self.width = width
        self.height = height
        self.sizeBytes = sizeBytes
        self.fps = fps
        self.url = url
    }

    private enum CodingKeys: String, CodingKey {
        case label, width, height, sizeBytes, fps, url
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        sizeBytes = try container.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        fps = try container.decodeIfPresent(Double.self, forKey: .fps)
        url = try container.decode(URL.self, forKey: .url)
    }
}

struct BlenderStudioCaption: Codable, Sendable, Hashable {
    let languageID: String
    let label: String
    let url: URL
}

/// The files and captions of one film, as fetched from the site or kept as
/// the bundled fallback.
struct BlenderStudioFileList: Codable, Sendable, Hashable {
    var files: [BlenderStudioFile]
    var captions: [BlenderStudioCaption]
    var downloadEnabled: Bool
    /// When the site gave this answer; nil for the bundled copy.
    var fetchedAt: Date?

    init(files: [BlenderStudioFile], captions: [BlenderStudioCaption] = [], downloadEnabled: Bool = true) {
        self.files = files
        self.captions = captions
        self.downloadEnabled = downloadEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case files, captions, downloadEnabled, fetchedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = try container.decodeIfPresent([BlenderStudioFile].self, forKey: .files) ?? []
        captions = try container.decodeIfPresent([BlenderStudioCaption].self, forKey: .captions) ?? []
        downloadEnabled = try container.decodeIfPresent(Bool.self, forKey: .downloadEnabled) ?? true
        fetchedAt = try container.decodeIfPresent(Date.self, forKey: .fetchedAt)
    }
}

// MARK: - Parsing

/// Parses Blender's PeerTube responses. No network here, so tests can feed a
/// saved JSON.
enum BlenderStudioParser {
    struct Video: Equatable {
        let files: [BlenderStudioFile]
        let downloadEnabled: Bool
    }

    private struct RawVideo: Decodable {
        let files: [RawFile]?
        let streamingPlaylists: [RawPlaylist]?
        let downloadEnabled: Bool?
    }

    private struct RawPlaylist: Decodable {
        let files: [RawFile]?
    }

    private struct RawFile: Decodable {
        let resolution: RawResolution?
        let width: Int?
        let height: Int?
        let size: Int64?
        let fps: Double?
        let fileUrl: String?
        let hasVideo: Bool?
    }

    private struct RawResolution: Decodable {
        let label: String?
    }

    private struct RawCaptions: Decodable {
        let data: [RawCaption]?
    }

    private struct RawCaption: Decodable {
        let language: RawLanguage?
        let captionPath: String?
        let fileUrl: String?
    }

    private struct RawLanguage: Decodable {
        let id: String?
        let label: String?
    }

    static func parseVideo(_ data: Data) throws -> Video {
        let raw = try JSONDecoder().decode(RawVideo.self, from: data)
        var rawFiles = raw.files ?? []
        if rawFiles.isEmpty {
            rawFiles = (raw.streamingPlaylists ?? []).flatMap { $0.files ?? [] }
        }
        let files = rawFiles.compactMap(file(from:))
        return Video(files: files, downloadEnabled: raw.downloadEnabled ?? true)
    }

    private static func file(from raw: RawFile) -> BlenderStudioFile? {
        guard raw.hasVideo != false,
              let width = raw.width, width > 0,
              let height = raw.height, height > 0,
              let rawURL = raw.fileUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return nil
        }
        let rawLabel = raw.resolution?.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = rawLabel.isEmpty ? "\(height)p" : rawLabel
        if label.lowercased().contains("audio") { return nil }
        return BlenderStudioFile(
            label: label,
            width: width,
            height: height,
            sizeBytes: max(0, raw.size ?? 0),
            fps: raw.fps.flatMap { $0 > 0 ? $0 : nil },
            url: url
        )
    }

    static func parseCaptions(_ data: Data, baseURL: URL) -> [BlenderStudioCaption] {
        guard let raw = try? JSONDecoder().decode(RawCaptions.self, from: data) else { return [] }
        var seen = Set<String>()
        var captions: [BlenderStudioCaption] = []
        for item in raw.data ?? [] {
            let languageID = item.language?.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !languageID.isEmpty, seen.insert(languageID.lowercased()).inserted else { continue }
            let rawURL = item.fileUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let url: URL?
            if rawURL.lowercased().hasPrefix("http://") || rawURL.lowercased().hasPrefix("https://") {
                url = URL(string: rawURL)
            } else if let path = item.captionPath, !path.isEmpty {
                url = URL(string: path, relativeTo: baseURL)?.absoluteURL
            } else {
                url = nil
            }
            guard let url else { continue }
            let label = item.language?.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            captions.append(
                BlenderStudioCaption(
                    languageID: languageID,
                    label: label.isEmpty ? languageID : label,
                    url: url
                )
            )
        }
        return captions.enumerated().sorted { left, right in
            let leftEnglish = left.element.languageID.lowercased() == "en"
            let rightEnglish = right.element.languageID.lowercased() == "en"
            if leftEnglish != rightEnglish { return leftEnglish }
            return left.offset < right.offset
        }.map(\.element)
    }
}

// MARK: - Bundled copy

enum BlenderStudioBundled {
    private struct Document: Decodable {
        let lists: [String: BlenderStudioFileList]
    }

    static func decode(_ data: Data) throws -> [String: BlenderStudioFileList] {
        try JSONDecoder().decode(Document.self, from: data).lists
    }

    static func load(from bundle: Bundle = .main) -> [String: BlenderStudioFileList] {
        guard let url = bundle.url(forResource: "BlenderStudioFiles", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let lists = try? decode(data) else {
            return [:]
        }
        return lists
    }
}

// MARK: - Remembered file lists

/// Keeps file lists that came from the site so the next request is answered
/// from memory or disk. A bundled copy stays the fallback.
final class BlenderStudioFileCache: @unchecked Sendable {
    private let lock = NSLock()
    private var lists: [String: BlenderStudioFileList]
    private let fileURL: URL?

    init(directory: URL?) {
        fileURL = directory?.appendingPathComponent("BlenderStudioFiles.json")
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: BlenderStudioFileList].self, from: data) {
            lists = saved
        } else {
            lists = [:]
        }
    }

    func list(for key: String) -> BlenderStudioFileList? {
        lock.lock()
        defer { lock.unlock() }
        return lists[key]
    }

    func save(_ list: BlenderStudioFileList, for key: String) {
        lock.lock()
        lists[key] = list
        if let fileURL, let data = try? JSONEncoder().encode(lists) {
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: fileURL, options: .atomic)
        }
        lock.unlock()
    }
}

// MARK: - The source

/// Turns a Blender Studio film into direct Streams. The file list is asked
/// for when needed and remembered; the bundled copy answers when the site
/// does not.
final class BlenderStudioSource: @unchecked Sendable {
    static let providerID = "blender-studio"
    static let defaultBaseURL = URL(string: "https://video.blender.org/api/v1/videos/")!

    let session: URLSession
    let baseURL: URL
    let cache: BlenderStudioFileCache
    let bundled: [String: BlenderStudioFileList]
    let timeout: TimeInterval

    init(
        session: URLSession = .shared,
        baseURL: URL = BlenderStudioSource.defaultBaseURL,
        cache: BlenderStudioFileCache? = nil,
        bundled: [String: BlenderStudioFileList]? = nil,
        timeout: TimeInterval = 5
    ) {
        self.session = session
        self.baseURL = baseURL
        self.cache = cache ?? BlenderStudioFileCache(directory: nil)
        self.bundled = bundled ?? BlenderStudioBundled.load()
        self.timeout = max(0.05, timeout)
    }

    /// Remembered or bundled without any network. Used to draw sizes at once.
    func immediateFileList(for film: BlenderStudioFilm) -> BlenderStudioFileList? {
        cache.list(for: film.fileKey) ?? bundled[film.fileKey]
    }

    /// Remembered if we have it, asked again in the background after a week;
    /// otherwise asks the site and falls back to the bundled copy.
    func fileList(for film: BlenderStudioFilm) async -> BlenderStudioFileList? {
        if let remembered = cache.list(for: film.fileKey) {
            if Date().timeIntervalSince(remembered.fetchedAt ?? .distantPast) > 7 * 86_400 {
                Task { await self.refresh(film) }
            }
            return remembered
        }
        return await refresh(film) ?? bundled[film.fileKey]
    }

    @discardableResult
    private func refresh(_ film: BlenderStudioFilm) async -> BlenderStudioFileList? {
        guard var fetched = await fetchFromSite(film) else { return nil }
        fetched.fetchedAt = Date()
        cache.save(fetched, for: film.fileKey)
        return fetched
    }

    func streams(for film: BlenderStudioFilm) async -> [Stream] {
        guard let list = await fileList(for: film) else { return [] }
        return BlenderStudioStreamMapper.streams(for: film, list: list)
    }

    // MARK: - Site

    private func fetchFromSite(_ film: BlenderStudioFilm) async -> BlenderStudioFileList? {
        guard let uuid = film.uuid, !uuid.isEmpty else { return nil }
        let timeout = self.timeout
        return await withTaskGroup(of: BlenderStudioFileList?.self) { group in
            group.addTask { await self.requestList(uuid: uuid) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            guard let first = await group.next() else {
                group.cancelAll()
                return nil
            }
            group.cancelAll()
            return first ?? nil
        }
    }

    private func requestList(uuid: String) async -> BlenderStudioFileList? {
        let videoURL = baseURL.appendingPathComponent(uuid)
        guard let videoData = await fetchData(from: videoURL),
              let video = try? BlenderStudioParser.parseVideo(videoData),
              !video.files.isEmpty else {
            return nil
        }
        var captions: [BlenderStudioCaption] = []
        if let captionData = await fetchData(from: videoURL.appendingPathComponent("captions")) {
            captions = BlenderStudioParser.parseCaptions(captionData, baseURL: baseURL)
        }
        return BlenderStudioFileList(
            files: video.files,
            captions: captions,
            downloadEnabled: video.downloadEnabled
        )
    }

    private func fetchData(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }
}

// MARK: - Stream mapping

enum BlenderStudioStreamMapper {
    static func streams(for film: BlenderStudioFilm, list: BlenderStudioFileList) -> [Stream] {
        list.files
            .filter { $0.width > 0 && $0.height > 0 }
            .map { stream(for: film, file: $0, list: list) }
    }

    static func stream(
        for film: BlenderStudioFilm,
        file: BlenderStudioFile,
        list: BlenderStudioFileList
    ) -> Stream {
        let subtitles = list.captions.map {
            StreamSubtitle(url: $0.url, language: $0.languageID, label: $0.label)
        }
        let fpsText = file.fps.flatMap { $0 > 0 ? "\(Int($0.rounded())) fps" : nil }
        let title = ["Blender Studio", fpsText].compactMap { $0 }.joined(separator: " · ")
        return Stream(
            id: "blender:\(film.id):\(file.label.lowercased()):\(file.height)",
            title: title,
            source: .direct(url: file.url),
            providerKind: .studio,
            providerID: BlenderStudioSource.providerID,
            quality: file.label,
            sizeBytes: file.sizeBytes > 0 ? file.sizeBytes : nil,
            subtitles: subtitles,
            fps: file.fps,
            downloadable: list.downloadEnabled
        )
    }
}

// MARK: - Download all

struct BlenderStudioDownloadPick: Identifiable, Equatable, Sendable {
    let film: BlenderStudioFilm
    let file: BlenderStudioFile
    let stream: Stream

    var id: String { film.id }
    var title: Title { BlenderStudioCatalog.title(for: film) }
    var sizeBytes: Int64 { file.sizeBytes }
}

enum BlenderStudioDownloads {
    /// 1080p where there is one, otherwise the best below it; films with
    /// downloads turned off (Singularity) stay out.
    static func pick(from files: [BlenderStudioFile]) -> BlenderStudioFile? {
        let videos = files.filter { $0.width > 0 && $0.height > 0 && $0.sizeBytes > 0 }
        guard !videos.isEmpty else { return nil }
        if let fullHD = videos.first(where: { $0.label.lowercased() == "1080p" || $0.height == 1080 }) {
            return fullHD
        }
        let below = videos.filter { $0.height <= 1080 }
        if let best = (below.isEmpty ? videos : below).max(by: { lhs, rhs in
            if lhs.height != rhs.height { return lhs.height < rhs.height }
            return lhs.sizeBytes < rhs.sizeBytes
        }) {
            return best
        }
        return nil
    }

    static func plan(
        films: [BlenderStudioFilm] = BlenderStudioCatalog.films,
        files: [String: BlenderStudioFileList],
        downloadedTitleIDs: Set<String> = []
    ) -> [BlenderStudioDownloadPick] {
        films.compactMap { film in
            guard !downloadedTitleIDs.contains(BlenderStudioCatalog.title(for: film).id),
                  let list = files[film.fileKey], list.downloadEnabled else { return nil }
            guard let file = pick(from: list.files) else { return nil }
            let stream = BlenderStudioStreamMapper.stream(for: film, file: file, list: list)
            return BlenderStudioDownloadPick(film: film, file: file, stream: stream)
        }
    }

    static func totalBytes(_ picks: [BlenderStudioDownloadPick]) -> Int64 {
        picks.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
    }

    static func sizeText(_ bytes: Int64) -> String {
        StreamRowText.sizeLabel(bytes) ?? "\(bytes) B"
    }
}

enum BlenderStudioDownloadCopy {
    struct Prompt: Equatable, Sendable {
        let title: String
        let message: String
        /// Nil when there is no room; the dialog then only offers "OK".
        let confirmTitle: String?
    }

    static func prompt(count: Int, totalBytes: Int64, freeBytes: Int64?) -> Prompt {
        let size = BlenderStudioDownloads.sizeText(totalBytes)
        if let freeBytes, totalBytes > freeBytes {
            return Prompt(
                title: "Not enough space",
                message: "\(count == 1 ? "This film needs" : "These \(count) films need") \(size), and this iPad has \(BlenderStudioDownloads.sizeText(freeBytes)) free. Free up some space first.",
                confirmTitle: nil
            )
        }
        return Prompt(
            title: count == 1 ? "Download this film?" : "Download \(count) films?",
            message: "The best version up to 1080p, \(size) in total. You’ll find \(count == 1 ? "it" : "them") in Downloads.",
            confirmTitle: "Download"
        )
    }
}

// MARK: - Play one for me

enum BlenderStudioPlayOne {
    /// A film whose Watch Progress is not completed. Falls back to any film if
    /// everything is finished. The index closure keeps it testable.
    static func pick(
        films: [BlenderStudioFilm] = BlenderStudioCatalog.films,
        finishedTitleIDs: Set<String>,
        randomIndex: (Int) -> Int
    ) -> BlenderStudioFilm? {
        guard !films.isEmpty else { return nil }
        let unfinished = films.filter {
            !finishedTitleIDs.contains(BlenderStudioCatalog.title(for: $0).id)
        }
        let pool = unfinished.isEmpty ? films : unfinished
        let raw = randomIndex(pool.count)
        let index = max(0, min(pool.count - 1, raw))
        return pool[index]
    }

    static func randomFilm(
        films: [BlenderStudioFilm] = BlenderStudioCatalog.films,
        finishedTitleIDs: Set<String>
    ) -> BlenderStudioFilm? {
        pick(films: films, finishedTitleIDs: finishedTitleIDs) { count in
            Int.random(in: 0..<max(1, count))
        }
    }
}
