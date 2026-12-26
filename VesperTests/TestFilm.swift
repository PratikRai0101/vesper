import AVFoundation
import XCTest

/// Writes a small film with sound. Its picture can only be entered every ten
/// seconds, like many real films.
enum TestFilm {
    static let keyFrameInterval = 10.0

    static func make(seconds: Int, bitRate: Int = 400_000, in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent("film.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let size = CGSize(width: 320, height: 180)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoMaxKeyFrameIntervalKey: Int(keyFrameInterval) * 24,
                AVVideoMaxKeyFrameIntervalDurationKey: keyFrameInterval,
                AVVideoAverageBitRateKey: bitRate,
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        writer.add(video)
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        async let picture: Void = feed(video, on: "picture") { step in
            guard step < seconds * 24 else { return false }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            paint(buffer!, step: step)
            return adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(step), timescale: 24))
        }
        async let sound: Void = feed(audio, on: "sound") { step in
            guard step < seconds * 10 else { return false }
            return audio.append(tone(step: step))
        }
        _ = await (picture, sound)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    private static func feed(_ input: AVAssetWriterInput, on name: String,
                             _ next: @escaping (Int) -> Bool) async {
        await withCheckedContinuation { continuation in
            var step = 0
            var isDone = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "TestFilm.\(name)")) {
                while !isDone, input.isReadyForMoreMediaData {
                    if next(step) {
                        step += 1
                    } else {
                        isDone = true
                        input.markAsFinished()
                        continuation.resume()
                    }
                }
            }
        }
    }

    private static func paint(_ buffer: CVPixelBuffer, step: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self)
        let count = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer) / 4
        var value = UInt32(truncatingIfNeeded: step &* 2_654_435_761) | 1
        for index in 0 ..< count {
            if index % 64 == 0 { value ^= value << 13; value ^= value >> 17; value ^= value << 5 }
            bytes[index] = value | 0xFF00_0000
        }
    }

    private static func tone(step: Int) -> CMSampleBuffer {
        let count = 4_410
        let samples = (0 ..< count).map { Int16(8_000 * sin(Double(step * count + $0) * 2 * .pi * 440 / 44_100)) }
        var format: CMAudioFormatDescription?
        var description = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
        _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2) }
        var result: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(step * count), timescale: 44_100),
            packetDescriptions: nil, sampleBufferOut: &result)
        return result!
    }
}
