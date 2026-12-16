import Foundation
import JavaScriptCore

public struct PluginLogEntry: Sendable, Equatable {
    public enum Level: String, Sendable {
        case log
        case warn
        case error
    }

    public var level: Level
    public var message: String

    public init(level: Level, message: String) {
        self.level = level
        self.message = message
    }
}

public enum JSPluginError: Error, LocalizedError, Equatable {
    case syntaxError(String)
    case runtimeError(String)
    case missingGetStreams
    case timeout(TimeInterval)
    case invalidResult(String)

    public var errorDescription: String? {
        switch self {
        case .syntaxError(let message):
            return "Plugin syntax error: \(message)"
        case .runtimeError(let message):
            return "Plugin runtime error: \(message)"
        case .missingGetStreams:
            return "Plugin does not export a getStreams function."
        case .timeout(let seconds):
            return "Plugin execution timed out after \(Int(seconds * 1000)) ms."
        case .invalidResult(let message):
            return "Plugin returned an invalid result: \(message)"
        }
    }
}

/// Executes Nuvio JS Plugins inside a fresh, isolated JavaScriptCore context
/// on a dedicated background queue with a native URLSession fetch bridge and
/// strict per-run timeouts (ADR-0006).
public struct JSPluginRuntime: Sendable {
    public let session: URLSession
    public let timeout: TimeInterval
    public let userAgent: String
    private let logHandler: (@Sendable (PluginLogEntry) -> Void)?

    public init(
        session: URLSession = .shared,
        timeout: TimeInterval = 22,
        userAgent: String = "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
        logHandler: (@Sendable (PluginLogEntry) -> Void)? = nil
    ) {
        self.session = session
        self.timeout = max(0.01, timeout)
        self.userAgent = userAgent
        self.logHandler = logHandler
    }

    public func getStreams(
        script: String,
        pluginID: String? = nil,
        tmdbID: Int,
        mediaType: String,
        season: Int? = nil,
        episode: Int? = nil
    ) async throws -> [Stream] {
        let queue = DispatchQueue(
            label: "app.vesper.jsplugin.\(UUID().uuidString)",
            qos: .userInitiated
        )
        let run = JSPluginRun(
            runtime: self,
            queue: queue,
            script: script,
            pluginID: pluginID,
            tmdbID: tmdbID,
            mediaType: mediaType,
            season: season,
            episode: episode
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Stream], Error>) in
                run.continuation = continuation
                queue.async { [weak run] in
                    guard let run else { return }
                    self.begin(run)
                }
            }
        } onCancel: {
            queue.async { [weak run] in
                guard let run else { return }
                self.finish(run, .failure(CancellationError()))
            }
        }
    }

    public func getStreams(
        plugin: Plugin,
        script: String,
        title: Title,
        episode: Episode? = nil
    ) async throws -> [Stream] {
        try await getStreams(
            script: script,
            pluginID: plugin.id,
            tmdbID: title.tmdbID,
            mediaType: title.kind == .movie ? "movie" : "tv",
            season: episode?.seasonNumber,
            episode: episode?.episodeNumber
        )
    }

    // MARK: - Run lifecycle

    private func consumeException(_ run: JSPluginRun, _ context: JSContext) -> String? {
        if let exception = context.exception {
            context.exception = nil
            let message = exception.toString() ?? "JavaScript error"
            run.lastExceptionMessage = nil
            return message
        }
        if let message = run.lastExceptionMessage {
            run.lastExceptionMessage = nil
            return message
        }
        return nil
    }

    private func begin(_ run: JSPluginRun) {
        let timeoutWork = DispatchWorkItem { [self] in
            self.finish(run, .failure(JSPluginError.timeout(run.runtime.timeout)))
        }
        run.timeoutWorkItem = timeoutWork
        run.queue.asyncAfter(
            deadline: .now() + run.runtime.timeout,
            execute: timeoutWork
        )

        guard let context = JSContext() else {
            finish(run, .failure(JSPluginError.runtimeError("Could not create JavaScript context.")))
            return
        }
        run.context = context
        context.name = "VesperPlugin"
        context.exceptionHandler = { [weak run] _, exception in
            if let message = exception?.toString() {
                run?.lastExceptionMessage = message
            }
        }

        let logBlock: @convention(block) (String, String) -> Void = { [weak run] level, message in
            guard let run, !run.isFinished else { return }
            run.runtime.emitLog(level: level, message: message)
        }
        let completeBlock: @convention(block) (Bool, String) -> Void = { [weak run] success, payload in
            guard let run, !run.isFinished else { return }
            self.complete(run, success: success, payload: payload)
        }
        let fetchBlock: @convention(block) (String, String, String, String, JSValue, JSValue) -> Void = { [weak run] urlString, method, headersJSON, body, resolve, reject in
            guard let run, !run.isFinished else { return }
            self.startFetch(
                run,
                urlString: urlString,
                method: method,
                headersJSON: headersJSON,
                body: body,
                resolve: resolve,
                reject: reject
            )
        }
        let setTimerBlock: @convention(block) (Int, Double) -> Void = { [weak run] id, delay in
            guard let run, !run.isFinished else { return }
            self.scheduleTimer(run, id: id, delayMilliseconds: delay)
        }
        let clearTimerBlock: @convention(block) (Int) -> Void = { [weak run] id in
            guard let run else { return }
            run.timers.removeValue(forKey: id)?.cancel()
        }

        expose(unsafeBitCast(logBlock, to: AnyObject.self), name: "__nativeLog", in: context)
        expose(unsafeBitCast(completeBlock, to: AnyObject.self), name: "__nativeComplete", in: context)
        expose(unsafeBitCast(fetchBlock, to: AnyObject.self), name: "__nativeFetch", in: context)
        expose(unsafeBitCast(setTimerBlock, to: AnyObject.self), name: "__nativeSetTimer", in: context)
        expose(unsafeBitCast(clearTimerBlock, to: AnyObject.self), name: "__nativeClearTimer", in: context)

        // Load the standard shims first.
        run.lastExceptionMessage = nil
        let shimResult = context.evaluateScript(JSRuntimeShims.source)
        if let message = consumeException(run, context) {
            finish(run, .failure(JSPluginError.runtimeError(Self.truncate(message))))
            return
        }
        guard shimResult != nil else {
            finish(
                run,
                .failure(JSPluginError.runtimeError("Failed to install JavaScript shims."))
            )
            return
        }

        // Evaluate the Plugin script in its own fresh context.
        run.lastExceptionMessage = nil
        let scriptResult = context.evaluateScript(run.script)
        var evaluationError = consumeException(run, context)
        if evaluationError == nil, scriptResult == nil {
            evaluationError = "Plugin script failed to evaluate."
        }
        if let message = evaluationError {
            let truncated = Self.truncate(message)
            if message.contains("SyntaxError") {
                finish(run, .failure(JSPluginError.syntaxError(truncated)))
            } else {
                finish(run, .failure(JSPluginError.runtimeError(truncated)))
            }
            return
        }
        guard !run.isFinished else { return }

        let resolver = context.objectForKeyedSubscript("__vesperResolveGetStreams")
        run.lastExceptionMessage = nil
        let function = resolver?.call(withArguments: [])
        if let message = consumeException(run, context) {
            finish(run, .failure(JSPluginError.runtimeError(Self.truncate(message))))
            return
        }
        guard let function, !function.isUndefined, !function.isNull else {
            finish(run, .failure(JSPluginError.missingGetStreams))
            return
        }

        let seasonArgument: Any = run.season ?? NSNull()
        let episodeArgument: Any = run.episode ?? NSNull()
        run.lastExceptionMessage = nil
        let result = function.call(withArguments: [
            run.tmdbID,
            run.mediaType,
            seasonArgument,
            episodeArgument
        ])
        if let message = consumeException(run, context) {
            if !run.isFinished {
                finish(run, .failure(JSPluginError.runtimeError(Self.truncate(message))))
            }
            return
        }
        guard !run.isFinished else { return }

        let handler = context.objectForKeyedSubscript("__vesperHandleResult")
        run.lastExceptionMessage = nil
        _ = handler?.call(withArguments: [result ?? JSValue(undefinedIn: context) as Any])
        if let message = consumeException(run, context), !run.isFinished {
            finish(run, .failure(JSPluginError.runtimeError(Self.truncate(message))))
        }
    }

    private func complete(_ run: JSPluginRun, success: Bool, payload: String) {
        guard !run.isFinished else { return }
        guard success else {
            finish(run, .failure(JSPluginError.runtimeError(Self.truncate(payload))))
            return
        }
        do {
            let streams = try Self.mapStreams(fromJSON: payload, providerID: run.pluginID)
            finish(run, .success(streams))
        } catch let error as JSPluginError {
            finish(run, .failure(error))
        } catch {
            finish(run, .failure(JSPluginError.invalidResult(error.localizedDescription)))
        }
    }

    private func finish(_ run: JSPluginRun, _ result: Result<[Stream], Error>) {
        guard !run.isFinished else { return }
        run.isFinished = true
        run.timeoutWorkItem?.cancel()
        run.timeoutWorkItem = nil
        for task in run.urlTasks.values {
            task.cancel()
        }
        run.urlTasks.removeAll()
        for timer in run.timers.values {
            timer.cancel()
        }
        run.timers.removeAll()

        let continuation = run.continuation
        run.continuation = nil
        continuation?.resume(with: result)

        // Defer releasing the JSContext until the current JS stack unwinds.
        run.queue.async { [weak run] in
            run?.context = nil
            run?.lastExceptionMessage = nil
        }
    }

    // MARK: - Native shims

    private func expose(_ object: AnyObject, name: String, in context: JSContext) {
        context.setObject(object, forKeyedSubscript: name as NSString)
    }

    private func startFetch(
        _ run: JSPluginRun,
        urlString: String,
        method: String,
        headersJSON: String,
        body: String,
        resolve: JSValue,
        reject: JSValue
    ) {
        guard !run.isFinished else { return }
        guard let url = URL(string: urlString) else {
            reject.call(withArguments: ["Invalid URL"])
            return
        }

        var request = URLRequest(url: url)
        let upperMethod = method.isEmpty ? "GET" : method.uppercased()
        request.httpMethod = upperMethod
        request.timeoutInterval = max(1, run.runtime.timeout)

        let parsedHeaders = (try? JSONSerialization.jsonObject(with: Data(headersJSON.utf8))) as? [String: Any] ?? [:]
        var hasUserAgent = false
        for (key, value) in parsedHeaders {
            guard let string = Self.stringValue(value) else { continue }
            request.setValue(string, forHTTPHeaderField: key)
            if key.lowercased() == "user-agent" {
                hasUserAgent = true
            }
        }
        if !hasUserAgent {
            request.setValue(run.runtime.userAgent, forHTTPHeaderField: "User-Agent")
        }
        if !body.isEmpty, upperMethod != "GET", upperMethod != "HEAD" {
            request.httpBody = Data(body.utf8)
        }

        let taskID = run.nextTaskID
        run.nextTaskID += 1
        let session = run.runtime.session
        let task = session.dataTask(with: request) { [weak run] data, response, error in
            guard let run else { return }
            run.queue.async { [weak run] in
                guard let run else { return }
                run.urlTasks.removeValue(forKey: taskID)
                guard !run.isFinished, let context = run.context else { return }

                if let error {
                    reject.call(withArguments: [error.localizedDescription])
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    reject.call(withArguments: ["Invalid response"])
                    return
                }

                let responseData = data ?? Data()
                let bodyString = String(data: responseData, encoding: .utf8)
                    ?? String(decoding: responseData, as: UTF8.self)
                var responseHeaders: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    responseHeaders[String(describing: key)] = String(describing: value)
                }
                let statusText = Self.statusText(for: http.statusCode)
                let maker = context.objectForKeyedSubscript("__makeResponse")
                let responseObject = maker?.call(withArguments: [
                    http.statusCode,
                    statusText,
                    http.url?.absoluteString ?? urlString,
                    responseHeaders,
                    bodyString
                ])
                if let exception = context.exception {
                    context.exception = nil
                    reject.call(withArguments: [exception.toString() ?? "Failed to build response"])
                    return
                }
                resolve.call(withArguments: [responseObject ?? JSValue(undefinedIn: context) as Any])
                if let exception = context.exception {
                    context.exception = nil
                    reject.call(withArguments: [exception.toString() ?? "JavaScript error"])
                }
            }
        }
        run.urlTasks[taskID] = task
        task.resume()
    }

    private func scheduleTimer(_ run: JSPluginRun, id: Int, delayMilliseconds: Double) {
        guard !run.isFinished else { return }
        let delay = max(0, delayMilliseconds) / 1000.0
        let work = DispatchWorkItem { [weak run] in
            guard let run, !run.isFinished else { return }
            run.timers.removeValue(forKey: id)
            self.fireTimer(run, id: id)
        }
        run.timers[id] = work
        run.queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fireTimer(_ run: JSPluginRun, id: Int) {
        guard !run.isFinished, let context = run.context else { return }
        let function = context.objectForKeyedSubscript("__fireTimer")
        _ = function?.call(withArguments: [id])
        if let exception = context.exception {
            context.exception = nil
            run.runtime.emitLog(
                level: "error",
                message: exception.toString() ?? "Timer callback error"
            )
        }
    }

    // MARK: - Logging

    func emitLog(level: String, message: String) {
        guard let logHandler else { return }
        let parsedLevel = PluginLogEntry.Level(rawValue: level) ?? .log
        let redacted = Self.redact(Self.truncate(message, limit: 2_000))
        logHandler(PluginLogEntry(level: parsedLevel, message: redacted))
    }

    private static func redact(_ message: String) -> String {
        var result = message
        let patterns: [(String, String)] = [
            (#"(?i)(authorization\s*[:=]\s*["']?\s*(?:bearer\s+)?)[^\s"',}]+"#, "$1<redacted>"),
            (#"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+"#, "$1<redacted>"),
            (#"(?i)(api[_-]?key\s*[:=]\s*["']?)[^&\s"',}]+"#, "$1<redacted>"),
            (#"(?i)((?:access_token|refresh_token|token|client_secret)\s*[:=]\s*["']?)[^&\s"',}]+"#, "$1<redacted>")
        ]
        for (pattern, replacement) in patterns {
            result = result.replacingOccurrences(
                of: pattern,
                with: replacement,
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return result
    }

    // MARK: - Result mapping

    private static func mapStreams(fromJSON json: String, providerID: String?) throws -> [Stream] {
        guard let data = json.data(using: .utf8) else {
            throw JSPluginError.invalidResult("Result was not valid UTF-8.")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw JSPluginError.invalidResult("Result was not valid JSON.")
        }
        if parsed is NSNull {
            return []
        }

        let rawStreams: [[String: Any]]
        if let array = parsed as? [[String: Any]] {
            rawStreams = array
        } else if let dictionary = parsed as? [String: Any] {
            if let streams = dictionary["streams"] as? [[String: Any]] {
                rawStreams = streams
            } else if let stream = dictionary["streams"] as? [String: Any] {
                rawStreams = [stream]
            } else if dictionary["streams"] is NSNull {
                rawStreams = []
            } else {
                rawStreams = [dictionary]
            }
        } else {
            throw JSPluginError.invalidResult("Result was not an array or object.")
        }

        var streams: [Stream] = []
        for (index, item) in rawStreams.enumerated() {
            guard let urlString = firstNonEmptyString(in: item, keys: ["url", "directUrl", "file", "link", "src"]),
                  let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }

            var headers: [String: String] = [:]
            for headerKey in ["headers", "httpHeaders"] {
                if let headerDict = item[headerKey] as? [String: Any] {
                    for (key, value) in headerDict {
                        if let string = stringValue(value) {
                            headers[key] = string
                        }
                    }
                }
            }
            if let referer = nonEmptyString(item["referer"]) ?? nonEmptyString(item["referrer"]) {
                let hasReferer = headers.keys.contains { $0.lowercased() == "referer" }
                if !hasReferer {
                    headers["Referer"] = referer
                }
            }

            let name = nonEmptyString(item["name"])
            let title = nonEmptyString(item["title"]) ?? name
            let description = nonEmptyString(item["description"])
            let explicitQuality = nonEmptyString(item["quality"])
            let metadataText = [name, title, explicitQuality, description]
                .compactMap { $0 }
                .joined(separator: " ")
            let parsedMetadata = StreamMetadataParser.parse(metadataText)

            let explicitSize = StreamMetadataParser.parseBytes(item["sizeBytes"])
                ?? StreamMetadataParser.parseBytes(item["size"])
            let sizeBytes = explicitSize ?? parsedMetadata.sizeBytes
            let seeders = intValue(item["seeders"]) ?? parsedMetadata.seeders

            var subtitles: [StreamSubtitle] = []
            if let subtitleArray = item["subtitles"] as? [[String: Any]] {
                for subtitle in subtitleArray {
                    guard let subtitleURLString = nonEmptyString(subtitle["url"]),
                          let subtitleURL = URL(string: subtitleURLString) else {
                        continue
                    }
                    let language = nonEmptyString(subtitle["lang"])
                        ?? nonEmptyString(subtitle["language"])
                        ?? "und"
                    let label = nonEmptyString(subtitle["label"])
                        ?? nonEmptyString(subtitle["name"])
                    subtitles.append(
                        StreamSubtitle(url: subtitleURL, language: language, label: label)
                    )
                }
            }

            streams.append(
                Stream(
                    id: "plugin:\(providerID ?? "unknown"):\(index):\(url.absoluteString)",
                    title: title,
                    source: .direct(url: url),
                    providerKind: .plugin,
                    providerID: providerID,
                    quality: explicitQuality ?? parsedMetadata.quality,
                    seeders: seeders,
                    sizeBytes: sizeBytes,
                    headers: headers,
                    subtitles: subtitles,
                    hdrFormat: parsedMetadata.hdrFormat,
                    codec: parsedMetadata.codec,
                    audioFormat: parsedMetadata.audioFormat
                )
            )
        }
        return streams
    }

    private static func statusText(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return HTTPURLResponse.localizedString(forStatusCode: status)
        }
    }

    private static func truncate(_ message: String, limit: Int = 600) -> String {
        if message.count <= limit { return message }
        return String(message.prefix(limit)) + "…"
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func firstNonEmptyString(in dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = nonEmptyString(dictionary[key]) {
                return value
            }
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }
}

private final class JSPluginRun: @unchecked Sendable {
    let runtime: JSPluginRuntime
    let queue: DispatchQueue
    let script: String
    let pluginID: String?
    let tmdbID: Int
    let mediaType: String
    let season: Int?
    let episode: Int?

    var continuation: CheckedContinuation<[Stream], Error>?
    var context: JSContext?
    var isFinished = false
    var timeoutWorkItem: DispatchWorkItem?
    var urlTasks: [Int: URLSessionDataTask] = [:]
    var nextTaskID = 0
    var timers: [Int: DispatchWorkItem] = [:]
    var lastExceptionMessage: String?

    init(
        runtime: JSPluginRuntime,
        queue: DispatchQueue,
        script: String,
        pluginID: String?,
        tmdbID: Int,
        mediaType: String,
        season: Int?,
        episode: Int?
    ) {
        self.runtime = runtime
        self.queue = queue
        self.script = script
        self.pluginID = pluginID
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.season = season
        self.episode = episode
    }
}
