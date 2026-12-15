import XCTest
@testable import Vesper

private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: P2PNetworkSnapshot

    init(_ snapshot: P2PNetworkSnapshot) {
        self.value = snapshot
    }

    var snapshot: P2PNetworkSnapshot {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}

final class P2PNetworkGuardTests: XCTestCase {
    private let infoHash = String(repeating: "a", count: 40)

    private func makeTorrentStream() -> Vesper.Stream {
        Vesper.Stream(
            id: "addon:torrent",
            source: .torrent(
                magnetURI: "magnet:?xt=urn:btih:\(infoHash)",
                infoHash: infoHash,
                fileIndex: 0,
                fileName: "video.mkv"
            )
        )
    }

    private func makeDirectStream(fileURL: Bool = false) -> Vesper.Stream {
        let url = fileURL
            ? URL(fileURLWithPath: "/tmp/Vesper/Downloads/video.mkv")
            : URL(string: "https://cdn.example.com/video.mkv")!
        return Vesper.Stream(id: "addon:direct", source: .direct(url: url))
    }

    func testLocalFilesAndDirectStreamsAreAlwaysAllowed() {
        let box = SnapshotBox(
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: true,
                isWiFi: false,
                isVPNActive: false
            )
        )
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let strictSettings = AppSettings(vpnOnlyP2P: true, wifiOnlyP2P: true)

        XCTAssertEqual(
            guardInstance.evaluate(stream: makeDirectStream(), settings: strictSettings),
            .allowed
        )
        XCTAssertEqual(
            guardInstance.evaluate(stream: makeDirectStream(fileURL: true), settings: strictSettings),
            .allowed
        )
        XCTAssertEqual(
            guardInstance.evaluate(stream: makeTorrentStream(), settings: strictSettings),
            .blocked(.vpnRequired)
        )
    }

    func testVPNOnlyBlocksTorrentsWithoutVPNAndAllowsWithVPN() {
        let box = SnapshotBox(P2PNetworkSnapshot(isVPNActive: false))
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let settings = AppSettings(vpnOnlyP2P: true)
        let stream = makeTorrentStream()

        XCTAssertEqual(guardInstance.evaluate(stream: stream, settings: settings), .blocked(.vpnRequired))

        box.snapshot = P2PNetworkSnapshot(isVPNActive: true, activeVPNInterfaces: ["utun4"])
        XCTAssertEqual(guardInstance.evaluate(stream: stream, settings: settings), .allowed)

        // Default settings do not restrict P2P.
        XCTAssertEqual(
            guardInstance.evaluate(stream: stream, settings: AppSettings()),
            .allowed
        )
    }

    func testWiFiOnlyBlocksCellularTorrentsAndAllowsWiFi() {
        let box = SnapshotBox(
            P2PNetworkSnapshot(isConnected: true, isCellular: true, isWiFi: false)
        )
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let settings = AppSettings(wifiOnlyP2P: true)
        let stream = makeTorrentStream()

        XCTAssertEqual(guardInstance.evaluate(stream: stream, settings: settings), .blocked(.wifiRequired))

        box.snapshot = P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true)
        XCTAssertEqual(guardInstance.evaluate(stream: stream, settings: settings), .allowed)
    }

    func testVPNRequirementTakesPrecedenceOverWiFiRequirement() {
        let box = SnapshotBox(
            P2PNetworkSnapshot(isConnected: true, isCellular: true, isWiFi: false, isVPNActive: false)
        )
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let settings = AppSettings(vpnOnlyP2P: true, wifiOnlyP2P: true)

        XCTAssertEqual(
            guardInstance.evaluate(stream: makeTorrentStream(), settings: settings),
            .blocked(.vpnRequired)
        )
    }
}
