import XCTest
@testable import TokenMeterCore

final class WatchSummaryTests: XCTestCase {
    func testFramesMatchFullSummaryForEveryRange() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let prices = PricingTable(prices: [.init(pattern: "known", input: 2, output: 5, cacheRead: 1)])
        var buckets: [UsageBucket] = []
        for i in 0..<12 {
            let counts = TokenCounts(input: Int64(12 - i), output: 5, cacheRead: Int64(10 * i))
            for days in [-65, -31, -8, -1, 0, 1] {
                let date = now.addingTimeInterval(Double(days) * 86400)
                buckets.append(UsageBucket(day: DayKey.key(for: date), hour: i, tool: "t\(i)",
                                           model: i == 0 ? "missing" : "known", project: "p\(i)",
                                           counts: counts, requests: 2))
            }
        }
        for range in RangeKind.allCases {
            let full = try XCTUnwrap(Aggregator.summarizeAll(buckets: buckets, ranges: [range], pricing: prices,
                                                             statuses: [], now: now, series: false)[range])
            let frame = Aggregator.summarizeWatch(buckets: buckets, range: range, pricing: prices, now: now)
            XCTAssertEqual(frame.counts, full.counts)
            XCTAssertEqual(frame.cost, full.cost)
            XCTAssertEqual(frame.cacheHitRate, full.cacheHitRate)
            XCTAssertEqual(frame.tools.map(\.tool), full.tools.map(\.tool))
            XCTAssertEqual(frame.tools.map(\.counts), full.tools.map(\.counts))
            XCTAssertEqual(frame.tools.map(\.cost), full.tools.map(\.cost))
        }
        let empty = Aggregator.summarizeWatch(buckets: [], range: .all, pricing: prices)
        XCTAssertTrue(empty.tools.isEmpty)
        XCTAssertEqual(empty.cacheHitRate, 0)
    }
}
