import XCTest
@testable import TokenMeterCore

final class ScanCacheStorageTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private var delta: URL { url.appendingPathExtension("changes") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("scan-v1.json")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func entry(_ n: Int64) -> ScanCache.Entry {
        .init(size: n, mtime: Double(n), buckets: [], offset: n, lastModel: "m", parserRevision: 1,
              threadID: "thread", project: "scope", tailDigest: UInt64.max)
    }

    func testDayKeyUsesRequestedTimeZoneAndRejectsBucketsFromAnotherZone() throws {
        var east = Calendar(identifier: .gregorian)
        east.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        var west = Calendar(identifier: .gregorian)
        west.timeZone = TimeZone(secondsFromGMT: -8 * 3600)!
        let utc = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-15T17:00:00Z"))
        XCTAssertEqual(DayKey.key(for: utc, calendar: east), "2026-11-16")
        XCTAssertEqual(DayKey.key(for: utc, calendar: west), "2026-11-15")
        XCTAssertEqual(DayKey.date(from: "2026-11-16", calendar: east), east.startOfDay(for: utc))
        XCTAssertEqual(DayKey.date(from: "2026-11-15", calendar: west), west.startOfDay(for: utc))
        XCTAssertEqual(DayKey.date(for: DayKey.key(for: utc)), Calendar.current.startOfDay(for: utc))
        var cache = ScanCache()
        cache.put(entry(1), for: "local")
        cache.timeZone = "other-zone"
        try JSONEncoder().encode(cache).write(to: url)
        XCTAssertTrue(ScanCache.load(at: url).entries.isEmpty)
        var fresh = ScanCache.load(at: url)
        fresh.put(entry(2), for: "fresh")
        try fresh.save(at: url)
        XCTAssertEqual(Set(ScanCache.load(at: url).entries.keys), ["fresh"])
    }

    func testOldSchemaUnchangedHitsAndCompaction() throws {
        let old = #"{"version":9,"entries":{"a":{"size":10,"mtime":1,"offset":3,"buckets":[]}},"threadModels":{"thread":"old"}}"#
        try Data(old.utf8).write(to: url)
        var cache = ScanCache.load(at: url)
        XCTAssertEqual(cache.entries["a"]?.offset, 3)
        XCTAssertNil(cache.entries["a"]?.parserRevision)
        let base = CacheDiskState.Stamp(url)
        try cache.save(at: url)
        XCTAssertEqual(base, CacheDiskState.Stamp(url))
        XCTAssertNil(CacheDiskState.Stamp(delta))
        cache.put(entry(20), for: "b")
        cache.threadModels = ["thread": "new", "child": "test"]
        try cache.save(at: url)
        XCTAssertFalse(cache.dirty)
        XCTAssertEqual(base, CacheDiskState.Stamp(url))
        XCTAssertNotNil(CacheDiskState.Stamp(delta))
        let same = ScanCache.load(at: url, reusing: cache)
        XCTAssertEqual(same.snapshotID, cache.snapshotID)
        var disk = ScanCache.load(at: url)
        XCTAssertEqual(disk.threadModels, cache.threadModels)
        XCTAssertEqual(disk.entries["b"]?.tailDigest, UInt64.max)
        XCTAssertEqual(disk.entries["b"]?.project, "scope")
        disk.dropEntry(path: "a")
        disk.threadModels?.removeValue(forKey: "thread")
        try disk.save(at: url)
        let removed = ScanCache.load(at: url, reusing: cache)
        XCTAssertNotEqual(removed.snapshotID, cache.snapshotID)
        XCTAssertNil(removed.entries["a"])
        XCTAssertNil(removed.threadModels?["thread"])
        XCTAssertEqual(removed.threadModels?["child"], "test")
        disk.put(entry(30), for: "c")
        try disk.save(at: url, compactAfter: 0)
        XCTAssertNotEqual(base, CacheDiskState.Stamp(url))
        XCTAssertNil(CacheDiskState.Stamp(delta))
        XCTAssertEqual(Set(ScanCache.load(at: url).entries.keys), ["b", "c"])
    }

    func testIndependentWritersMergeWithoutOverwritingFresherEntries() throws {
        var first = ScanCache()
        first.put(entry(1), for: "a")
        try first.save(at: url)
        var second = ScanCache.load(at: url)
        first.put(entry(40), for: "a")
        first.put(entry(20), for: "b")
        first.threadModels = ["thread": "fresh"]
        try first.save(at: url)
        second.put(entry(15), for: "a")
        second.put(entry(30), for: "c")
        second.threadModels = ["thread": "stale", "child": "new"]
        second.sessionPaths = ["a", "c"]
        try second.save(at: url)
        let final = ScanCache.load(at: url)
        XCTAssertEqual(second.sessionPaths, ["a", "c"])
        XCTAssertEqual(final.entries["a"]?.size, 40)
        XCTAssertEqual(final.entries["b"]?.size, 20)
        XCTAssertEqual(final.entries["c"]?.size, 30)
        XCTAssertEqual(final.threadModels, ["thread": "fresh", "child": "new"])
    }

    func testCorruptedOrUnrelatedDeltaDoesNotReplaceBase() throws {
        var cache = ScanCache()
        cache.put(entry(1), for: "base")
        try cache.save(at: url)
        cache.put(entry(2), for: "extra")
        try cache.save(at: url)
        let patch = try Data(contentsOf: delta)
        try Data("broken".utf8).write(to: delta, options: .atomic)
        XCTAssertEqual(Set(ScanCache.load(at: url, reusing: cache).entries.keys), ["base"])
        try patch.write(to: delta)
        var replacement = ScanCache()
        replacement.put(entry(3), for: "replacement")
        try JSONEncoder().encode(replacement).write(to: url, options: .atomic)
        XCTAssertEqual(Set(ScanCache.load(at: url, reusing: cache).entries.keys), ["replacement"])
    }

    func testStaleWriterCannotUndoInheritanceOrRestorePrunedFile() throws {
        let path = directory.appendingPathComponent("gone.jsonl")
        try Data().write(to: path)
        var base = ScanCache()
        base.put(entry(1), for: path.path)
        try base.save(at: url)
        var first = ScanCache.load(at: url)
        var late = ScanCache.load(at: url)
        XCTAssertEqual(first.revision, late.revision)
        var unknown = entry(5)
        unknown.lastModel = "unknown"
        late.put(unknown, for: "child")
        late.put(entry(10), for: path.path)
        try FileManager.default.removeItem(at: path)
        first.dropEntry(path: path.path)
        first.put(entry(5), for: "child")
        try first.save(at: url)
        try late.save(at: url)
        let final = ScanCache.load(at: url)
        XCTAssertNil(final.entries[path.path])
        XCTAssertEqual(final.entries["child"]?.lastModel, "m")
    }

    func testFailedSaveKeepsChangesForRetry() throws {
        var cache = ScanCache()
        cache.put(entry(1), for: "one")
        let occupied = directory.appendingPathComponent("file")
        try Data().write(to: occupied)
        XCTAssertThrowsError(try cache.save(at: occupied.appendingPathComponent("bad.json")))
        XCTAssertTrue(cache.dirty)
        try cache.save(at: url)
        XCTAssertEqual(ScanCache.load(at: url).entries["one"]?.size, 1)
    }
}
