import XCTest
@testable import TokenMeterCore

final class IncrementalScanTests: XCTestCase {
    private var root: URL!
    private var codex: CodexSource!
    private var dsh: DshSource!
    private var log: URL!
    private var frames: URL!
    private var cache = ScanCache()
    // cwd 用普通项目路径：/tmp 下的目录现在按未归属处理（临时目录不算项目）
    private let meta = #"{"type":"session_meta","payload":{"model":"gpt-6.1-sol","id":"test-session","cwd":"/Users/x/ProjectA"}}"# + "\n"

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
        let resolved = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(resolved) }
        root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
        log = root.appendingPathComponent("sessions/rollout-fixture.jsonl")
        frames = root.appendingPathComponent("dsh/work/session/session.v4.jsonl.zstd")
        for file in [log!, frames!] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        codex = CodexSource(baseDir: root.path)
        dsh = DshSource(baseDir: root.appendingPathComponent("dsh").path)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func count(_ n: Int) -> String {
        """
        {"timestamp":"2026-12-10T02:01:02Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(n),"cached_input_tokens":10,"output_tokens":4},"total_token_usage":{"input_tokens":\(n)}}}}

        """
    }

    private func message(_ n: Int) -> String {
        """
        {"type":"assistant/message","time":1796868062000,"data":{"usage":{"inputTokens":\(n),"cacheReadTokens":3,"cacheWriteTokens":5,"outputTokens":1},"text":"model/selection"}}

        """
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func totals(_ r: ScanResult) -> CacheVerification.Totals { .init(r.buckets) }

    private func compress(_ string: String) throws -> Data {
        guard let zstd = Zstd.zstdPath() else { throw XCTSkip("zstd required for frame fixtures") }
        let input = root.appendingPathComponent(UUID().uuidString)
        try Data(string.utf8).write(to: input)
        let out = Pipe(), p = Process()
        p.executableURL = URL(fileURLWithPath: zstd)
        p.arguments = ["-q", "--check", "-c", input.path]
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return data
    }

    private func roundTrip() throws {
        let file = root.appendingPathComponent("test-cache.json")
        try cache.save(at: file)
        cache = ScanCache.load(at: file)
    }

    func testCodexPartialLineAcrossRestartDedupAndNoTrailingLF() throws {
        let initial = meta + count(100)
        let second = count(200)
        try Data((initial + second.prefix(50)).utf8).write(to: log)
        XCTAssertEqual(codex.logFiles(), [log.path])
        XCTAssertEqual(totals(codex.scan(cache: &cache)).requests, 1)
        XCTAssertEqual(cache.entries[log.path]?.offset, Int64(initial.utf8.count))
        try roundTrip()
        try append(Data(second.dropFirst(50).utf8), to: log)
        XCTAssertEqual(totals(codex.scan(cache: &cache)).requests, 2)
        try roundTrip()
        try append(Data((second + count(400).dropLast()).utf8), to: log)
        let result = codex.scan(cache: &cache)
        XCTAssertEqual(result.buckets.count, 1)
        XCTAssertEqual(totals(result).counts, TokenCounts(input: 670, output: 12, cacheRead: 30))
        XCTAssertEqual(totals(result).requests, 3)
        XCTAssertEqual(result.buckets.first?.project, "ProjectA")
        XCTAssertEqual(cache.entries[log.path]?.threadID, "test-session")
        try append(Data("\n".utf8), to: log)
        XCTAssertEqual(totals(codex.scan(cache: &cache)), totals(result))
        XCTAssertEqual(totals(result), .init(codex.parseFile(path: log.path)))
        try roundTrip()
        XCTAssertEqual(totals(codex.scan(cache: &cache)), totals(result))
        XCTAssertFalse(cache.dirty)
    }

    func testCodexOldHalfLineOffsetRebuildAndRewrite() throws {
        let second = count(200)
        try Data((meta + count(100) + second.prefix(51)).utf8).write(to: log)
        _ = codex.scan(cache: &cache)
        var old = try XCTUnwrap(cache.entries[log.path])
        old.offset = old.size
        old.tailDigest = nil
        old.parserRevision = nil
        cache.entries[log.path] = old
        try append(Data((second.dropFirst(51) + count(400)).utf8), to: log)
        XCTAssertEqual(totals(codex.scan(cache: &cache)).counts.total, 712)
        try Data((meta + count(140) + count(251) + count(370) + count(50)).utf8).write(to: log)
        XCTAssertEqual(totals(codex.scan(cache: &cache)).counts.total, 827)
    }

    func testCodexLongPartialAndMetadataOnly() throws {
        let tail = String(repeating: "x", count: 135_000)
        try Data((meta + "{\"message\":\"" + tail).utf8).write(to: log)
        XCTAssertTrue(codex.scan(cache: &cache).buckets.isEmpty)
        XCTAssertEqual(cache.entries[log.path]?.offset, Int64(meta.utf8.count))
        try append(Data(("\"}\n" + count(100)).utf8), to: log)
        let result = codex.scan(cache: &cache)
        XCTAssertEqual(result.buckets.first?.project, "ProjectA")
        XCTAssertEqual(totals(result).requests, 1)
    }

    func testCodexParentArrivingLaterRepairsNestedChildrenWithoutLogChanges() throws {
        let parent = log.deletingLastPathComponent().appendingPathComponent("parent.jsonl")
        let child = log.deletingLastPathComponent().appendingPathComponent("child.jsonl")
        try Data((#"{"type":"session_meta","payload":{"id":"child","parent_thread_id":"test-session"}}"# + "\n" + count(100)).utf8).write(to: child)
        try Data((#"{"type":"session_meta","payload":{"id":"sub","parent_thread_id":"child"}}"# + "\n" + count(200)).utf8).write(to: log)
        XCTAssertEqual(Set(codex.scan(cache: &cache).buckets.map(\.model)), ["unknown"])
        try roundTrip()
        _ = codex.scan(cache: &cache)
        XCTAssertFalse(cache.dirty)
        try Data(meta.utf8).write(to: parent)
        let repaired = codex.scan(cache: &cache)
        XCTAssertEqual(Set(repaired.buckets.map(\.model)), ["gpt-6.1-sol"])
        XCTAssertEqual(totals(repaired).requests, 2)
        try roundTrip()
        XCTAssertEqual(cache.entries[log.path]?.lastModel, "gpt-6.1-sol")
        XCTAssertEqual(cache.threadModels?["sub"], "gpt-6.1-sol")
        XCTAssertEqual(Set(codex.scan(cache: &cache).buckets.map(\.model)), ["gpt-6.1-sol"])
        XCTAssertFalse(cache.dirty)
    }

    func testCodexRewriteWithIdenticalOldTail() throws {
        let tail = String(repeating: "{\"type\":\"noop\"}\n", count: 1250)
        try Data((meta + count(100) + tail).utf8).write(to: log)
        XCTAssertEqual(totals(codex.scan(cache: &cache)).counts.input, 90)
        try Data((meta + count(250) + tail + count(400)).utf8).write(to: log)
        XCTAssertEqual(totals(codex.scan(cache: &cache)).counts.input, 630)
    }

    func testDshIncrementalScanKeepsCwdProject() throws {
        let session = #"{"type":"session","version":4,"id":"session-cwd","cwd":"/Users/demo/Documents/task-runner/default-workspace"}"# + "\n"
        let a = try compress(session + message(100))
        try a.write(to: frames)
        let first = dsh.scan(cache: &cache)
        XCTAssertEqual(first.buckets.map(\.project), ["default-workspace"], "cwd 优先于目录名解码")
        XCTAssertEqual(cache.entries[frames.path]?.offset, Int64(a.count))
        // 追加一个没有 session 头的 zstd 帧：增量续读应沿用旧桶的 cwd 项目
        let b = try compress(message(200))
        try append(b, to: frames)
        let second = dsh.scan(cache: &cache)
        XCTAssertEqual(Set(second.buckets.map(\.project)), ["default-workspace"])
        XCTAssertEqual(second.buckets.reduce(Int64(0)) { $0 + $1.counts.input }, 300)
    }

    func testOldEntriesSurviveDecoderFailureAndStillRetry() throws {
        let bucket = UsageBucket(day: "2026-12-10", tool: "DSH", model: "unknown",
                                 counts: .init(input: 100), requests: 1)
        let zip = log.appendingPathExtension("zst")
        for file in [frames!, zip] {
            try Data("not a zstd frame".utf8).write(to: file)
            cache.store(path: file.path, buckets: [bucket])
        }
        for _ in 0..<2 {
            let source = dsh.scan(cache: &cache)
            XCTAssertEqual(totals(source).counts.input, 100)
            XCTAssertNotNil(source.note)
            XCTAssertNotNil(codex.scan(cache: &cache).note)
            try roundTrip()
        }
    }

    func testDSHCompleteFramesTruncatedFrameAndNestedEventType() throws {
        let selection = #"{"type":"model/selection","data":{"model":"deepseek-v4-pro"}}"# + "\n"
        let a = try compress(selection + message(100))
        let b = try compress(message(200))
        let c = try compress(message(400))
        try (a + b).write(to: frames)
        let first = dsh.scan(cache: &cache)
        XCTAssertEqual(totals(first).counts.input, 300)
        XCTAssertEqual(cache.entries[frames.path]?.offset, Int64(a.count + b.count))
        try roundTrip()
        try append(Data(c.dropLast(2)), to: frames)
        XCTAssertEqual(totals(dsh.scan(cache: &cache)), totals(first))
        XCTAssertEqual(cache.entries[frames.path]?.offset, Int64(a.count + b.count))
        try append(Data(c.suffix(2)), to: frames)
        let result = dsh.scan(cache: &cache)
        XCTAssertNil(result.note)
        XCTAssertEqual(totals(result).counts, TokenCounts(input: 700, output: 3, cacheRead: 9, cacheWrite: 15))
        XCTAssertEqual(totals(result).requests, 3)
        XCTAssertEqual(result.buckets.first?.model, "deepseek-v4-pro")
        XCTAssertEqual(totals(result), .init(dsh.parseFile(path: frames.path)))
        try roundTrip()
        XCTAssertEqual(totals(dsh.scan(cache: &cache)), totals(result))
        XCTAssertFalse(cache.dirty)
        try (a + c).write(to: frames)
        XCTAssertEqual(totals(dsh.scan(cache: &cache)).counts.input, 500)
        try append(b, to: frames)
        XCTAssertEqual(totals(dsh.scan(cache: &cache)), totals(result))
    }

    func testDSHSpanningFramesAndOldParserMigration() throws {
        let second = message(200)
        let a = try compress(message(100) + second.prefix(56))
        let b = try compress(String(second.dropFirst(56)))
        try a.write(to: frames)
        cache.store(path: frames.path, buckets: [], offset: 0)
        XCTAssertEqual(totals(dsh.scan(cache: &cache)).counts.input, 100)
        XCTAssertEqual(cache.entries[frames.path]?.offset, 0)
        try roundTrip()
        try append(b, to: frames)
        XCTAssertEqual(totals(dsh.scan(cache: &cache)).counts.input, 300)
        XCTAssertEqual(cache.entries[frames.path]?.offset, Int64(a.count + b.count))
        let end = try compress("{\"type\":\"turn/end\"}\n")
        try append(end, to: frames)
        XCTAssertEqual(DshSource.isTaskRunning(baseDir: root.appendingPathComponent("dsh").path), false)
    }

    func testDSHFailedChecksumAndCodexBadZipAreRetried() throws {
        let good = try compress(message(900))
        try good.write(to: frames)
        let first = dsh.scan(cache: &cache)
        var broken = try compress(message(1100))
        broken[broken.count - 1] ^= 1
        try append(broken, to: frames)
        let failed = dsh.scan(cache: &cache)
        XCTAssertNotNil(failed.note)
        XCTAssertEqual(totals(failed), totals(first))
        XCTAssertEqual(cache.entries[frames.path]?.size, Int64(good.count))
        try (good + compress(message(1100))).write(to: frames)
        XCTAssertEqual(totals(dsh.scan(cache: &cache)).counts.input, 2000)
        let bad = log.appendingPathExtension("zst")
        try broken.write(to: bad)
        XCTAssertNotNil(codex.scan(cache: &cache).note)
        XCTAssertNil(cache.entries[bad.path])
        try compress(meta + count(100)).write(to: bad)
        XCTAssertEqual(totals(codex.scan(cache: &cache)).requests, 1)
    }

    func testZstdLargeRawFrameMagicSkippableAndTruncation() throws {
        // 5 MiB 未压缩块，载荷中嵌入魔数，不能当成新帧。
        var data = Data([0x50, 0x2A, 0x4D, 0x18, 2, 0, 0, 0, 1, 2])
        data.append(contentsOf: [0x28, 0xB5, 0x2F, 0xFD, 0, 0x38])
        let size = 128 << 10
        for i in 0..<40 {
            data.append(contentsOf: [i == 39 ? 1 : 0, 0, 16])
            data.append(contentsOf: Zstd.frameMagic)
            data.append(Data(repeating: 0x41, count: size - 4))
        }
        try data.write(to: frames)
        let end = Int64(data.count)
        XCTAssertEqual(Zstd.completeFrameEnd(path: frames.path, from: 0, through: end), end)
        XCTAssertEqual(Zstd.completeFrameEnd(path: frames.path, from: 0, through: end - 1), 10)
        XCTAssertEqual(Zstd.completeFrameEnd(path: frames.path, from: 10, through: end), end)
        XCTAssertEqual(Zstd.completeFrameEnd(path: frames.path, from: 0, through: 9), 0)
    }

    func testVerifyDoesNotConfuseSameTotalOrBusyFilesWithCleanCache() throws {
        try Data((meta + count(100)).utf8).write(to: log)
        _ = codex.scan(cache: &cache)
        let later = Date().addingTimeInterval(180)
        XCTAssertEqual(CacheVerification(cache: cache).checked, 0)
        XCTAssertEqual(CacheVerification(cache: cache, now: later).checked, 1)
        var entry = try XCTUnwrap(cache.entries[log.path])
        entry.buckets[0].counts.input -= 1
        entry.buckets[0].counts.output += 1
        cache.entries[log.path] = entry
        let verification = CacheVerification(cache: cache, now: later)
        XCTAssertEqual(verification.differences.count, 1)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(verification), as: UTF8.self).contains(log.path))
        try append(Data(count(200).utf8), to: log)
        XCTAssertEqual(CacheVerification(cache: cache, now: later).skipped, 1)
    }
}
