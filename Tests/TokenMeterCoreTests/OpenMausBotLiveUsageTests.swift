#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class OpenMausBotLiveUsageTests: XCTestCase {
    private let fm = FileManager.default

    private func iso(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)!
    }

    private func event(_ fields: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: fields, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    private func writeEvents(_ lines: [[String: Any]], to url: URL, mtime: Date) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = lines.map(event).joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
    }

    private func turnStarted(_ thread: String, _ turn: String, _ at: String) -> [String: Any] {
        ["eventId": "e-\(turn)-start", "provider": "claudeAgent", "threadId": thread,
         "turnId": turn, "createdAt": at, "type": "turn.started"]
    }

    private func sessionStarted(_ thread: String, _ turn: String, _ at: String, model: String) -> [String: Any] {
        ["eventId": "e-\(turn)-session", "provider": "claudeAgent", "threadId": thread,
         "turnId": turn, "createdAt": at, "type": "session.started", "model": model]
    }

    private func tokenEvent(_ thread: String, _ turn: String, _ at: String, itemId: String?,
                            input: Int64, output: Int64, cached: Int64, context: Int64? = nil) -> [String: Any] {
        var o: [String: Any] = ["eventId": "e-\(turn)-tok", "provider": "claudeAgent",
                                "threadId": thread, "turnId": turn, "createdAt": at,
                                "type": "thread.token-usage.updated",
                                "input": input, "output": output, "cachedInput": cached]
        if let itemId { o["itemId"] = itemId }
        if let context { o["contextTokens"] = context }
        return o
    }

    func testInFlightClaudeTurnSumsPerCallContextTokens() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let now = iso("2026-12-31T13:20:00.000Z")
        let start = iso("2026-12-31T12:45:34.962Z")
        let url = dir.appendingPathComponent("thread-1.ndjson")
        try writeEvents([
            turnStarted("thread-1", "turn-1", "2026-12-31T12:45:34.962Z"),
            sessionStarted("thread-1", "turn-1", "2026-12-31T12:45:35.631Z",
                           model: "opencode-go/deepseek-v4.1-flash[1m]"),
            tokenEvent("thread-1", "turn-1", "2026-12-31T12:46:00.000Z", itemId: "msg_1",
                       input: 0, output: 0, cached: 0, context: 0),
            tokenEvent("thread-1", "turn-1", "2026-12-31T12:46:00.001Z", itemId: "msg_1",
                       input: 3, output: 102, cached: 0, context: 147369),
            tokenEvent("thread-1", "turn-1", "2026-12-31T12:46:13.241Z", itemId: "msg_2",
                       input: 147369, output: 359, cached: 147366, context: 154222),
            tokenEvent("thread-1", "turn-1", "2026-12-31T12:46:14.330Z", itemId: "msg_3",
                       input: 154222, output: 7, cached: 154219, context: 156178),
        ], to: url, mtime: now)

        let turns = OpenMausBotSource.liveTurns(
            eventsDirectory: dir.path,
            threadProjects: ["thread-1": "公众号"],
            now: now, freshness: 900)
        XCTAssertEqual(turns.count, 1)
        let turn = try XCTUnwrap(turns.first)
        XCTAssertEqual(turn.threadId, "thread-1")
        XCTAssertEqual(turn.turnId, "turn-1")
        XCTAssertEqual(turn.eventPath, url.path)
        XCTAssertEqual(turn.bucket.tool, "OpenMausBot")
        XCTAssertEqual(turn.bucket.project, "公众号")
        XCTAssertEqual(turn.bucket.model, "deepseek-v4.1-flash")
        XCTAssertEqual(turn.bucket.provider, "opencode-go")
        XCTAssertEqual(turn.bucket.counts, TokenCounts(input: 156184, output: 468,
                                                       cacheRead: 301585, cacheWrite: 0))
        XCTAssertEqual(turn.bucket.requests, 1)
        XCTAssertEqual(turn.bucket.day, DayKey.key(for: start))
        XCTAssertEqual(turn.bucket.hour, Calendar.current.component(.hour, from: start))
        XCTAssertEqual(turn.bucket.longContext, 457_769 > PricingTable.openAILongContextThreshold)

        // 回合结束后以 usage 文件为准，事件流不再重复计入
        try writeEvents([
            turnStarted("thread-1", "turn-1", "2026-12-31T12:45:34.962Z"),
            sessionStarted("thread-1", "turn-1", "2026-12-31T12:45:35.631Z",
                           model: "opencode-go/deepseek-v4.1-flash[1m]"),
            tokenEvent("thread-1", "turn-1", "2026-12-31T12:46:14.330Z", itemId: "msg_3",
                       input: 154222, output: 7, cached: 154219, context: 156178),
            ["eventId": "e-end", "threadId": "thread-1", "turnId": "turn-1",
             "createdAt": "2026-12-31T12:50:00.000Z", "type": "turn.completed"],
        ], to: url, mtime: now)
        XCTAssertTrue(OpenMausBotSource.liveTurns(
            eventsDirectory: dir.path, threadProjects: ["thread-1": "公众号"],
            now: now, freshness: 900).isEmpty)
    }

    func testAggregateEventsUseLatestCumulativeValue() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let now = iso("2026-12-31T13:20:00.000Z")
        let url = dir.appendingPathComponent("thread-agg.ndjson")
        try writeEvents([
            turnStarted("thread-agg", "turn-agg", "2026-12-31T12:46:00.000Z"),
            sessionStarted("thread-agg", "turn-agg", "2026-12-31T12:46:01.000Z", model: "auto/gpt-6-luna"),
            tokenEvent("thread-agg", "turn-agg", "2026-12-31T12:46:05.000Z", itemId: nil,
                       input: 100, output: 10, cached: 50),
            tokenEvent("thread-agg", "turn-agg", "2026-12-31T12:46:10.000Z", itemId: nil,
                       input: 300, output: 12, cached: 120),
        ], to: url, mtime: now)
        let turns = OpenMausBotSource.liveTurns(eventsDirectory: dir.path, threadProjects: [:],
                                                now: now, freshness: 900)
        let turn = try XCTUnwrap(turns.first)
        XCTAssertEqual(turn.bucket.project, "-")
        XCTAssertEqual(turn.bucket.model, "gpt-6-luna")
        XCTAssertNil(turn.bucket.provider, "auto/ 路由前缀不是真实 provider")
        XCTAssertEqual(turn.bucket.counts, TokenCounts(input: 180, output: 12, cacheRead: 120, cacheWrite: 0))
    }

    func testOnlyLatestUnfinishedTurnCountsAndStaleFileIgnored() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let now = iso("2026-12-31T13:20:00.000Z")
        let url = dir.appendingPathComponent("thread-multi.ndjson")
        try writeEvents([
            turnStarted("thread-multi", "turn-old", "2026-12-31T12:40:00.000Z"),
            sessionStarted("thread-multi", "turn-old", "2026-12-31T12:40:00.500Z", model: "auto/gpt-6-luna"),
            tokenEvent("thread-multi", "turn-old", "2026-12-31T12:40:05.000Z", itemId: "m1",
                       input: 10, output: 5, cached: 0, context: 1000),
            ["eventId": "e-old-end", "threadId": "thread-multi", "turnId": "turn-old",
             "createdAt": "2026-12-31T12:41:00.000Z", "type": "turn.completed"],
            turnStarted("thread-multi", "turn-new", "2026-12-31T12:45:00.000Z"),
            sessionStarted("thread-multi", "turn-new", "2026-12-31T12:45:00.500Z", model: "auto/gpt-6-luna"),
            tokenEvent("thread-multi", "turn-new", "2026-12-31T12:45:05.000Z", itemId: "m2",
                       input: 10, output: 2, cached: 0, context: 1000),
        ], to: url, mtime: now)
        let turns = OpenMausBotSource.liveTurns(eventsDirectory: dir.path,
                                                threadProjects: ["thread-multi": "MausBot"],
                                                now: now, freshness: 900)
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns[0].turnId, "turn-new")
        XCTAssertEqual(turns[0].bucket.project, "MausBot")
        XCTAssertEqual(turns[0].bucket.counts, TokenCounts(input: 1000, output: 2, cacheRead: 0, cacheWrite: 0))

        // 事件文件长时间无写入 → 不再当进行中回合
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-901)], ofItemAtPath: url.path)
        XCTAssertTrue(OpenMausBotSource.liveTurns(eventsDirectory: dir.path,
                                                  threadProjects: ["thread-multi": "MausBot"],
                                                  now: now, freshness: 900).isEmpty)
    }

    func testBotDirectoryMapsThreadsModelsAndTaskWorkspaces() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("task-workspaces/bot-1/thread-ws"),
                               withIntermediateDirectories: true)
        let bots: [[String: Any]] = [
            ["id": "bot-1", "name": "公众号boss", "section": "公众号", "threadId": "thread-main",
             "modelSelection": ["model": "opencode-go/deepseek-v4.1-flash[1m]"],
             "tasks": [["threadId": "thread-task", "lastContextModel": "auto/gpt-6-luna"]]],
            ["id": "bot-2", "name": "MausBot", "threadId": "thread-2"],
        ]
        try JSONSerialization.data(withJSONObject: bots).write(to: dir.appendingPathComponent("bots.json"))
        let directory = OpenMausBotSource.botDirectory(base: dir.path)
        XCTAssertEqual(directory.projects["bot-1"], "公众号")
        XCTAssertEqual(directory.projects["bot-2"], "MausBot")
        XCTAssertEqual(directory.threadProjects["thread-main"], "公众号")
        XCTAssertEqual(directory.threadProjects["thread-task"], "公众号")
        XCTAssertEqual(directory.threadProjects["thread-ws"], "公众号")
        XCTAssertEqual(directory.threadProjects["thread-2"], "MausBot")
        XCTAssertEqual(directory.threadModels["thread-main"], "opencode-go/deepseek-v4.1-flash[1m]")
        XCTAssertEqual(directory.threadModels["thread-task"], "auto/gpt-6-luna")
    }

    func testTransientLiveBucketJoinsSessionRankingAndIsNotEncoded() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let day = DayKey.key(for: now)
        let live = UsageBucket(day: day, tool: "OpenMausBot", model: "deepseek-v4.1-flash",
                               project: "公众号", counts: TokenCounts(input: 156184, output: 468, cacheRead: 301585),
                               requests: 1)
        var cache = ScanCache()
        cache.transientEntries["/tmp/openmausbot/events/thread-1.ndjson"] =
            .init(size: 1, mtime: 1, buckets: [live])
        let index = SessionIndex(cache: cache)
        XCTAssertEqual(index.files.count, 1)
        let rank = SessionRanking(index: index, buckets: [live], pricing: PricingTable(prices: []),
                                  range: .today, now: now, byCost: false)
        XCTAssertTrue(rank.unattributedTools.isEmpty)
        XCTAssertEqual(rank.sessions.count, 1)
        XCTAssertEqual(rank.sessions.first?.tool, "OpenMausBot")
        XCTAssertEqual(index.localPaths(forShortID: try XCTUnwrap(rank.sessions.first?.id),
                                        tool: "OpenMausBot"),
                       ["/tmp/openmausbot/events/thread-1.ndjson"])

        let encoded = try JSONEncoder().encode(cache)
        let decoded = try JSONDecoder().decode(ScanCache.self, from: encoded)
        XCTAssertTrue(decoded.transientEntries.isEmpty)
    }
}
#endif
