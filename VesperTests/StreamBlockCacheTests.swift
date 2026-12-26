import XCTest
@testable import KSPlayer
@testable import Vesper

final class StreamBlockCacheTests: XCTestCase {
    private let url = URL(string: "https://example.com/film.mkv")!

    private func makeCache(blocks: Int = 8) throws -> StreamBlockCache {
        let cache = try XCTUnwrap(StreamBlockCache(url: url, directory: FileManager.default.temporaryDirectory,
                                                   capacity: Int64(blocks * 16), blockSize: 16))
        cache.begin(totalSize: 10_000)
        return cache
    }

    private func write(_ cache: StreamBlockCache, _ range: Range<Int>) {
        let bytes = range.map { UInt8(truncatingIfNeeded: $0 &* 31) }
        cache.write(at: Int64(range.lowerBound), from: bytes, count: bytes.count)
    }

    private func read(_ cache: StreamBlockCache, at position: Int, count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let done = cache.read(at: Int64(position), into: &bytes, count: count)
        return Array(bytes.prefix(done))
    }

    func testReadsBackWhatWasWrittenAcrossBlocks() throws {
        let cache = try makeCache()
        write(cache, 5 ..< 50)
        XCTAssertEqual(read(cache, at: 5, count: 100), (5 ..< 16).map { UInt8(truncatingIfNeeded: $0 * 31) })
        XCTAssertEqual(read(cache, at: 40, count: 4), (40 ..< 44).map { UInt8(truncatingIfNeeded: $0 * 31) })
        XCTAssertEqual(read(cache, at: 4, count: 4), [])
        XCTAssertEqual(read(cache, at: 50, count: 4), [])
        XCTAssertEqual(cache.available(from: 5, limit: 1_000), 45)
        XCTAssertEqual(cache.available(from: 5, limit: 20), 20)
    }

    func testMakesRoomByDroppingWhatWasNotUsedLongest() throws {
        let cache = try makeCache(blocks: 3)
        write(cache, 0 ..< 48)
        XCTAssertFalse(read(cache, at: 0, count: 1).isEmpty)
        write(cache, 48 ..< 64)
        XCTAssertFalse(read(cache, at: 0, count: 1).isEmpty)
        XCTAssertTrue(read(cache, at: 16, count: 1).isEmpty)
        XCTAssertEqual(read(cache, at: 48, count: 16), (48 ..< 64).map { UInt8(truncatingIfNeeded: $0 * 31) })
    }

    func testShowsTheTimesOfEveryFetchedPart() throws {
        let cache = try makeCache()
        write(cache, 0 ..< 40)
        write(cache, 80 ..< 96)
        // The index at the end of a file belongs to no time.
        write(cache, 200 ..< 208)
        cache.mark(position: 4, time: 0)
        cache.mark(position: 20, time: 6)
        cache.mark(position: 34, time: 9)
        cache.mark(position: 82, time: 40)
        cache.mark(position: 90, time: 44)
        XCTAssertEqual(cache.cachedTimes, [0 ... 9, 40 ... 44])
        write(cache, 40 ..< 80)
        XCTAssertEqual(cache.cachedTimes, [0 ... 44])
    }

    func testAnotherFileAtTheSameAddressStartsEmpty() throws {
        let cache = try makeCache()
        write(cache, 0 ..< 40)
        cache.begin(totalSize: 10_000)
        XCTAssertEqual(cache.available(from: 0, limit: 100), 40)
        cache.begin(totalSize: 9_999)
        XCTAssertEqual(cache.available(from: 0, limit: 100), 0)
    }

    func testClosedCacheHoldsNothing() throws {
        let cache = try makeCache()
        write(cache, 0 ..< 40)
        cache.close()
        write(cache, 0 ..< 40)
        XCTAssertTrue(read(cache, at: 0, count: 4).isEmpty)
    }

    func testBudgetLeavesMostOfTheFreeSpaceAlone() {
        let gigabyte: Int64 = 1024 * 1024 * 1024
        XCTAssertEqual(StreamCacheBudget.capacity(freeBytes: 100 * gigabyte), 8 * gigabyte)
        XCTAssertEqual(StreamCacheBudget.capacity(freeBytes: 4 * gigabyte), gigabyte)
        XCTAssertNil(StreamCacheBudget.capacity(freeBytes: gigabyte / 2))
    }

    // MARK: - Where a jump starts

    func testStartsAtTheWantedTimeWhenTheDataIsQuick() {
        var start = SeekStart(target: 37, position: 5)
        XCTAssertNil(start.decide(isVideo: false, isKeyFrame: true, time: 30, now: 0))
        XCTAssertNil(start.decide(isVideo: true, isKeyFrame: true, time: 30, now: 0))
        XCTAssertNil(start.decide(isVideo: true, isKeyFrame: false, time: 36.9, now: 0.1))
        XCTAssertEqual(start.decide(isVideo: true, isKeyFrame: false, time: 37.01, now: 0.2), 37)
    }

    func testStartsAtTheKeyFrameWhenTheDataIsSlow() {
        var start = SeekStart(target: 37, position: 5)
        XCTAssertNil(start.decide(isVideo: true, isKeyFrame: true, time: 30, now: 10))
        XCTAssertEqual(start.decide(isVideo: false, isKeyFrame: true, time: 31, now: 10.5), 30)
    }

    func testASlowJumpAheadNeverGoesBack() {
        var start = SeekStart(target: 37, position: 32)
        XCTAssertNil(start.decide(isVideo: true, isKeyFrame: true, time: 30, now: 0))
        XCTAssertNil(start.decide(isVideo: true, isKeyFrame: false, time: 34, now: 5))
        XCTAssertEqual(start.decide(isVideo: true, isKeyFrame: false, time: 37.02, now: 9), 37)
    }

    func testStartsAtTheFirstKeyFrameWhenItIsLater() {
        var start = SeekStart(target: 3, position: 9)
        XCTAssertEqual(start.decide(isVideo: true, isKeyFrame: true, time: 3.5, now: 0), 3.5)
    }
}
