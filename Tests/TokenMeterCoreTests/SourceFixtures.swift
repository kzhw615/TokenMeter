import XCTest
import SQLite3
@testable import TokenMeterCore

/// 四个没被覆盖的数据源补 fixture 测试：直接构造最小数据库，喂给解析器。
/// 这类解析逻辑最容易因为上游改表结构/字段而**静默出错**（不是崩溃，是数字悄悄变 0），
/// 所以只要有样本就能兜住。
final class SourceFixtures: XCTestCase {
    private var tmp = ""

    override func setUp() {
        super.setUp()
        tmp = NSTemporaryDirectory() + "tmfix-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
        super.tearDown()
    }

    /// 用 sqlite3 建库并执行若干语句
    private func makeDB(_ name: String, _ statements: [String]) -> String {
        let path = tmp + "/" + name
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        for sql in statements {
            var err: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
                let msg = err.map { String(cString: $0) } ?? "?"
                XCTFail("SQL 失败: \(msg) — \(sql)")
                sqlite3_free(err)
            }
        }
        return path
    }

    func testDroidWalksMixedSuffixesInOrderAndRespectsCutoff() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: tmp + "/nested", withIntermediateDirectories: true)
        let json = #"{"usage":{"input_tokens":7,"output_tokens":3},"ts":1794156000}"#
        let old = tmp + "/nested/a.json"
        let new = tmp + "/z.jsonl"
        for path in [old, new, tmp + "/ignore.json.bak"] {
            try json.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let suffixes = [".jsonl", ".json"]
        XCTAssertEqual(SourcePaths.files(under: tmp, suffixes: suffixes), [new, old])
        XCTAssertEqual(SourcePaths.files(under: tmp, suffixes: ["json", ".json", ".json"]), [old, old, old])
        let droid = JsonlUsageSource(id: "droid", displayName: "Droid", dirs: [tmp], suffixes: suffixes)
        var cache = ScanCache()
        let full = droid.scan(cache: &cache)
        XCTAssertEqual(full.files, 2)
        XCTAssertEqual(CacheVerification.Totals(full.buckets).counts.total, 20)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: old)
        let cutoff = SourcePaths.recentOnlyCutoff
        defer { SourcePaths.recentOnlyCutoff = cutoff }
        SourcePaths.recentOnlyCutoff = Date(timeIntervalSince1970: 2)
        XCTAssertEqual(droid.scan(cache: &cache).files, 1)
    }

    // MARK: Hermes（session_model_usage + sessions）

    func testHermesFixture() {
        let db = makeDB("hermes.db", [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, git_repo_root TEXT);",
            "CREATE TABLE session_model_usage (session_id TEXT, model TEXT, input_tokens INT, output_tokens INT, cache_read_tokens INT, cache_write_tokens INT, last_seen REAL);",
            "INSERT INTO sessions VALUES ('s1', '/Users/x/Projects/demo-app', NULL);",
            "INSERT INTO session_model_usage VALUES ('s1','gpt-6.1-sol',1000,200,3000,100,1794156000);",
        ])
        let b = HermesSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].model, "gpt-6.1-sol")
        XCTAssertEqual(b[0].tool, "Hermes")
        XCTAssertEqual(b[0].counts.input, 1000)
        XCTAssertEqual(b[0].counts.output, 200)
        XCTAssertEqual(b[0].counts.cacheRead, 3000)
        XCTAssertEqual(b[0].counts.cacheWrite, 100)
        XCTAssertEqual(b[0].project, "demo-app", "项目应取 cwd 的最后一段")
    }

    func testHermesProfileCwdUsesProfileName() {
        try? FileManager.default.createDirectory(atPath: tmp + "/profiles/yinshipin-zhuanlu",
                                                 withIntermediateDirectories: true)
        let db = makeDB("profiles/yinshipin-zhuanlu/state.db", [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, git_repo_root TEXT);",
            "CREATE TABLE session_model_usage (session_id TEXT, model TEXT, input_tokens INT, output_tokens INT, cache_read_tokens INT, cache_write_tokens INT, last_seen REAL);",
            "INSERT INTO sessions VALUES ('s1', '/Users/x/.hermes/profiles/yinshipin-zhuanlu', NULL);",
            "INSERT INTO session_model_usage VALUES ('s1','gpt-6.1-sol',1000,200,0,0,1794156000);",
        ])
        let b = HermesSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.first?.project, "yinshipin-zhuanlu", "profile 目录的 cwd 用 profile 名当项目")
        XCTAssertNil(b.first?.unassigned)
    }

    func testHermesHomeCwdIsClassifiedAsHomeReason() {
        let db = makeDB("hermes-home.db", [
            "CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, git_repo_root TEXT);",
            "CREATE TABLE session_model_usage (session_id TEXT, model TEXT, input_tokens INT, output_tokens INT, cache_read_tokens INT, cache_write_tokens INT, last_seen REAL);",
            "INSERT INTO sessions VALUES ('s1', '" + NSHomeDirectory() + "', NULL);",
            "INSERT INTO session_model_usage VALUES ('s1','gpt-6.1-sol',1000,200,0,0,1794156000);",
        ])
        let b = HermesSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.first?.project, "-")
        if NSHomeDirectory().hasPrefix("/tmp") || NSHomeDirectory().hasPrefix("/private") {
            // 隔离 HOME 测试里 home 在临时目录下，会先被判为临时目录
            XCTAssertEqual(b.first?.unassigned, .ephemeral)
        } else {
            XCTAssertEqual(b.first?.unassigned, .home)
        }
    }

    // MARK: ZCode（model_usage + session），reasoning 计入 output

    func testZCodeFixture() {
        let db = makeDB("zcode.db", [
            "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, path TEXT);",
            "CREATE TABLE model_usage (session_id TEXT, model_id TEXT, started_at INT, input_tokens INT, output_tokens INT, reasoning_tokens INT, cache_creation_input_tokens INT, cache_read_input_tokens INT);",
            "INSERT INTO session VALUES ('s1', '/Users/x/work/shop', NULL);",
            "INSERT INTO model_usage VALUES ('s1','qwen3.8-max',1794156000000,500,60,40,10,900);",
        ])
        let b = ZCodeSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].model, "qwen3.8-max")
        XCTAssertEqual(b[0].tool, "ZCode")
        // reasoning 与 output 合并
        XCTAssertEqual(b[0].counts.output, 100)
        XCTAssertEqual(b[0].counts.cacheRead, 900)
        XCTAssertEqual(b[0].counts.cacheWrite, 10)
        XCTAssertEqual(b[0].project, "shop")
    }

    // MARK: OpenCode（用量藏在 data JSON 里）

    func testOpenCodeFixture() {
        let json = #"{"model":{"id":"deepseek-v4.1-flash","providerID":"opencode-go"},"tokens":{"input":800,"output":120,"reasoning":30,"cache":{"read":2000,"write":0}},"time":{"created":1794156000000}}"#
        // 新 schema：session_message.data 是 JSON，session_v2.directory 给项目归属
        let db = makeDB("opencode.db", [
            "CREATE TABLE session_v2 (id TEXT PRIMARY KEY, directory TEXT);",
            "CREATE TABLE session_message (session_id TEXT, type TEXT, data TEXT);",
            "INSERT INTO session_v2 VALUES ('s1', '/Users/x/projects/notes-bot');",
            "INSERT INTO session_message VALUES ('s1','assistant','\(json.replaceQuote)');",
        ])
        let b = OpenCodeSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].model, "deepseek-v4.1-flash")
        XCTAssertEqual(b[0].provider, "opencode-go")
        XCTAssertEqual(b[0].counts.input, 800)
        XCTAssertEqual(b[0].counts.output, 150, "reasoning 要并入 output")
        XCTAssertEqual(b[0].counts.cacheRead, 2000)
        XCTAssertEqual(b[0].project, "notes-bot")
    }

    func testOpenCodeOldSchemaProviderID() {
        let json = #"{"modelID":"deepseek-v4.1-flash","providerID":"opencode-go","tokens":{"input":100,"output":20,"reasoning":0,"cache":{"read":0,"write":0}},"time":{"created":1794156000000}}"#
        let db = makeDB("opencode-old.db", [
            "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT);",
            "CREATE TABLE message (session_id TEXT, data TEXT);",
            "CREATE TABLE session_message (session_id TEXT, type TEXT, data TEXT);",
            "INSERT INTO session VALUES ('s1', '/Users/x/projects/notes-bot');",
            "INSERT INTO message VALUES ('s1','\(json.replaceQuote)');",
        ])
        let b = OpenCodeSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].model, "deepseek-v4.1-flash")
        XCTAssertEqual(b[0].provider, "opencode-go")
        XCTAssertEqual(b[0].counts, TokenCounts(input: 100, output: 20, cacheRead: 0, cacheWrite: 0))
    }

    func testQoderSkipsNoiseBeforeDecoding() {
        let db = makeDB("qoder-mixed.sqlite", [
            "CREATE TABLE chat_sessions (session_id TEXT PRIMARY KEY, cwd TEXT, model TEXT)",
            "CREATE TABLE chat_session_messages (session_id TEXT, role TEXT, payload_json, created_at INTEGER)",
            "INSERT INTO chat_sessions VALUES ('s','/Users/example/demo','fixture')",
            "CREATE INDEX by_role_time ON chat_session_messages(role, created_at DESC) WHERE instr(payload_json,'token') > 0",
            """
            INSERT INTO chat_session_messages VALUES
              ('missing','assistant','{"usage":{"input_tokens":5}}',1794155999000),
              ('s','assistant',NULL,1794156000000),
              ('s','assistant','{"text":"not a token count"}',1794156000000),
              ('s','assistant','{"text":"无用量"}',1794156000000),
              ('s','user','{"usage":{"input_tokens":999}}',1794156000000),
              ('s','assistant','{"metadata":{"usage":{"input_tokens":12}}}',1794156000000),
              ('s','assistant',CAST('{"parts":[{"usage":{"output_tokens":4}}]}' AS BLOB),1794156000000)
            """
        ])
        let buckets = QoderSource().parseForTest(dbPath: db)
        XCTAssertEqual(buckets.count, 2)
        XCTAssertEqual(buckets.first { $0.model == "unknown" }?.counts.input, 5)
        let demo = buckets.first { $0.model == "fixture" }
        XCTAssertEqual(demo?.project, "demo")
        XCTAssertEqual(demo?.requests, 2)
        XCTAssertEqual(demo?.counts, TokenCounts(input: 12, output: 4))
    }

    // MARK: Qoder（Electron schema：主库 main.sqlite）

    /// 新版 Qoder 把聊天记录存在 chat_session_messages.payload_json 里。
    /// 目前它还不写 token 用量，所以这里的样本是「如果有 usage 就能读出来」的契约测试。
    func testQoderElectronFixture() {
        let withUsage = #"{"payloadJsonPlaceholder":1,"usage":{"input_tokens":900,"output_tokens":100,"cache_read_input_tokens":2500}}"#
        let withoutUsage = #"{"parts":[{"type":"text","text":"只是文本，没有用量"}]}"#
        let db = makeDB("qoder-main.sqlite", [
            "CREATE TABLE chat_sessions (session_id TEXT PRIMARY KEY, cwd TEXT, model TEXT);",
            "CREATE TABLE chat_session_messages (session_id TEXT, message_id TEXT, payload_json TEXT, role TEXT, created_at INTEGER);",
            "INSERT INTO chat_sessions VALUES ('s1','/Users/x/Projects/qoder-demo','gpt-6.1-sol');",
            "INSERT INTO chat_session_messages VALUES ('s1','m1','\(withUsage.replaceQuote)','assistant',1794156000000);",
            "INSERT INTO chat_session_messages VALUES ('s1','m2','\(withoutUsage.replaceQuote)','assistant',1794156100000);",
        ])
        let b = QoderSource().parseForTest(dbPath: db)
        XCTAssertEqual(b.count, 1, "只有含 usage 的消息会成桶")
        XCTAssertEqual(b[0].tool, "Qoder")
        XCTAssertEqual(b[0].counts.input, 900)
        XCTAssertEqual(b[0].counts.output, 100)
        XCTAssertEqual(b[0].counts.cacheRead, 2500)
        XCTAssertEqual(b[0].model, "gpt-6.1-sol", "模型优先取 payload，没有就用会话的 model")
        XCTAssertEqual(b[0].project, "qoder-demo")
    }

    func testAntigravityEmptyWorkspaceStillAllowsProjectInheritance() {
        _ = makeDB("conversation_summaries.db", [
            "CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, project_id TEXT)",
            """
            INSERT INTO conversation_summaries VALUES
              ('missing',NULL,'p'),
              ('empty','','p'),
              ('array','[]','p'),
              ('spaced','[ ]','p'),
              ('unicode','["file:///Users/example/中文工作区"]','other'),
              ('named','["file:///Users/example/Named"]','p')
            """
        ])
        let projects = AntigravitySource.projectMap(base: tmp)
        XCTAssertEqual(projects["unicode"]?.name, "中文工作区")
        for id in ["missing", "empty", "array", "spaced", "named"] {
            XCTAssertEqual(projects[id]?.name, "Named")
        }
    }

    // MARK: Antigravity（~/\.gemini/antigravity*/brain/*/.system_generated/logs/*.jsonl）

    func testAntigravitySkipsNoiseAndReadsSplitAndUnterminatedUsage() throws {
        let path = tmp + "/mixed.jsonl"
        let noise = #"{"type":"USER_INPUT","input_tokens":900,"text":"无用量"}"#
        let partial = #"{"type":"PLANNER_RESPONSE","output_tokens":900}"#
        let payload = String(repeating: "工具输出", count: 92_000)
        let response = """
        {"value":"\(payload)","type":"PLANNER_RESPONSE","input_tokens":5,"output_tokens":7,"cache_write_tokens":9,"model":"测试"}
        """
        let combining = """
        {"type":"USER_INPUT","text":"PLANNER_RESPONSE\u{0301}","input_tokens":999}
        """
        try [noise, partial, combining, response, response].joined(separator: "\r\n").write(
            toFile: path, atomically: true, encoding: .utf8)
        let buckets = AntigravitySource().parseForTest(path: path)
        XCTAssertEqual(buckets.first?.model, "测试")
        XCTAssertEqual(CacheVerification.Totals(buckets).requests, 2)
        XCTAssertEqual(CacheVerification.Totals(buckets).counts, TokenCounts(input: 10, output: 14, cacheWrite: 18))
    }

    func testAntigravityTranscriptFixture() {
        let conv = "11111111-2222-3333-4444-555555555555"
        let logsDir = tmp + "/antigravity/brain/\(conv)/.system_generated/logs"
        try! FileManager.default.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
        let ok = #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-21T18:01:48Z","model":"gemini-4-neon-xhigh","input_tokens":23720,"cache_read_tokens":23117,"output_tokens":319}"#
        let userLine = #"{"step_index":1,"source":"USER","type":"USER_INPUT","status":"DONE","created_at":"2026-11-21T18:00:00Z","content":"hi"}"#
        // chunks/ 下是切片，不能被重复统计（本测试刻意放一份看解析器是否只读 transcript）
        let chunks = tmp + "/antigravity/brain/\(conv)/.system_generated/logs/chunks/transcript/00000000.jsonl"
        try! ok.write(toFile: logsDir + "/transcript_full.jsonl", atomically: true, encoding: .utf8)
        try? FileManager.default.createDirectory(atPath: (chunks as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try! ok.write(toFile: chunks, atomically: true, encoding: .utf8)
        try! userLine.write(toFile: logsDir + "/transcript.jsonl", atomically: true, encoding: .utf8)

        // 项目归属：conversation_summaries.workspace_uris
        let dbPath = tmp + "/antigravity/conversation_summaries.db"
        let browserConv = "99999999-8888-7777-6666-555555555555"
        let siblingConv = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        let inheritConv = "12121212-3434-5656-7878-909090909090"
        let db = makeDB("antigravity/conversation_summaries.db", [
            "CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, step_count INTEGER, agent_name TEXT, project_id TEXT);",
            "INSERT INTO conversation_summaries VALUES ('\(conv)','t','[\"file:///Users/x/Projects/antigravity-demo\"]',0,'','p1');",
            // 浏览器 agent 会话：没有 workspace_uris，但 agent_name=browser，应归到「浏览器会话」
            "INSERT INTO conversation_summaries VALUES ('\(browserConv)','b','[]',0,'browser','p2');",
            // 同项目但没记 agent 的姊妹会话：整项目只有浏览器会话，也应归到「浏览器会话」
            "INSERT INTO conversation_summaries VALUES ('\(siblingConv)','s','[]',0,'','p2');",
            // 同项目里有会话带 workspace：没 workspace 的这条继承项目名
            "INSERT INTO conversation_summaries VALUES ('\(inheritConv)','i','[]',0,'','p1');",
        ])
        XCTAssertEqual(db, dbPath)

        let files = AntigravitySource.transcriptFiles(base: tmp + "/antigravity")
        XCTAssertEqual(files.count, 1, "每个会话只应取一个 transcript，不能把 chunks 也算进来")
        let projects = AntigravitySource.projectMap(base: tmp + "/antigravity")
        XCTAssertEqual(projects[conv]?.name, "antigravity-demo")
        XCTAssertEqual(projects[browserConv]?.name, "浏览器会话", "浏览器会话没有 workspace，但不应算未归属")
        XCTAssertEqual(projects[siblingConv]?.name, "浏览器会话", "同一项目的姊妹会话同样归到浏览器会话")
        XCTAssertEqual(projects[inheritConv]?.name, "antigravity-demo", "同项目有 workspace 的会话时，空的应继承项目名")

        let b = AntigravitySource().parseForTest(path: files[0], projects: projects)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].tool, "Antigravity")
        XCTAssertEqual(b[0].model, "gemini-4-neon-xhigh")
        XCTAssertEqual(b[0].counts.input, 23720)
        XCTAssertEqual(b[0].counts.cacheRead, 23117)
        XCTAssertEqual(b[0].counts.output, 319)
        XCTAssertEqual(b[0].project, "antigravity-demo")
        XCTAssertEqual(b[0].day, DayKey.key(for: AntigravitySource.parseISO("2026-11-21T18:01:48Z")!))
    }

    func testAntigravityEmptyCacheStillTracksFilesAndCanProvideNames() throws {
        let fm = FileManager.default
        let root = tmp + "/.gemini/"
        func log(_ base: String, _ id: String, _ text: String) throws -> String {
            let dir = root + base + "/brain/" + id + "/.system_generated/logs"
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let path = dir + "/transcript.jsonl"
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            return path
        }
        let empty = try log("antigravity", "noise", "{}\n")
        _ = makeDB(".gemini/antigravity/conversation_summaries.db", [
            "CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT)",
            #"INSERT INTO conversation_summaries VALUES ('used','["file:///Users/example/Borrowed"]')"#,
            #"INSERT INTO conversation_summaries VALUES ('noise','["file:///Users/example/NowUsed"]')"#
        ])
        let source = AntigravitySource(paths: AgentLogPaths(home: tmp))
        var cache = ScanCache()
        let previous = ScanProgressReporter.current
        defer { ScanProgressReporter.current = previous }
        let progress = ScanProgress()
        ScanProgressReporter.current = progress
        for _ in 0..<2 {
            progress.start(total: 1)
            let result = source.scan(cache: &cache)
            XCTAssertTrue(result.buckets.isEmpty)
            XCTAssertEqual(result.sessionPaths, [empty])
            XCTAssertEqual(result.files, 1)
            XCTAssertEqual(progress.done, 1)
        }
        let usage = #"{"type":"PLANNER_RESPONSE","input_tokens":123}"#
        let used = try log("antigravity-acp", "used", usage)
        progress.start(total: 2)
        let mixed = source.scan(cache: &cache)
        XCTAssertEqual(Set(mixed.sessionPaths), [empty, used])
        XCTAssertEqual(mixed.buckets.map(\.project), ["Borrowed"])
        XCTAssertEqual(progress.done, 2)
        try ("{}\n" + usage).write(toFile: empty, atomically: true, encoding: .utf8)
        progress.start(total: 2)
        let changed = source.scan(cache: &cache)
        XCTAssertEqual(changed.buckets.map(\.project).sorted(), ["Borrowed", "NowUsed"])
        XCTAssertEqual(progress.done, 2)
    }

    func testAntigravityCanBorrowMappingFromProfileWithoutTranscripts() throws {
        let native = "/.gemini/antigravity"
        let fm = FileManager.default
        try fm.createDirectory(atPath: tmp + native + "/brain", withIntermediateDirectories: true)
        _ = makeDB(".gemini/antigravity/conversation_summaries.db", [
            "CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT)",
            #"INSERT INTO conversation_summaries VALUES ('shared','["file:///Users/example/FromNative"]')"#
        ])
        let source = AntigravitySource(paths: AgentLogPaths(home: tmp))
        var cache = ScanCache()
        XCTAssertEqual(source.scan(cache: &cache).files, 0)

        let logs = tmp + "/.gemini/antigravity-acp/brain/shared/.system_generated/logs"
        try fm.createDirectory(atPath: logs, withIntermediateDirectories: true)
        try #"{"type":"PLANNER_RESPONSE","input_tokens":12}"#.write(
            toFile: logs + "/transcript.jsonl", atomically: true, encoding: .utf8)
        let previous = SourcePaths.recentOnlyCutoff
        defer { SourcePaths.recentOnlyCutoff = previous }
        SourcePaths.recentOnlyCutoff = .distantFuture
        XCTAssertEqual(source.scan(cache: &cache).files, 0)
        SourcePaths.recentOnlyCutoff = nil
        let result = source.scan(cache: &cache)
        XCTAssertEqual(result.files, 1)
        XCTAssertEqual(result.buckets.first?.project, "FromNative")
        XCTAssertEqual(result.buckets.first?.counts.input, 12)
        _ = makeDB(".gemini/antigravity/conversation_summaries.db", [
            #"UPDATE conversation_summaries SET workspace_uris = '["file:///Users/example/Renamed"]'"#
        ])
        XCTAssertEqual(source.scan(cache: &cache).buckets.first?.project, "Renamed")
    }

    /// 空表不应该崩，也不该造出假数据
    func testEmptyDatabasesAreSafe() {
        let db = makeDB("empty.db", [
            "CREATE TABLE session_v2 (id TEXT PRIMARY KEY, directory TEXT);",
            "CREATE TABLE session_message (session_id TEXT, type TEXT, data TEXT);",
        ])
        XCTAssertTrue(OpenCodeSource().parseForTest(dbPath: db).isEmpty)
        XCTAssertTrue(ZCodeSource().parseForTest(dbPath: db).isEmpty)
        XCTAssertTrue(HermesSource().parseForTest(dbPath: db).isEmpty)
    }

    /// 空 Electron main.sqlite 首次扫描后应写入 6 小时探针标记，文件再变也短期内跳过
    func testQoderProbeMarkerWrittenOnEmptyElectronDB() throws {
        let withoutUsage = #"{"parts":[{"type":"text","text":"只是文本，没有用量"}]}"#
        let db = makeDB("main.sqlite", [
            "CREATE TABLE chat_sessions (session_id TEXT PRIMARY KEY, cwd TEXT, model TEXT);",
            "CREATE TABLE chat_session_messages (session_id TEXT, message_id TEXT, payload_json TEXT, role TEXT, created_at INTEGER);",
            "INSERT INTO chat_sessions VALUES ('s1','/Users/x/Projects/qoder-demo','gpt-6.1-sol');",
            "INSERT INTO chat_session_messages VALUES ('s1','m1','\(withoutUsage.replaceQuote)','assistant',1794156100000);",
        ])
        let src = QoderSource(dbPaths: [db])
        var cache = ScanCache()
        let r1 = src.scan(cache: &cache)
        XCTAssertTrue(r1.buckets.isEmpty)
        XCTAssertEqual(r1.note, "该版本 Qoder 未在本地记录 token 用量")
        let probeKey = "__probe:qoder-electron:\(db)"
        XCTAssertNotNil(cache.threadModels?[probeKey], "空 Electron 库应写入探针时间戳")

        // 模拟库文件指纹变化（如 mtime 改变），在 6 小时窗口内应直接命中探针跳过解析
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: db)
        let r2 = src.scan(cache: &cache)
        XCTAssertTrue(r2.buckets.isEmpty)
        XCTAssertEqual(r2.note, "该版本 Qoder 未在本地记录 token 用量")
    }
}

private extension String {
    var replaceQuote: String { replacingOccurrences(of: "'", with: "''") }
}
