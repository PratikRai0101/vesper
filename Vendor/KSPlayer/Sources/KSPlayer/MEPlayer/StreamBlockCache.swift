//
//  StreamBlockCache.swift
//  KSPlayer
//
//  Vesper: keeps the bytes of an online video that were already fetched.
//

import Foundation

/// Holds parts of one file on disk, so that jumping back or ahead into a part
/// that was already fetched does not need the network. When it is full, the
/// blocks that were not used for the longest time make room.
///
/// The file has no name in the file system: iOS frees the space when it is
/// closed, also after a crash.
public final class StreamBlockCache: @unchecked Sendable {
    public static let defaultBlockSize = 1024 * 1024

    private struct Block {
        var slot: Int
        /// The part of the block that is there.
        var filled: Range<Int>
        var lastUse: UInt64
    }

    private struct Mark {
        var position: Int64
        var first: TimeInterval
        var last: TimeInterval
    }

    public let url: URL
    private let blockSize: Int
    private let slotCount: Int
    private let lock = NSLock()
    private var descriptor: Int32
    private var totalSize: Int64?
    private var blocks = [Int64: Block]()
    /// Which times the packets of a block belong to.
    private var marks = [Int64: Mark]()
    private var useCount: UInt64 = 0

    public init?(url: URL, directory: URL, capacity: Int64, blockSize: Int = StreamBlockCache.defaultBlockSize) {
        let slotCount = Int(capacity / Int64(blockSize))
        guard slotCount > 1 else { return nil }
        let path = directory.appendingPathComponent("stream-\(UUID().uuidString)").path
        let descriptor = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return nil }
        unlink(path)
        self.url = url
        self.blockSize = blockSize
        self.slotCount = slotCount
        self.descriptor = descriptor
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        forgetEverything()
        if descriptor >= 0 {
            Darwin.close(descriptor)
            descriptor = -1
        }
    }

    /// Call before use. A file of another size is another file.
    func begin(totalSize size: Int64) {
        lock.lock()
        defer { lock.unlock() }
        if let totalSize, totalSize != size {
            forgetEverything()
        }
        totalSize = size
    }

    private func forgetEverything() {
        blocks.removeAll()
        marks.removeAll()
    }

    /// Copies what is there from `position` on, up to the end of its block.
    func read(at position: Int64, into buffer: UnsafeMutableRawPointer, count: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let index = position / Int64(blockSize)
        let offset = Int(position % Int64(blockSize))
        guard descriptor >= 0, var block = blocks[index], block.filled.contains(offset) else { return 0 }
        let wanted = min(count, block.filled.upperBound - offset)
        let done = pread(descriptor, buffer, wanted, off_t(block.slot * blockSize + offset))
        guard done > 0 else {
            blocks[index] = nil
            return 0
        }
        useCount &+= 1
        block.lastUse = useCount
        blocks[index] = block
        return done
    }

    func write(at position: Int64, from buffer: UnsafeRawPointer, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        var written = 0
        while descriptor >= 0, written < count {
            let at = position + Int64(written)
            let index = at / Int64(blockSize)
            let offset = Int(at % Int64(blockSize))
            let part = min(count - written, blockSize - offset)
            var block = blocks[index] ?? Block(slot: freeSlot(), filled: offset ..< offset, lastUse: 0)
            guard pwrite(descriptor, buffer + written, part, off_t(block.slot * blockSize + offset)) == part else {
                // The disk is full or broken: go on without this block.
                blocks[index] = nil
                return
            }
            let new = offset ..< offset + part
            if new.lowerBound <= block.filled.upperBound, block.filled.lowerBound <= new.upperBound {
                block.filled = min(new.lowerBound, block.filled.lowerBound) ..< max(new.upperBound, block.filled.upperBound)
            } else {
                block.filled = new
            }
            useCount &+= 1
            block.lastUse = useCount
            blocks[index] = block
            written += part
        }
    }

    private func freeSlot() -> Int {
        guard blocks.count >= slotCount else {
            // Failed writes can leave holes, so look for the first free one.
            if blocks.values.allSatisfy({ $0.slot < blocks.count }) { return blocks.count }
            let used = Set(blocks.values.map(\.slot))
            return (0 ..< slotCount).first { !used.contains($0) } ?? 0
        }
        let oldest = blocks.min { $0.value.lastUse < $1.value.lastUse }!
        blocks[oldest.key] = nil
        marks[oldest.key] = nil
        return oldest.value.slot
    }

    /// How many bytes are there without a gap from `position` on, counted up
    /// to `limit`.
    func available(from position: Int64, limit: Int64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        var end = position
        while end - position < limit {
            let offset = Int(end % Int64(blockSize))
            guard let block = blocks[end / Int64(blockSize)], block.filled.contains(offset) else { break }
            end += Int64(block.filled.upperBound - offset)
            if block.filled.upperBound < blockSize { break }
        }
        return min(limit, end - position)
    }

    /// Notes that the packet at `position` belongs to `time`.
    func mark(position: Int64, time: TimeInterval) {
        guard position >= 0, time.isFinite else { return }
        lock.lock()
        defer { lock.unlock() }
        let index = position / Int64(blockSize)
        let filled = blocks[index]?.filled
        if var mark = marks[index], filled?.contains(Int(mark.position % Int64(blockSize))) == true {
            mark.first = min(mark.first, time)
            mark.last = max(mark.last, time)
            marks[index] = mark
        } else {
            marks[index] = Mark(position: position, first: time, last: time)
        }
    }

    /// The parts of the video that are there, in seconds.
    public var cachedTimes: [ClosedRange<TimeInterval>] {
        lock.lock()
        defer { lock.unlock() }
        var result = [ClosedRange<TimeInterval>]()
        var previous: Int64?
        for index in marks.keys.sorted() {
            guard let mark = marks[index], let block = blocks[index],
                  block.filled.contains(Int(mark.position % Int64(blockSize))) else { continue }
            if let last = result.last, let previous, isWithoutGap(from: previous, to: index) {
                result[result.count - 1] = min(last.lowerBound, mark.first) ... max(last.upperBound, mark.last)
            } else {
                result.append(mark.first ... mark.last)
            }
            previous = index
        }
        return result
    }

    private func isWithoutGap(from first: Int64, to last: Int64) -> Bool {
        guard blocks[first]?.filled.upperBound == blockSize, blocks[last]?.filled.lowerBound == 0 else { return false }
        guard last - first > 1 else { return true }
        return (first + 1 ..< last).allSatisfy { blocks[$0]?.filled == 0 ..< blockSize }
    }
}
