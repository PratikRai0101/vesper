import CoreMedia
import Libavcodec
import XCTest
@testable import KSPlayer

final class PlayerItemTrackTests: XCTestCase {
    private final class Decoder: DecodeProtocol {
        private let lock = NSLock()
        private var positions: [Int64] = []
        var decoded: [Int64] { lock.withLock { positions } }

        func decode() {}
        func doFlushCodec() {}
        func shutdown() {}
        func decodeFrame(from packet: Packet, completionHandler _: @escaping (Result<MEFrame, Error>) -> Void) {
            lock.withLock { positions.append(packet.position) }
        }
    }

    /// The first packet after a jump is the key frame. It was dropped whenever
    /// the decoding thread was already waiting for it. An iPad's hardware
    /// decoder then shows nothing until the next key frame.
    func testTheFirstPacketAfterAJumpIsDecoded() throws {
        var parameters = AVCodecParameters()
        parameters.codec_type = AVMEDIA_TYPE_VIDEO
        parameters.codec_id = AV_CODEC_ID_H264
        let asset = try XCTUnwrap(FFmpegAssetTrack(codecpar: parameters))
        let track = AsyncPlayerItemTrack<VideoVTBFrame>(mediaType: .video, frameCapacity: 8, options: KSOptions())
        let decoder = Decoder()
        track.decoderMap[asset.trackID] = decoder
        track.decode()
        defer { track.shutdown() }

        for jump in Int64(1) ... 50 {
            track.seek(time: 10)
            // Sometimes the thread waits already, sometimes it does not yet.
            if jump % 2 == 0 { usleep(3000) }
            track.seek(time: 10)
            if jump % 3 != 0 { usleep(3000) }
            for number in Int64(0) ..< 3 {
                let packet = Packet()
                packet.assetTrack = asset
                packet.position = jump * 10 + number
                track.putPacket(packet: packet)
            }
            usleep(3000)
        }
        usleep(50000)
        XCTAssertEqual(decoder.decoded, (Int64(1) ... 50).flatMap { [$0 * 10, $0 * 10 + 1, $0 * 10 + 2] })
    }
}
