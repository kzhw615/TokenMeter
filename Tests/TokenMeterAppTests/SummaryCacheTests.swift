#if os(macOS)
import XCTest
@testable import TokenMeterCore
@testable import TokenMeterApp

final class SummaryCacheTests: XCTestCase {
    private let pricing = PricingTable(prices: [.init(pattern: "test", input: 2, output: 4, cacheRead: 0.5)])

    private func isolatedFile() throws -> URL {
        guard let raw = ProcessInfo.processInfo.environment["TM_TEST_HOME"] else {
            throw XCTSkip("Use Scripts/test_isolated.py for disk snapshots")
        }
        let home = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
        guard home.lastPathComponent.hasPrefix("tokenmeter-tests-"),
              home.path == URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path,
              ScanCache.cacheDir.resolvingSymlinksInPath().path.hasPrefix(home.path + "/") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.createDirectory(at: ScanCache.cacheDir, withIntermediateDirectories: true)
        return ScanCache.cacheDir.appendingPathComponent("summary-v1-\(L10n.isEnglish ? "en" : "zh").json")
    }

    private func summaries(at date: Date) -> [RangeKind: Summary] {
        let buckets = [
            UsageBucket(day: "2026-10-01", hour: 4, tool: "Codex", model: "test", project: "A",
                        counts: .init(input: 19, cacheRead: 7), requests: 2),
            UsageBucket(day: "2026-12-31", hour: 8, tool: "WorkBuddy", model: "test", project: "B",
                        counts: .init(input: 20, output: 3), requests: 1, projectInferred: true),
            UsageBucket(day: "2027-01-01", hour: 0, tool: "Codex", model: "test",
                        counts: .init(input: 31), requests: 1, unassigned: .home)
        ]
        let status = SourceStatus(id: "codex", name: "Codex", enabled: true, files: 2)
        return Aggregator.summarizeAll(buckets: buckets, pricing: pricing, statuses: [status], now: date)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    func testSharedHistoryRoundTripAndMidnight() throws {
        let file = try isolatedFile()
        defer { SummaryCache.clear() }
        let midnight = try XCTUnwrap(DayKey.date(for: "2027-01-01"))
        let before = midnight.addingTimeInterval(-1)
        let first = summaries(at: before)
        SummaryCache.save(first, at: before, pricing: pricing)
        SummaryCache.queue.sync {}
        XCTAssertEqual(SummaryCache.load(now: before, pricing: pricing)?.summaries[.all]?.counts.total, 49)
        XCTAssertNil(SummaryCache.load(now: midnight, pricing: pricing))
        let next = summaries(at: midnight)
        SummaryCache.save(next, at: midnight, pricing: pricing)
        // 排队的部分结果、跨轮混合的历史和读取失败都不能覆盖最后一份完整快照。
        var mixed = next
        mixed[.yesterday] = first[.yesterday]
        SummaryCache.save(mixed, at: midnight, pricing: pricing)
        var failed = next
        failed[.today]?.sourceStatuses[0].failedFiles = 1
        SummaryCache.save(failed, at: midnight, pricing: pricing)
        SummaryCache.save([.all: next[.all]!], at: midnight, pricing: pricing)
        SummaryCache.queue.sync {}
        let disk = try XCTUnwrap(SummaryCache.load(now: midnight, pricing: pricing))
        XCTAssertEqual(disk.summaries[.today]?.counts.total, 31)
        XCTAssertEqual(disk.summaries[.yesterday]?.counts.total, 23)
        XCTAssertEqual(disk.summaries[.all]?.counts.total, 80)
        for range in RangeKind.allCases {
            XCTAssertEqual(try encoded(disk.summaries[range]), try encoded(next[range]), range.rawValue)
        }
        let raw = try Data(contentsOf: file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 4)
        let map = try XCTUnwrap(json["summaries"] as? [String: [String: Any]])
        for key in ["calendarDays", "calendarByModel", "calendarByTool", "trendDays", "trendByModel", "trendByTool", "habitGrid"] {
            XCTAssertEqual(map.filter { $0.value[key] != nil }.map(\.key), ["all"], key)
        }
        var broken = map
        broken["all"]?.removeValue(forKey: "calendarByTool")
        var payload = json
        payload["summaries"] = broken
        try JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
        XCTAssertNil(SummaryCache.load(now: midnight, pricing: pricing))
    }

    func testLegacySnapshotAndInvalidation() throws {
        let file = try isolatedFile()
        defer { SummaryCache.clear() }
        struct Legacy: Encodable {
            var version = 3
            let savedAt: Date
            var timeZone = TimeZone.current.identifier
            let prices: [ModelPrice]
            var summaries: [String: Summary]
        }
        let date = try XCTUnwrap(DayKey.date(for: "2027-01-01"))
        let all = summaries(at: date)
        var v3 = Legacy(savedAt: date, prices: pricing.prices,
                        summaries: Dictionary(uniqueKeysWithValues: all.map { ($0.key.rawValue, $0.value) }))
        try encoded(v3).write(to: file)
        let disk = try XCTUnwrap(SummaryCache.load(now: date, pricing: pricing))
        for range in RangeKind.allCases {
            XCTAssertEqual(try encoded(disk.summaries[range]), try encoded(all[range]), range.rawValue)
        }
        XCTAssertNil(SummaryCache.load(now: date.addingTimeInterval(-1), pricing: pricing))
        XCTAssertNil(SummaryCache.load(now: date, pricing: PricingTable(prices: [])))
        v3.timeZone = "wrong-zone"
        try encoded(v3).write(to: file)
        XCTAssertNil(SummaryCache.load(now: date, pricing: pricing))
        v3.timeZone = TimeZone.current.identifier
        v3.version = 2
        try encoded(v3).write(to: file)
        XCTAssertNil(SummaryCache.load(now: date, pricing: pricing))
        v3.version = 3
        v3.summaries["today"]?.calendarDays = nil
        try encoded(v3).write(to: file)
        XCTAssertNil(SummaryCache.load(now: date, pricing: pricing))
    }
}
#endif
