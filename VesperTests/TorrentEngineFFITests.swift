import XCTest
import VesperTorrent

final class TorrentEngineFFITests: XCTestCase {
    func testEngineStartsWithEphemeralLocalhostPortAndStops() async throws {
        var startError: UnsafeMutablePointer<CChar>?
        let handle = vesper_engine_start(
            "{\"disableDht\":true,\"disableTrackers\":true,\"ipv4Only\":true}",
            &startError
        )
        if let startError {
            let message = String(cString: startError)
            vesper_string_free(startError)
            XCTFail("Engine failed to start: \(message)")
            return
        }
        let engine = try XCTUnwrap(handle)
        defer { vesper_engine_stop(engine) }

        let port = vesper_engine_http_port(engine)
        XCTAssertGreaterThan(port, 0)

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/torrents"))
        let (data, response) = try await URLSession.shared.data(from: url)
        let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(httpResponse.statusCode, 200)
        let body = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(body.contains("\"torrents\""), "Unexpected HTTP API body: \(body)")

        var listError: UnsafeMutablePointer<CChar>?
        let listPointer = vesper_engine_list(engine, &listError)
        XCTAssertNil(listError)
        let listCString = try XCTUnwrap(listPointer)
        let listJSON = String(cString: listCString)
        vesper_string_free(listCString)
        let decoded = try JSONSerialization.jsonObject(with: Data(listJSON.utf8)) as? [String: Any]
        let torrents = try XCTUnwrap(decoded?["torrents"] as? [[String: Any]])
        XCTAssertTrue(torrents.isEmpty)
    }

    func testInvalidMagnetReturnsErrorWithoutPanicking() throws {
        var startError: UnsafeMutablePointer<CChar>?
        let handle = vesper_engine_start(
            "{\"disableDht\":true,\"disableTrackers\":true,\"ipv4Only\":true}",
            &startError
        )
        XCTAssertNil(startError)
        let engine = try XCTUnwrap(handle)
        defer { vesper_engine_stop(engine) }

        var addError: UnsafeMutablePointer<CChar>?
        let invalidMagnet = "magnet:?xt=urn:btih:this-is-not-hex"
        let result = invalidMagnet.withCString { magnetPointer in
            vesper_engine_add_magnet(engine, magnetPointer, nil, true, &addError)
        }
        XCTAssertNil(result)
        let errorPointer = try XCTUnwrap(addError)
        let message = String(cString: errorPointer)
        vesper_string_free(errorPointer)
        XCTAssertFalse(message.isEmpty)

        // The engine remains usable after the rejected add.
        var listError: UnsafeMutablePointer<CChar>?
        let listPointer = vesper_engine_list(engine, &listError)
        XCTAssertNil(listError)
        if let listPointer {
            vesper_string_free(listPointer)
        }
    }
}
