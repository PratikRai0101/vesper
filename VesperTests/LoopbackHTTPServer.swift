import Foundation
import Network

/// Minimal loopback TCP/HTTP server for exercising the engine health probe and
/// streaming playback against a controlled local endpoint.
final class LoopbackHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (_ connection: NWConnection, _ requestHead: String) -> Void

    private let listener: NWListener
    private let queue: DispatchQueue
    private let handler: Handler
    private(set) var port: UInt16 = 0

    init(handler: @escaping Handler) throws {
        self.handler = handler
        self.queue = DispatchQueue(label: "VesperTests.LoopbackHTTPServer")
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.port = listener.port?.rawValue ?? 0
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            connection.start(queue: self.queue)
            Self.readRequestHead(from: connection) { [weak self] head in
                self?.handler(connection, head)
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    func stop() {
        listener.cancel()
    }

    deinit {
        listener.cancel()
    }

    private static func readRequestHead(
        from connection: NWConnection,
        buffer: Data = Data(),
        completion: @escaping @Sendable (String) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }
            if let range = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                completion(String(decoding: accumulated[..<range.upperBound], as: UTF8.self))
            } else if error != nil || isComplete || accumulated.count > 65_536 {
                completion(String(decoding: accumulated, as: UTF8.self))
            } else {
                readRequestHead(from: connection, buffer: accumulated, completion: completion)
            }
        }
    }

    /// Sends a complete small HTTP response and closes the connection.
    static func respond(
        status: String,
        headers: [String: String] = [:],
        body: Data = Data(),
        on connection: NWConnection
    ) {
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(key): \(value)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
