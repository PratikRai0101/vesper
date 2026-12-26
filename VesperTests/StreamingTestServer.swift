import Foundation
import Network
@testable import Vesper

/// Loopback HTTP server that can stream bodies slowly, honour or ignore Range
/// requests, and return arbitrary headers for direct Download tests.
final class StreamingTestServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]

        var range: String? { headers["range"] }
    }

    struct Route: Sendable {
        var status: String = "200 OK"
        var headers: [String: String] = [:]
        var body: Data
        var chunkSize: Int = 16_384
        var chunkDelay: TimeInterval = 0
        var supportRanges: Bool = true
        /// Cuts the connection after this many body bytes.
        var dropAfter: Int?
        /// Waits this long before answering at all.
        var startDelay: TimeInterval = 0

        init(
            status: String = "200 OK",
            headers: [String: String] = [:],
            body: Data,
            chunkSize: Int = 16_384,
            chunkDelay: TimeInterval = 0,
            supportRanges: Bool = true,
            dropAfter: Int? = nil
        ) {
            self.status = status
            self.headers = headers
            self.body = body
            self.chunkSize = chunkSize
            self.chunkDelay = chunkDelay
            self.supportRanges = supportRanges
            self.dropAfter = dropAfter
        }
    }

    private final class Box: @unchecked Sendable {
        let queue: DispatchQueue
        let handler: @Sendable (Request) -> Route?
        private let lock = NSLock()
        private var recorded: [Request] = []

        init(queue: DispatchQueue, handler: @escaping @Sendable (Request) -> Route?) {
            self.queue = queue
            self.handler = handler
        }

        func record(_ request: Request) {
            lock.lock()
            recorded.append(request)
            lock.unlock()
        }

        var requests: [Request] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }
    }

    private let server: LoopbackHTTPServer
    private let box: Box
    let port: UInt16

    var requests: [Request] { box.requests }
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(handler: @escaping @Sendable (Request) -> Route?) throws {
        let queue = DispatchQueue(label: "VesperTests.StreamingTestServer.send")
        let box = Box(queue: queue, handler: handler)
        self.box = box
        let server = try LoopbackHTTPServer { connection, head in
            let request = Self.parse(head)
            box.record(request)
            guard let route = box.handler(request) else {
                LoopbackHTTPServer.respond(
                    status: "404 Not Found",
                    headers: ["Content-Type": "text/plain"],
                    body: Data("not found".utf8),
                    on: connection
                )
                return
            }
            box.queue.asyncAfter(deadline: .now() + route.startDelay) {
                Self.send(route: route, request: request, on: connection, queue: box.queue)
            }
        }
        self.server = server
        self.port = server.port
    }

    func stop() {
        server.stop()
    }

    private static func parse(_ head: String) -> Request {
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.first ?? ""
        let parts = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
        let method = parts.first ?? "GET"
        let target = parts.count > 1 ? parts[1] : "/"
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return Request(method: method, path: path, headers: headers)
    }

    private static func send(
        route: Route,
        request: Request,
        on connection: NWConnection,
        queue: DispatchQueue
    ) {
        var payload = route.body
        var status = route.status
        var headers = route.headers
        if let contentType = headers["Content-Type"] {
            headers["Content-Type"] = contentType
        } else if headers["content-type"] == nil {
            headers["Content-Type"] = "video/x-matroska"
        }

        if route.supportRanges {
            if headers["Accept-Ranges"] == nil {
                headers["Accept-Ranges"] = "bytes"
            }
            if headers["ETag"] == nil {
                headers["ETag"] = "\"vesper-test\""
            }
            if headers["Last-Modified"] == nil {
                headers["Last-Modified"] = "Wed, 21 Oct 2015 07:28:00 GMT"
            }
            if let range = request.range, range.hasPrefix("bytes=") {
                let spec = String(range.dropFirst("bytes=".count))
                let bounds = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                let start = Int(bounds.first ?? "") ?? 0
                let requestedEnd = bounds.count > 1 ? Int(bounds[1]) : nil
                if start >= payload.count {
                    var responseHeaders = headers
                    responseHeaders["Content-Range"] = "bytes */\(payload.count)"
                    LoopbackHTTPServer.respond(
                        status: "416 Range Not Satisfiable",
                        headers: responseHeaders,
                        body: Data(),
                        on: connection
                    )
                    return
                }
                let end = min(payload.count, (requestedEnd.map { $0 + 1 }) ?? payload.count)
                payload = payload.subdata(in: start..<end)
                status = "206 Partial Content"
                headers["Content-Range"] = "bytes \(start)-\(end - 1)/\(route.body.count)"
            }
        } else {
            headers.removeValue(forKey: "Accept-Ranges")
        }
        headers["Content-Length"] = "\(payload.count)"
        headers["Connection"] = "close"

        var head = "HTTP/1.1 \(status)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { error in
            guard error == nil else {
                connection.cancel()
                return
            }
            sendChunk(
                connection: connection,
                payload: payload,
                offset: 0,
                chunkSize: max(1, route.chunkSize),
                delay: route.chunkDelay,
                dropAfter: route.dropAfter,
                queue: queue
            )
        })
    }

    private static func sendChunk(
        connection: NWConnection,
        payload: Data,
        offset: Int,
        chunkSize: Int,
        delay: TimeInterval,
        dropAfter: Int?,
        queue: DispatchQueue
    ) {
        if let dropAfter, offset >= dropAfter {
            connection.forceCancel()
            return
        }
        guard offset < payload.count else {
            connection.send(
                content: nil,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in
                    connection.cancel()
                }
            )
            return
        }
        let end = min(payload.count, offset + chunkSize)
        let chunk = payload.subdata(in: offset..<end)
        connection.send(content: chunk, completion: .contentProcessed { error in
            guard error == nil else {
                connection.cancel()
                return
            }
            let next = { sendChunk(connection: connection, payload: payload, offset: end, chunkSize: chunkSize, delay: delay, dropAfter: dropAfter, queue: queue) }
            if delay > 0 {
                queue.asyncAfter(deadline: .now() + delay, execute: next)
            } else {
                queue.async(execute: next)
            }
        })
    }
}
