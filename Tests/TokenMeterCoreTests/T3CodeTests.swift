#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class T3CodeTests: XCTestCase {
    private var root: URL!
    private var paths: AgentLogPaths!
    private var cache = ScanCache()
    private let first = ".t3/userdata/providers/antigravity/a/antigravity-acp"
    private let second = ".t3/userdata/providers/antigravity/b/antigravity-acp"
    private let native = ".gemini/antigravity-cli"
    private let samples = ".t3/userdata/usage/codex-samples"
    private let log = ".codex/sessions/rollout-t3.jsonl"
    private let meta = #"{"type":"session_meta","payload":{"id":"thread","cwd":"/Users/example/ProjectA","model":"gpt-5"}}"# + "\n"
    private let token = #"{"timestamp":"2026-12-09T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":50,"cached_input_tokens":40,"output_tokens":5}}}}"# + "\n"
    private var codex: CodexSource {
        CodexSource(baseDir: root.path + "/.codex", sampleRoot: paths.codexSamples)
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = AgentLogPaths(home: root.path)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func restart() throws {
        let file = root.appendingPathComponent("cache.json")
        try cache.save(at: file)
        cache = ScanCache.load(at: file)
    }

    private func logs(_ base: String, _ id: String) -> String {
        base + "/brain/" + id + "/.system_generated/logs/"
    }

    private func response(_ input: Int) -> String {
        """
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-09T00:00:00Z","model":"claude-opus","input_tokens":\(input),"output_tokens":3,"cache_read_tokens":7}

        """
    }

    func testAntigravityFindsOldAndNewProfilesWithoutRegisteringT3() throws {
        let source = AntigravitySource(paths: paths)
        XCTAssertEqual(source.scan(cache: &cache).files, 0)
        try write(logs(native, "n") + "transcript_full.jsonl", response(1))
        try write(logs(first, "a") + "transcript.jsonl", response(2))
        try write(logs(first, "a") + "chunks/transcript/0.jsonl", response(900))
        try write(logs(first, "a") + "transcript_full.jsonl", "")
        try write(logs(".t3/userdata/providers/other/a/antigravity-acp", "ignore") + "transcript.jsonl", response(900))
        XCTAssertEqual(CacheVerification.Totals(source.scan(cache: &cache).buckets).counts.total, 23)
        try restart()
        try write(logs(first, "a") + "transcript_full.jsonl", response(2) + response(3))
        let latest = try write(logs(second, "b") + "transcript_full.jsonl", response(4))
        let date = Date(timeIntervalSinceNow: 30)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: latest.path)
        let result = source.scan(cache: &cache)
        XCTAssertEqual(result.files, 3)
        XCTAssertEqual(Set(result.buckets.map(\.tool)), ["Antigravity"])
        XCTAssertEqual(CacheVerification.Totals(result.buckets).counts, TokenCounts(input: 10, output: 12, cacheRead: 28))
        XCTAssertEqual(SessionIndex(existingEntriesIn: cache).files.count, 3)
        XCTAssertEqual(try XCTUnwrap(ActivityDetector.antigravityMtime(paths: paths)).timeIntervalSince(date), 0, accuracy: 0.01)
        XCTAssertTrue(paths.watchDirectories.contains(root.path + "/.t3/userdata/providers/antigravity"))
        try restart()
        XCTAssertEqual(source.scan(cache: &cache).buckets, result.buckets)
        XCTAssertFalse(cache.dirty)
    }

    func testMirroredConversationsAndLinkedProfilesCountOnce() throws {
        try write(logs(first, "same") + "transcript_full.jsonl", response(11))
        try write(logs(native, "same") + "transcript.jsonl", response(9))
        try write(logs(second, "different") + "transcript_full.jsonl", response(11))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".t3/userdata/providers/antigravity/link"),
                                                  withDestinationURL: root.appendingPathComponent(".t3/userdata/providers/antigravity/a"))
        XCTAssertEqual(paths.antigravityBases.count, 3)
        let result = AntigravitySource(paths: paths).scan(cache: &cache)
        XCTAssertEqual(result.files, 2)
        XCTAssertEqual(CacheVerification.Totals(result.buckets).counts.total, 42)
    }

    func testIdleACPAndQuotaRefreshAreNotActiveTasks() {
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["/bin/agy", "acp", "--gemini-dir", "demo"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "usage", "--json"]))
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["agy", "-p", "usage"]))
    }

    func testNewerMigratedTranscriptCanOutgrowOldFullLog() throws {
        let source = AntigravitySource(paths: paths)
        try write(logs(native, "migrated") + "transcript_full.jsonl", response(11))
        XCTAssertEqual(CacheVerification.Totals(source.scan(cache: &cache).buckets).requests, 1)
        try restart()
        try write(logs(first, "migrated") + "transcript.jsonl", response(11) + response(22))
        let result = source.scan(cache: &cache)
        XCTAssertEqual(CacheVerification.Totals(result.buckets).counts.total, 53)
        XCTAssertEqual(SessionIndex(existingEntriesIn: cache).files.count, 1)
        try restart()
        XCTAssertEqual(result.buckets, source.scan(cache: &cache).buckets)
        XCTAssertFalse(cache.dirty)
    }

    func testActiveACPDatabaseCanPrecedeFirstBillableLog() throws {
        try write(first + "/conversations/session.db-wal", "")
        XCTAssertNotNil(ActivityDetector.antigravityMtime(paths: paths))
        XCTAssertEqual(AntigravitySource(paths: paths).scan(cache: &cache).files, 0)
    }

    private func sample(_ id: String, input: Int = 100, at time: String = "00:00:05") -> String {
        """
        {"type":"session_meta","payload":{"id":"thread"}}
        {"type":"turn_context","payload":{"model":"gpt-5-mini"}}
        {"timestamp":"2026-12-09T\(time)Z","type":"token_usage_record","payload":{"response_id":"\(id)","usage":{"input_tokens":\(input),"cached_input_tokens":40,"output_tokens":5}}}

        """
    }

    func testCodexSamplesBackfillWithoutRepeatingNativeResponsesOrShadowCopies() throws {
        let ledger = #"{"type":"token_usage_record","payload":{"response_id":"native","usage":{"input_tokens":50,"cached_input_tokens":40,"output_tokens":5}}}"# + "\n"
        try write(log, meta + ledger + token)
        XCTAssertEqual(CacheVerification.Totals(codex.scan(cache: &cache).buckets).requests, 1)
        try restart()
        let data = sample("native", input: 50) + sample("same-timestamp", input: 50, at: "00:00:00") + sample("new")
        try write(samples + "/a/thread.jsonl", data)
        try write(samples + "/b/thread.jsonl", sample("new") + sample("other", input: 300000))
        try write(".t3/userdata/providers/codex/other/shadow/sessions/rollout.jsonl", meta + token)
        let result = codex.scan(cache: &cache)
        XCTAssertEqual(result.files, 3)
        XCTAssertEqual(Set(result.buckets.map(\.tool)), ["Codex"])
        XCTAssertEqual(Set(result.buckets.map(\.project)), ["ProjectA"])
        XCTAssertEqual(CacheVerification.Totals(result.buckets).requests, 4)
        XCTAssertEqual(CacheVerification.Totals(result.buckets).counts, TokenCounts(input: 300040, output: 20, cacheRead: 160))
        XCTAssertEqual(result.buckets.filter(\.longContext).count, 1)
        try restart()
        XCTAssertEqual(Set(codex.scan(cache: &cache).buckets), Set(result.buckets))
        XCTAssertFalse(cache.dirty)
        XCTAssertTrue(CacheVerification(cache: cache, quietSeconds: 0).differences.isEmpty)
    }

    func testCodexSamplesMergeWhenNativeLogArrivesAndWhenItGrows() throws {
        let samplePath = samples + "/a/thread.jsonl"
        try write(samplePath, sample("unique") + sample("later") + sample("bad", input: 10))
        let initial = codex.scan(cache: &cache)
        XCTAssertEqual(CacheVerification.Totals(initial.buckets).requests, 2)
        XCTAssertEqual(initial.buckets.first?.project, "-")
        try restart()
        let file = try write(log, meta + token)
        let after = codex.scan(cache: &cache)
        XCTAssertEqual(Set(after.buckets.map(\.project)), ["ProjectA"])
        XCTAssertEqual(CacheVerification.Totals(after.buckets).requests, 3)
        try restart()
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        let appended = #"{"type":"token_usage_record","payload":{"response_id":"later","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":5}}}"# + "\n"
        try handle.write(contentsOf: Data(appended.utf8))
        // 只有请求编号落盘，尚未写入 token_count，不能提前抵消 T3 的真实消耗。
        XCTAssertEqual(CacheVerification.Totals(codex.scan(cache: &cache).buckets), .init(after.buckets))
        try restart()
        let counted = token.replacingOccurrences(of: "tokens\":50", with: "tokens\":100")
        try handle.write(contentsOf: Data(counted.utf8))
        try handle.close()
        let actual = codex.scan(cache: &cache)
        var fresh = ScanCache()
        XCTAssertEqual(Set(actual.buckets), Set(codex.scan(cache: &fresh).buckets))
        XCTAssertEqual(CacheVerification.Totals(actual.buckets).requests, 3)
        let path = try XCTUnwrap(actual.sessionPaths.first { $0.hasSuffix("/" + samplePath) })
        XCTAssertEqual(cache.entries[path]?.threadID, "thread")
        XCTAssertEqual(cache.entries[path]?.buckets.first?.requests, 1)
    }

    func testOneAnonymousNativeEventOnlyCancelsOneSampleAcrossAppendAndRestart() throws {
        try write(log, meta + token)
        let same = sample("first", input: 50, at: "00:00:00")
        let next = sample("second", input: 50, at: "00:00:00")
        let url = try write(samples + "/a/thread.jsonl", same + next.dropLast(15))
        XCTAssertEqual(CacheVerification.Totals(codex.scan(cache: &cache).buckets).requests, 1)
        try restart()
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(next.suffix(15).utf8))
        try handle.close()
        let result = codex.scan(cache: &cache)
        XCTAssertEqual(CacheVerification.Totals(result.buckets).requests, 2)
        XCTAssertEqual(CacheVerification.Totals(result.buckets).counts.total, 110)
        var cold = ScanCache()
        XCTAssertEqual(Set(result.buckets), Set(codex.scan(cache: &cold).buckets))
    }
}
#endif
