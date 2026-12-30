import XCTest
@testable import TokenMeterCore

final class SessionPathTests: XCTestCase {
    func testBatchPreservesAllPathsAndProjectSpecificSessions() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let today = DayKey.key(for: now)
        var cache = ScanCache()
        func bucket(_ tool: String, _ day: String, _ project: String) -> UsageBucket {
            UsageBucket(day: day, tool: tool, model: "model", project: project, counts: TokenCounts(input: 1), requests: 1)
        }
        func add(_ path: String, _ buckets: [UsageBucket], thread: String? = nil) {
            cache.sessionPaths.append(path)
            cache.entries[path] = .init(size: 1, mtime: 1, buckets: buckets, threadID: thread)
        }
        add("older", [bucket("Codex", "2000-01-01", "A")], thread: "shared")
        add("current", [bucket("Codex", today, "B")], thread: "shared")
        add("bot", [bucket("OpenMausBot", today, "X"), bucket("OpenMausBot", today, "Y"),
                    bucket("OpenMausBot", today, "X")])
        add("/logs/thread/trace", [bucket("Antigravity", today, "C")])

        let index = SessionIndex(cache: cache)
        let rows = SessionRanking(index: index, buckets: cache.entries.values.flatMap(\.buckets),
                                  pricing: PricingTable(prices: []), range: .today, now: now).sessions
        XCTAssertEqual(rows.count, 4)
        let paths = index.localPaths(for: rows + rows)
        for row in rows {
            XCTAssertEqual(paths[row], index.localPaths(forShortID: row.id, tool: row.tool))
            switch row.tool {
            case "Codex": XCTAssertEqual(paths[row], ["older", "current"])
            case "OpenMausBot": XCTAssertEqual(paths[row], ["bot"])
            case "Antigravity": XCTAssertEqual(paths[row], ["/logs/thread/trace"])
            default: XCTFail(row.tool)
            }
        }
        XCTAssertTrue(index.localPaths(for: [])[try XCTUnwrap(rows.first)].isEmpty)
        let data = try JSONEncoder().encode(rows)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("older"))
    }
}
