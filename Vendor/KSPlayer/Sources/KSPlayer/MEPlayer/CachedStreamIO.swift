//
//  CachedStreamIO.swift
//  KSPlayer
//
//  Vesper: reads an online video through a StreamBlockCache.
//

import Foundation
import Libavformat

/// Sits between the demuxer and FFmpeg's own HTTP protocol. Bytes that were
/// fetched before come from the cache; everything else is fetched and kept.
/// Used on the demuxer's thread only.
final class CachedStreamIO {
    enum Opening {
        case opened(CachedStreamIO)
        /// A playlist or a server without sizes: FFmpeg must open it itself.
        case unsuitable
        case failed(Int32)
    }

    /// A short cached stretch is not worth leaving a running transfer for.
    private static let worthwhileBytes: Int64 = 2 * 1024 * 1024
    private static let bufferSize: Int32 = 64 * 1024

    private let url: String
    private let options: [String: Any]
    private var interrupt: AVIOInterruptCB
    private let cache: StreamBlockCache
    private var network: UnsafeMutablePointer<AVIOContext>?
    private var networkPosition: Int64 = 0
    private var position: Int64 = 0
    private var size: Int64 = 0
    private var isFollowingCache = false
    private(set) var context: UnsafeMutablePointer<AVIOContext>?

    static func open(url: URL, options: [String: Any], interrupt: AVIOInterruptCB, cache: StreamBlockCache) -> Opening {
        if ["m3u8", "m3u", "mpd"].contains(url.pathExtension.lowercased()) { return .unsuitable }
        let io = CachedStreamIO(url: url.absoluteString, options: options, interrupt: interrupt, cache: cache)
        let result = io.connect()
        guard result >= 0 else { return .failed(result) }
        guard io.isSuitable() else {
            io.close()
            return .unsuitable
        }
        cache.begin(totalSize: io.size)
        guard io.makeContext() else {
            io.close()
            return .unsuitable
        }
        return .opened(io)
    }

    private init(url: String, options: [String: Any], interrupt: AVIOInterruptCB, cache: StreamBlockCache) {
        self.url = url
        self.options = options
        self.interrupt = interrupt
        self.cache = cache
    }

    private func connect() -> Int32 {
        avio_closep(&network)
        var avOptions = options.avOptions
        defer { av_dict_free(&avOptions) }
        networkPosition = 0
        return avio_open2(&network, url, AVIO_FLAG_READ, &interrupt, &avOptions)
    }

    private func isSuitable() -> Bool {
        guard let network, network.pointee.seekable & AVIO_SEEKABLE_NORMAL != 0 else { return false }
        size = avio_size(network)
        guard size > 0 else { return false }
        // Playlists refer to other files by addresses relative to their own.
        var head = [UInt8](repeating: 0, count: 7)
        let count = avio_read(network, &head, Int32(head.count))
        guard count == Int32(head.count), avio_seek(network, 0, SEEK_SET) == 0 else { return false }
        let text = String(decoding: head, as: UTF8.self)
        return text != "#EXTM3U" && !text.hasPrefix("<?xml") && !text.hasPrefix("<MPD")
    }

    private func makeContext() -> Bool {
        guard let buffer = av_malloc(Int(Self.bufferSize)) else { return false }
        context = avio_alloc_context(buffer, Self.bufferSize, 0, Unmanaged.passUnretained(self).toOpaque(), { opaque, buffer, size in
            guard let opaque, let buffer else { return AVError.eof.code }
            return Unmanaged<CachedStreamIO>.fromOpaque(opaque).takeUnretainedValue().read(into: buffer, count: size)
        }, nil, { opaque, offset, whence in
            guard let opaque else { return -1 }
            return Unmanaged<CachedStreamIO>.fromOpaque(opaque).takeUnretainedValue().seek(to: offset, whence: whence)
        })
        if context == nil { av_free(buffer) }
        return context != nil
    }

    /// Only after the format context is closed.
    func close() {
        if let context {
            av_free(context.pointee.buffer)
            avio_context_free(&self.context)
        }
        avio_closep(&network)
    }

    private func seek(to offset: Int64, whence: Int32) -> Int64 {
        if whence & AVSEEK_SIZE != 0 { return size }
        switch whence & ~AVSEEK_FORCE {
        case SEEK_SET: position = offset
        case SEEK_CUR: position += offset
        case SEEK_END: position = size + offset
        default: return -1
        }
        isFollowingCache = false
        return position
    }

    private func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int32) -> Int32 {
        guard position < size else { return AVError.eof.code }
        let isTransferRunning = network != nil && networkPosition == position
        if isFollowingCache || !isTransferRunning
            || cache.available(from: position, limit: Self.worthwhileBytes) >= min(Self.worthwhileBytes, size - position)
        {
            let cached = cache.read(at: position, into: buffer, count: Int(count))
            if cached > 0 {
                isFollowingCache = true
                position += Int64(cached)
                return Int32(cached)
            }
        }
        isFollowingCache = false
        let wasUnused = !isTransferRunning && networkPosition >= 0
        var result = fetch(into: buffer, count: count)
        // A connection that sat unused may be gone. Try once more on a new one.
        if result < 0, wasUnused, result != AVError.exit.code {
            let opened = connect()
            result = opened < 0 ? opened : fetch(into: buffer, count: count)
        }
        if result > 0 {
            cache.write(at: position, from: buffer, count: Int(result))
            position += Int64(result)
            networkPosition = position
        } else {
            networkPosition = -1
        }
        return result
    }

    private func fetch(into buffer: UnsafeMutablePointer<UInt8>, count: Int32) -> Int32 {
        guard let network else { return AVError.eof.code }
        // Left over from a read that a newer jump cut short.
        network.pointee.error = 0
        network.pointee.eof_reached = 0
        if networkPosition != position {
            let sought = avio_seek(network, position, SEEK_SET)
            guard sought >= 0 else { return Int32(clamping: sought) }
        }
        let result = avio_read_partial(network, buffer, count)
        guard result == 0 || result == AVError.eof.code else { return result }
        // The film goes on, so this is a broken connection and not the end.
        let error = network.pointee.error
        return error < 0 && error != AVError.eof.code ? error : -EIO
    }
}
