#if os(macOS) && TOKENMETER_BENCHMARK
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

/// 仅显式启用。计时覆盖 refresh 到模型发布结果，包含缓存保存，不含绘制与异步启动快照编码。
final class RefreshBenchmark: XCTestCase {
    @MainActor func testWarmRefresh() async throws {
        let fm = FileManager.default
        let raw = try XCTUnwrap(ProcessInfo.processInfo.environment["TM_TEST_HOME"])
        let home = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
        let root = home.appendingPathComponent(".codex/sessions")
        guard home.lastPathComponent.hasPrefix("tokenmeter-tests-"),
              home.path == URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path,
              ScanCache.url.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"),
              !fm.fileExists(atPath: root.path), !fm.fileExists(atPath: ScanCache.url.path),
              ProcessInfo.processInfo.environment["TOKENMETER_CODEX_DIR"] == nil else {
            return XCTFail("Use Scripts/test_isolated.py with --filter RefreshBenchmark")
        }

        let now = Date()
        let calendar = Calendar.current
        let iso = ISO8601DateFormatter()
        let fileCount = 7_600
        func path(_ index: Int) -> URL {
            root.appendingPathComponent("\(index % 76)/rollout-\(index).jsonl")
        }
        func usage(_ date: Date, _ n: Int) -> String {
            #"{"timestamp":"\#(iso.string(from: date))","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(n)}}}}"# + "\n"
        }
        for index in 0..<fileCount {
            let f = path(index)
            if index < 76 { try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true) }
            let day = calendar.date(byAdding: .day, value: -(index % 55), to: now)!
            let previous = calendar.date(byAdding: .day, value: -1, to: day)!
            let earlier = calendar.date(bySettingHour: (index * 7) % 24, minute: 0, second: 0, of: previous)!
            let meta = #"{"type":"session_meta","payload":{"model":"gpt-6.1-sol","id":"thread-\#(index)","cwd":"/tmp/project-\#(index % 83)"}}"#
            try Data((meta + "\n" + usage(day, 100) + usage(earlier, 200)).utf8).write(to: f)
            try fm.setAttributes([.modificationDate: day], ofItemAtPath: f.path)
        }

        let model = AppModel(startServices: false)
        let handle = try FileHandle(forWritingTo: path(0))
        defer { try? handle.close() }
        try handle.seekToEnd()
        let extra = Data(usage(now, 37).utf8)
        @MainActor func run(updates: Int, append: Bool) async throws -> Double {
            if append { try handle.write(contentsOf: extra) }
            let start = ProcessInfo.processInfo.systemUptime
            model.refresh()
            while model.scanning {
                if ProcessInfo.processInfo.systemUptime - start > 60 { throw CocoaError(.fileReadUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            XCTAssertTrue(model.hasCompleteSnapshot)
            XCTAssertEqual(model.summariesByRange[.all]?.counts.total, Int64(300 * fileCount + 37 * updates))
            XCTAssertEqual(model.summariesByRange[.today]?.counts.total, Int64(13_900 + 37 * updates))
            return ms
        }
        func stamp() throws -> UInt64 {
            try XCTUnwrap((fm.attributesOfItem(atPath: ScanCache.url.path)[.systemFileNumber] as? NSNumber)?.uint64Value)
        }
        _ = try await run(updates: 0, append: false)
        let original = try stamp()
        var idle: [Double] = [], appended: [Double] = []
        for index in 0..<24 {
            let generatedAt = model.summary?.generatedAt
            idle.append(try await run(updates: index, append: false))
            XCTAssertEqual(model.summary?.generatedAt, generatedAt)
            appended.append(try await run(updates: index + 1, append: true))
            XCTAssertEqual(try stamp(), original)
        }
        SummaryCache.queue.sync {}
        XCTAssertEqual(SummaryCache.load()?.summaries[.all]?.counts.total, Int64(300 * fileCount + 37 * 24))
        let delta = ScanCache.url.appendingPathExtension("changes")
        let bytes = try Data(contentsOf: delta).count
        print("TokenMeter benchmark files=\(fileCount) buckets=\(model.lastBuckets.count) delta=\(bytes) bytes")
        for (name, values) in [("idle", idle), ("append", appended)] {
            let sorted = values.sorted(), mid = values.count / 2
            let median = (sorted[mid - 1] + sorted[mid]) / 2
            let p95 = sorted[Int(ceil(Double(values.count) * 0.95)) - 1]
            print(String(format: "TokenMeter %@ n=%d median=%.2f ms p95=%.2f ms", name, values.count, median, p95))
        }
    }
}
#endif
