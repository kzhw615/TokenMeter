#if os(macOS)
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

/// 由 Scripts/test_isolated.py 提供全新的临时主目录，绝不改写开发机的价格、缓存或真实日志。
final class RefreshTests: XCTestCase {
    @MainActor func testWatcherPicksUpFirstT3ProfileRootAfterLaunch() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        let watcher = FolderWatcher(paths: AgentLogPaths(home: home.path).watchDirectories) {}
        defer {
            watcher.stop()
            try? fm.removeItem(at: home)
        }
        XCTAssertFalse(watcher.startIfPathsChanged())
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertTrue(watcher.startIfPathsChanged())
        XCTAssertFalse(watcher.startIfPathsChanged())
        try fm.removeItem(at: root)
        XCTAssertTrue(watcher.startIfPathsChanged())
        XCTAssertFalse(watcher.startIfPathsChanged())
    }

    func testSameUsageRequiresMatchingBucketsAndMultiplicity() {
        let a = UsageBucket(day: "2026-12-20", tool: "Codex", model: "m", counts: .init(input: 10), requests: 1)
        var b = a
        b.counts = .init(input: 4, cacheRead: 6)
        XCTAssertTrue(AppModel.sameUsage([a, b, a], [a, a, b]))
        XCTAssertFalse(AppModel.sameUsage([a, b, a], [a, b, b]))
        XCTAssertFalse(AppModel.sameUsage([a], [b]))
        XCTAssertFalse(AppModel.sameUsage([a], [a, a]))
        var inferred = a
        inferred.projectInferred = true
        XCTAssertFalse(AppModel.sameUsage([a], [inferred]))
    }

    @MainActor func testFullHistoryHotRefreshRepricingAndFilteredSharing() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["TM_TEST_HOME"] else { throw XCTSkip("Run Scripts/test_isolated.py to exercise AppModel") }
        let home = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
        let fm = FileManager.default
        guard home.lastPathComponent.hasPrefix("tokenmeter-tests-"),
              home == fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath(),
              home.path == URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path,
              PricingTable.overrideURL.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"),
              ScanCache.url.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"),
              !fm.fileExists(atPath: PricingTable.overrideURL.path),
              !fm.fileExists(atPath: home.appendingPathComponent(".codex").path),
              env["TOKENMETER_CODEX_DIR"] == nil else {
            return XCTFail("Expected fresh isolated HOME")
        }
        let now = Date()
        let cal = Calendar.current
        let older = cal.date(byAdding: .day, value: -6, to: now)!
        func fixture(_ path: String, _ contents: String, _ modified: Date) throws {
            let file = home.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((contents + "\n").utf8).write(to: file)
            try fm.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        func codex(_ id: String, _ project: String, _ n: Int, cached: Int = 0, at date: Date) throws {
            let stamp = ISO8601DateFormatter().string(from: date)
            try fixture(".codex/sessions/\(id).jsonl", """
            {"type":"session_meta","payload":{"model":"test-model","id":"\(id)","cwd":"/Users/x/\(project)"}}
            {"timestamp":"\(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(n),"cached_input_tokens":\(cached)}}}}
            """, date)
        }
        func workBuddy(_ project: String, _ n: Int) throws {
            try fixture(".workbuddy/projects/\(project)/sample.jsonl", """
            {"timestamp":\(Int(now.timeIntervalSince1970 * 1000)),"providerData":{"model":"test-model","usage":{"inputTokens":\(n)}}}
            """, now)
        }
        func price(_ amount: Double) throws {
            try PricingTable.save(PricingTable(prices: [.init(pattern: "test-model", input: amount, output: 0, cacheRead: amount)]))
        }

        try price(2)
        // 部分 Swift 工具链会先跑 App 测试，后续核心测试仍共用这个临时主目录。
        defer { XCTAssertNoThrow(try fm.removeItem(at: PricingTable.overrideURL)) }
        try codex("one", "A", 100, cached: 35, at: now)
        try codex("two", "B", 200, at: now)
        try codex("old", "B", 700, at: older)
        let model = AppModel(startServices: false)
        @MainActor func finish() async throws {
            let deadline = Date().addingTimeInterval(15)
            while model.scanning, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertFalse(model.scanning)
            SummaryCache.queue.sync {}
        }
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summariesByRange[.all]?.counts.total, 1000)
        try codex("three", "B", 100, at: now)
        // 面板打开必须立刻消费等待中的事件。
        model.scheduleDebouncedRefresh()
        XCTAssertFalse(model.scanning)
        model.panelOpen = true
        XCTAssertTrue(model.scanning)
        try await finish()
        let disk = try XCTUnwrap(SummaryCache.load())
        XCTAssertEqual(disk.summaries[.all]?.counts.total, 1100)
        XCTAssertEqual(disk.summaries[.all]?.calendarDays?.reduce(0) { $0 + $1.counts.total }, 1100)
        for range in RangeKind.allCases {
            let expected = Aggregator.summarize(buckets: model.lastBuckets, range: range,
                                                pricing: model.lastPricing, statuses: [], now: now)
            XCTAssertEqual(disk.summaries[range]?.counts, expected.counts)
            XCTAssertEqual(disk.summaries[range]?.requests, expected.requests)
            XCTAssertEqual(disk.summaries[range]?.cost ?? -1, expected.cost, accuracy: 1e-9)
        }
        SummaryCache.save([.today: disk.summaries[.today]!])
        SummaryCache.queue.sync {}
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, 1100)
        XCTAssertNil(SummaryCache.load(now: cal.date(byAdding: .day, value: 1, to: now)!))
        XCTAssertEqual(model.summary?.cost ?? -1, 0.0008, accuracy: 1e-9)
        let same = model.summary?.generatedAt
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summary?.generatedAt, same, "Unchanged snapshot should reuse all seven summaries")
        try price(50)
        XCTAssertNil(SummaryCache.load(), "A previous price list must not reappear during launch")
        model.refresh()
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summary?.cost ?? -1, 0.02, accuracy: 1e-9)
        try workBuddy("A", 300)
        try workBuddy("B", 400)
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summary?.counts.total, 1100)
        XCTAssertNotNil(ActivityDetector.activitySnapshot().first(where: { $0.name == "WorkBuddy" })?.lastActive)
        XCTAssertEqual(model.filteredSummary(tool: nil, project: "A")?.counts.total, 400)
        XCTAssertEqual(model.filteredSummary(tool: "Codex", project: nil)?.counts.total, 400)
        let today = DayKey.key(for: now)
        for include in [true, false] {
            model.includeCache = include
            let view = try XCTUnwrap(model.filteredSummary(tool: "Codex", project: "A"))
            let snapshot = try XCTUnwrap(ReportSnapshot(model: model, range: .today, tool: "Codex", project: "A"))
            let csv = CSVExport.makeCSV(model: model, range: .today, tool: "Codex", project: "A")
            XCTAssertFalse(csv.contains(",B,"))
            XCTAssertFalse(csv.contains("WorkBuddy"))
            XCTAssertEqual(csv.split(separator: "\n").count, 2)
            let summary = snapshot.summary(start: DayKey.key(for: older), end: today)
            let receipt = ReceiptData(summary: summary, scope: snapshot.scope)
            XCTAssertEqual(receipt.tools.map(\.tool), ["Codex"])
            XCTAssertEqual(receipt.total, include ? 100 : 65)
            XCTAssertEqual(receipt.totalCost, view.cost, accuracy: 1e-9)
            XCTAssertEqual(receipt.total, snapshot.scope.total(view.counts))
            XCTAssertTrue(csv.contains(",65,0,35,0,\(receipt.total),"))
        }
        let old = try XCTUnwrap(ReportSnapshot(model: model, range: .all, tool: "Codex", project: "B"))
        let oneDay = old.summary(start: today, end: today)
        XCTAssertEqual(oneDay.calendarDays?.reduce(0) { $0 + $1.counts.total }, 300)
        let preview = old.summary(start: today, end: today, series: false)
        XCTAssertNil(preview.calendarDays)
        XCTAssertNil(preview.trendDays)
        for mode in ReceiptData.BreakdownMode.allCases {
            func receipt(_ summary: Summary) -> ReceiptData {
                ReceiptData(summary: summary, now: old.asOf, customStart: today, customEnd: today,
                            scope: old.scope, breakdown: mode)
            }
            let expected = receipt(oneDay), actual = receipt(preview)
            XCTAssertEqual(actual.total, expected.total)
            XCTAssertEqual(actual.totalCost, expected.totalCost)
            XCTAssertEqual(actual.activeDays, expected.activeDays)
            XCTAssertEqual(actual.streakDays, expected.streakDays)
            XCTAssertEqual(actual.startDate, expected.startDate)
            XCTAssertEqual(actual.endDate, expected.endDate)
            XCTAssertEqual(actual.tools.map(\.tool), expected.tools.map(\.tool))
        }
        let two = home.appendingPathComponent(".codex/sessions/two.jsonl")
        let backup = home.appendingPathComponent("two.jsonl")
        try fm.moveItem(at: two, to: backup)
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summary?.counts.total, 900)
        XCTAssertEqual(old.summary(start: today, end: today).counts.total, 300, "Preview is immutable")
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, 1600)
        let broken = ".dsh/sessions/fixture/session/session.v4.jsonl.zstd"
        try fixture(broken, "invalid-zstd", now)
        try codex("four", "B", 50, at: now)
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summariesByRange[.all]?.counts.total, 1650)
        XCTAssertTrue(model.dataIssues.contains { $0.title == "DSH 数据暂不完整" })
        XCTAssertNil(ReportSnapshot(model: model, range: .today))
        XCTAssertNil(ReportSnapshot(model: model, range: .all, tool: "DSH"))
        XCTAssertNotNil(ReportSnapshot(model: model, range: .all, tool: "Codex"))
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, 1600, "Keep last complete launch snapshot")
        try fm.removeItem(at: home.appendingPathComponent(broken))
        model.refresh()
        try await finish()
        XCTAssertTrue(model.hasCompleteSnapshot)
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, 1650)
        // 交换两个已有缓存的文件。文件总数、缓存版本、价格与时间均不变。
        try fm.moveItem(at: home.appendingPathComponent(".codex/sessions/three.jsonl"),
                        to: home.appendingPathComponent("three.jsonl"))
        try fm.moveItem(at: backup, to: two)
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summariesByRange[.all]?.counts.total, 1750)
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, 1750)

        // 写入方保持句柄打开，目录事件可能尚未送达。用已有活动快照捕获这次写入。
        model.panelOpen = false
        let ongoing = try FileHandle(forWritingTo: home.appendingPathComponent(".workbuddy/projects/A/sample.jsonl"))
        defer { try? ongoing.close() }
        try ongoing.seekToEnd()
        let line = #"{"timestamp":\#(Int(Date().timeIntervalSince1970 * 1000)),"providerData":{"model":"test-model","usage":{"inputTokens":37}}}"#
        try ongoing.write(contentsOf: Data((line + "\n").utf8))
        let changes = ActivityDetector.activitySnapshot(now: Date().addingTimeInterval(3))
        XCTAssertNotNil(changes.first { $0.name == "WorkBuddy" }?.lastLogWrite)
        model.panelOpen = true
        model.observeLogWrites(changes, now: Date())
        XCTAssertTrue(model.scanning)
        try await finish()
        XCTAssertEqual(model.summariesByRange[.all]?.counts.total, 1787)
        model.observeLogWrites(changes, now: Date())
        XCTAssertFalse(model.scanning, "A poll must not repeatedly refresh for the same file write")

        // 旧文件只追加任务状态。必须保存读取进度，同时保留七个区间和原有启动快照。
        let original = try XCTUnwrap(model.summary?.generatedAt)
        let summaryFile = ScanCache.cacheDir.appendingPathComponent("summary-v1-\(L10n.isEnglish ? "en" : "zh").json")
        func summaryInode() throws -> UInt64 {
            let attrs = try fm.attributesOfItem(atPath: summaryFile.path)
            return try XCTUnwrap((attrs[.systemFileNumber] as? NSNumber)?.uint64Value)
        }
        let inode = try summaryInode()
        let path = home.appendingPathComponent(".codex/sessions/old.jsonl")
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}\n".utf8))
        model.refresh()
        try await finish()
        XCTAssertEqual(ScanCache.load().entries.values.first { $0.threadID == "old" }?.offset, Int64(try file.offset()))
        XCTAssertEqual(model.summary?.generatedAt, original)
        XCTAssertEqual(try summaryInode(), inode)

        // 同一旧会话继续写入真实用量，必须立即更新持久化汇总，且下一次扫描不重复计费。
        let stamp = ISO8601DateFormatter().string(from: now)
        let usage = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":20,"cached_input_tokens":7}}}}"#
        try file.write(contentsOf: Data((usage + "\n").utf8))
        model.refresh()
        model.refresh()
        try await finish()
        XCTAssertEqual(model.summariesByRange[.all]?.counts.total, 1807)
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, 1807)
        XCTAssertNotEqual(try summaryInode(), inode)
        XCTAssertEqual(model.filteredSummary(tool: "Codex", project: "B")?.counts.total, 200 + 50 + 20)

        // 会话 ID 改变但分桶完全相同，排行必须采用新归属。
        @MainActor func sessionIDs() -> Set<String> {
            let ranking = SessionRanking(index: model.lastSessions, buckets: model.lastBuckets,
                                         pricing: model.lastPricing, range: .all, now: now)
            return Set(ranking.sessions.map(\.id))
        }
        let ids = sessionIDs()
        let updatedInode = try summaryInode()
        let contents = try String(contentsOf: path, encoding: .utf8)
        try contents.replacingOccurrences(of: #""id":"old""#, with: #""id":"new-id""#)
            .write(to: path, atomically: true, encoding: .utf8)
        model.refresh()
        try await finish()
        XCTAssertNotEqual(sessionIDs(), ids)
        XCTAssertEqual(try summaryInode(), updatedInode)
    }
}
#endif
