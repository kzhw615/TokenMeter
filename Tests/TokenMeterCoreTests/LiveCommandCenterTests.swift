#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class LiveCommandCenterTests: XCTestCase {
    func testBoardShowsActiveToolsRecentSessionsWarningsAndHidesPathsFromJSON() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("live-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let now = Date()
        let today = DayKey.key(for: now)
        let yesterday = DayKey.key(for: now.addingTimeInterval(-86_400))
        let prices = PricingTable(prices: [
            ModelPrice(pattern: "test-model", input: 0.14, output: 0.28, cacheRead: 0.014, note: "test"),
            ModelPrice(pattern: "gpt-6.2-sol", input: 1.25, output: 10, cacheRead: 0.125, note: "test"),
        ])

        func makeFile(_ name: String, mtime: Date, content: String = "x") throws -> String {
            let url = dir.appendingPathComponent(name)
            try content.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
            return url.path
        }
        var cache = ScanCache()
        func add(_ path: String, _ buckets: [UsageBucket], mtime: Date) {
            cache.sessionPaths.append(path)
            cache.entries[path] = .init(size: 1, mtime: mtime.timeIntervalSince1970, buckets: buckets)
        }

        let projectDir = dir.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let dshPath = try makeFile("dsh.jsonl", mtime: now.addingTimeInterval(-10),
                                   content: "{\"type\":\"session\",\"cwd\":\"\(projectDir.path)\"}\n")
        let dshBucket = UsageBucket(day: today, tool: "DSH", model: "test-model", project: "记账",
                                    counts: TokenCounts(input: 500_000_000, output: 100_000_000, cacheRead: 100_000_000),
                                    requests: 100)
        add(dshPath, [dshBucket], mtime: now.addingTimeInterval(-10))

        let codexPath = try makeFile("codex.jsonl", mtime: now.addingTimeInterval(-120))
        let codexBucket = UsageBucket(day: yesterday, tool: "Codex", model: "gpt-6.2-sol", project: "GEO",
                                      counts: TokenCounts(input: 8_000_000, output: 1_000_000, cacheRead: 1_000_000),
                                      requests: 8)
        add(codexPath, [codexBucket], mtime: now.addingTimeInterval(-120))

        let wbPath = try makeFile("wb.jsonl", mtime: now.addingTimeInterval(-30))
        let wbBucket = UsageBucket(day: today, tool: "WorkBuddy", model: "test-model", project: "WorkBuddy-任务",
                                   counts: TokenCounts(input: 1_500_000, output: 500_000), requests: 3)
        add(wbPath, [wbBucket], mtime: now.addingTimeInterval(-30))

        // 超过 recentWindow 且工具未运行：不应进入指挥台会话列表
        let oldPath = try makeFile("old.jsonl", mtime: now.addingTimeInterval(-7200))
        add(oldPath, [UsageBucket(day: today, tool: "Claude Code", model: "claude", project: "旧项目",
                                  counts: TokenCounts(input: 999_999), requests: 1)], mtime: now.addingTimeInterval(-7200))

        let index = SessionIndex(cache: cache)
        let buckets = [dshBucket, codexBucket, wbBucket]
        let summary = Aggregator.summarize(buckets: buckets, range: .today, pricing: prices, statuses: [], now: now)
        let board = LiveCommandCenter.snapshot(
            summary: summary, index: index,
            activeSources: ["DSH", "Codex", "OpenCode"],
            lastActiveBySource: ["DSH": now.addingTimeInterval(-10),
                                 "Codex": now.addingTimeInterval(-120),
                                 "OpenCode": now.addingTimeInterval(-600)],
            pricing: prices, titles: [dshPath: "修复月度对账"], now: now)

        XCTAssertEqual(board.activeTools.map(\.name), ["DSH", "Codex", "OpenCode"])
        XCTAssertEqual(board.activeTools[0].todayTokens, dshBucket.counts.total)
        XCTAssertEqual(board.activeTools[2].todayTokens, 0)
        XCTAssertEqual(board.activeTools[2].lastActive, now.addingTimeInterval(-600))

        XCTAssertEqual(board.sessions.count, 3)
        XCTAssertEqual(board.sessions.map(\.tool), ["DSH", "Codex", "WorkBuddy"])
        XCTAssertEqual(board.sessions[0].project, "记账")
        XCTAssertEqual(board.sessions[0].title, "修复月度对账")
        XCTAssertEqual(board.sessions[0].models, ["test-model"])
        XCTAssertEqual(board.sessions[0].tokens, dshBucket.counts.total)
        XCTAssertEqual(board.sessions[0].cost, 99.4, accuracy: 0.05)
        XCTAssertTrue(board.sessions[0].isActive)
        XCTAssertFalse(board.sessions[2].isActive)
        XCTAssertNil(board.sessions[1].title)
        XCTAssertFalse(board.sessions.contains { $0.tool == "Claude Code" })

        // OpenCode 没有最近日志 → 卡住警告；Codex 虽有旧 lastActive，但有新日志 → 不误报卡住
        XCTAssertTrue(board.warnings.contains { $0.id == "stall-OpenCode" && $0.message.contains("OpenCode") })
        XCTAssertFalse(board.warnings.contains { $0.id == "stall-Codex" })
        XCTAssertTrue(board.warnings.contains { $0.id == "session-\(board.sessions[0].id)" && $0.message.contains("记账") })
        XCTAssertTrue(board.warnings.contains { $0.id == "cache-hit" && $0.message.contains("缓存命中率") })
        XCTAssertLessThanOrEqual(board.warnings.count, 5)

        // 路径只保留在内存字段，JSON 中不出现
        let data = try JSONEncoder().encode(board)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains(dir.path))
        XCTAssertFalse(json.contains("localPath"))
        XCTAssertFalse(json.contains("projectDirectory"))
        XCTAssertTrue(board.sessions[0].localPath == dshPath)
        XCTAssertEqual(board.sessions[0].projectDirectory,
                       URL(fileURLWithPath: projectDir.path).standardizedFileURL.path)
        XCTAssertNil(board.sessions[1].projectDirectory)
    }

    func testEmptyBoardDoesNotWarnAndLimitApplies() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("live-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let now = Date()
        var cache = ScanCache()
        for i in 0..<4 {
            let url = dir.appendingPathComponent("f\(i).jsonl")
            try "x".write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(TimeInterval(-10 - i))], ofItemAtPath: url.path)
            let b = UsageBucket(day: DayKey.key(for: now), tool: "DSH", model: "m", project: "P\(i)",
                                counts: TokenCounts(input: 10), requests: 1)
            cache.sessionPaths.append(url.path)
            cache.entries[url.path] = .init(size: 1, mtime: now.timeIntervalSince1970, buckets: [b])
        }
        let board = LiveCommandCenter.snapshot(
            summary: nil, index: SessionIndex(cache: cache), activeSources: [],
            pricing: PricingTable(prices: []), now: now, maxSessions: 2)
        XCTAssertTrue(board.activeTools.isEmpty)
        XCTAssertEqual(board.sessions.count, 2)
        XCTAssertTrue(board.warnings.isEmpty)
        XCTAssertFalse(board.sessions[0].isActive)
    }
}
#endif
