import XCTest
@testable import TokenMeterCore

final class TextSummaryTests: XCTestCase {
    func testTextKeepsTotalsRankingsAndDaysWithoutChartData() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let prices = PricingTable(prices: [.init(pattern: "priced", input: 1, output: 3)])
        let day = DayKey.key(for: now)
        let buckets = [
            UsageBucket(day: day, hour: 18, tool: "A", model: "priced", project: "P",
                        counts: TokenCounts(input: 30, cacheRead: 60), requests: 2),
            UsageBucket(day: day, hour: 1, tool: "B", model: "missing", project: "-",
                        counts: TokenCounts(input: 55), requests: 1, unassigned: .unknown)
        ]
        for range in RangeKind.allCases {
            let full = try XCTUnwrap(Aggregator.summarizeAll(buckets: buckets, ranges: [range], pricing: prices,
                                                             statuses: [], now: now, series: false)[range])
            let text = Aggregator.summarizeText(buckets: buckets, range: range, pricing: prices, statuses: [], now: now)
            XCTAssertEqual(text.counts, full.counts)
            XCTAssertEqual(text.cost, full.cost)
            XCTAssertEqual(text.requests, full.requests)
            XCTAssertEqual(text.cacheHitRate, full.cacheHitRate)
            XCTAssertEqual(text.tools.map(\.tool), full.tools.map(\.tool))
            XCTAssertEqual(text.models.map(\.model), full.models.map(\.model))
            XCTAssertEqual(text.projects.map(\.project), full.projects.map(\.project))
            XCTAssertEqual(text.nonProject?.map(\.reason), full.nonProject?.map(\.reason))
            XCTAssertEqual(text.unpricedModels, full.unpricedModels)
            XCTAssertEqual(text.days.map(\.counts), full.days.map(\.counts))
            XCTAssertEqual(full.hours.count, 24)
            XCTAssertTrue(text.hours.isEmpty)
            XCTAssertTrue(text.projectModels?.isEmpty ?? true)
            XCTAssertTrue(text.toolModels?.isEmpty ?? true)
        }
    }
}
