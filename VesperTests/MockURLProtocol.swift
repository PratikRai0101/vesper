import Foundation
import XCTest
@testable import Vesper

/// Reusable URLProtocol stub for deterministic URLSession-based tests.
final class MockURLProtocol: URLProtocol {
    struct Stub {
        var statusCode: Int
        var headers: [String: String]
        var body: Data
        var delay: TimeInterval
        var error: Error?

        init(
            statusCode: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data = Data(),
            delay: TimeInterval = 0,
            error: Error? = nil
        ) {
            self.statusCode = statusCode
            self.headers = headers
            self.body = body
            self.delay = delay
            self.error = error
        }

        static func json(
            _ string: String,
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            delay: TimeInterval = 0
        ) -> Stub {
            Stub(
                statusCode: status,
                headers: headers,
                body: Data(string.utf8),
                delay: delay
            )
        }
    }

    struct CapturedRequest {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data?

        init(request: URLRequest) {
            self.url = request.url ?? URL(string: "about:blank")!
            self.method = request.httpMethod ?? "GET"
            var normalizedHeaders: [String: String] = [:]
            for (key, value) in request.allHTTPHeaderFields ?? [:]
            where key != MockURLProtocol.generationHeader {
                normalizedHeaders[key] = value
            }
            self.headers = normalizedHeaders
            if let httpBody = request.httpBody {
                self.body = httpBody
            } else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                self.body = data
            } else {
                self.body = nil
            }
        }

        var path: String { url.path }
        var percentEncodedPath: String {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        }
        var queryItems: [URLQueryItem] {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        }

        func queryValue(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value
        }

        func queryValues(_ name: String) -> [String] {
            queryItems.filter { $0.name == name }.compactMap(\.value)
        }

        func header(_ name: String) -> String? {
            if let exact = headers[name] { return exact }
            return headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value
        }

        var bodyString: String? {
            guard let body else { return nil }
            return String(data: body, encoding: .utf8)
        }

        var jsonObject: [String: Any]? {
            guard let body else { return nil }
            return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        }

        var jsonArray: [[String: Any]]? {
            guard let body else { return nil }
            return (try? JSONSerialization.jsonObject(with: body)) as? [[String: Any]]
        }
    }

    typealias Handler = (CapturedRequest) throws -> Stub

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var capturedRequests: [CapturedRequest] = []
    /// Tags each session with the test that made it, so background work left
    /// over from an earlier test cannot reach a later test's stubs.
    private static let generationHeader = "X-Mock-Generation"
    private static var generation = 0

    static func setHandler(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        capturedRequests = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        capturedRequests = []
        generation += 1
        lock.unlock()
    }

    static var requests: [CapturedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequests
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequests.count
    }

    static func makeSession(timeout: TimeInterval = 30) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        lock.lock()
        configuration.httpAdditionalHeaders = [generationHeader: String(generation)]
        lock.unlock()
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }

    private var stateLock = NSLock()
    private var stopped = false

    private func markStopped() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
    }

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let captured = CapturedRequest(request: request)

        MockURLProtocol.lock.lock()
        if let tag = request.value(forHTTPHeaderField: MockURLProtocol.generationHeader),
           tag != String(MockURLProtocol.generation) {
            MockURLProtocol.lock.unlock()
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        let currentHandler = MockURLProtocol.handler
        MockURLProtocol.capturedRequests.append(captured)
        MockURLProtocol.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }

        let stub: Stub
        do {
            stub = try currentHandler(captured)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        if stub.delay > 0 {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + stub.delay) { [weak self] in
                guard let self, !self.isStopped() else { return }
                self.deliver(stub)
            }
        } else {
            deliver(stub)
        }
    }

    private func deliver(_ stub: Stub) {
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: stub.statusCode,
                  httpVersion: "HTTP/1.1",
                  headerFields: stub.headers
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        markStopped()
    }
}
