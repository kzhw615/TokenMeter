import XCTest
@testable import TokenMeterCore

/// oh-my-pi 之后新增的 CodeBuddy Code CLI 数据源，以及项目名路径解析的回归测试。
final class CodeBuddySourceTests: XCTestCase {
    private var tmp = ""

    override func setUp() {
        super.setUp()
        tmp = NSTemporaryDirectory() + "tmcb-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
        super.tearDown()
    }

    private func write(_ path: String, _ content: String) {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try! content.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// 生成一条 span_end(generation) 行：toolOutput 是模型原始响应（含 usage 缓存明细）
    private func generationLine(spanId: String, model: String, input: Int, output: Int, cached: Int,
                                endedAt: String, startedAt: String = "2026-12-19T09:16:24.076Z",
                                includeUsage: Bool = true) -> String {
        var usage: [String: Any] = [
            "prompt_tokens": input, "completion_tokens": output, "total_tokens": input + output,
            "completion_tokens_details": ["reasoning_tokens": 7],
        ]
        if includeUsage {
            usage["prompt_tokens_details"] = ["accepted_prediction_tokens": 0, "cached_tokens": cached]
        }
        let response: [[String: Any]] = [["id": "chatcmpl-x", "model": model,
                                          "object": "chat.completion", "usage": usage]]
        let toolOutput = String(decoding: try! JSONSerialization.data(withJSONObject: response), as: UTF8.self)
        let span: [String: Any] = ["traceId": "trace_aaa", "spanId": spanId, "type": "generation",
                                   "name": "generation(\(model))", "model": model,
                                   "startedAt": startedAt, "endedAt": endedAt,
                                   "inputTokens": input, "outputTokens": output,
                                   "status": "ok", "toolOutput": toolOutput]
        return String(decoding: try! JSONSerialization.data(withJSONObject: ["type": "span_end", "span": span]),
                      as: UTF8.self)
    }

    private func traceStartLine(sessionId: String, startedAt: String = "2026-12-19T09:16:24.053Z") -> String {
        let obj: [String: Any] = ["type": "trace_start", "trace": [
            "traceId": "trace_aaa", "name": "Agent workflow", "workerPid": 34620,
            "agent": ["kind": "main", "name": "cli", "sessionId": sessionId, "purpose": "conversation"],
            "startedAt": startedAt, "status": "running", "totalTokens": 0, "metadata": [:] as [String: Any],
        ]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    /// 主解析：generation span 计费（inputTokens 含 cached → 扣出 cacheRead），
    /// function/agent span 不计；项目从日志首行 Workspace Path 映射；同小时同模型合并。
    func testCodeBuddyGenerationUsageAndProject() {
        let root = tmp + "/cb"
        let sid = "01a28d96-8497-7e71-960e-16f5b8c4dcee"
        let trace = root + "/traces/34620/trace_461f7f7009ce4befaeacc8502f9fabe5.jsonl"
        let lines = [
            traceStartLine(sessionId: sid),
            // function span（Bash）没有 token 字段，不应计入
            #"{"type":"span_end","span":{"traceId":"trace_aaa","spanId":"span_fn","type":"function","name":"Bash","toolOutput":"ok"}}"#,
            // 第一次生成：inputTokens 8331 里含 8320 cached
            generationLine(spanId: "span_g1", model: "hy4flash-free", input: 8331, output: 1011,
                           cached: 8320, endedAt: "2026-12-19T09:16:29.944Z"),
            // 重复 spanId（流式补写）只能算一次
            generationLine(spanId: "span_g1", model: "hy4flash-free", input: 8331, output: 1011,
                           cached: 8320, endedAt: "2026-12-19T09:16:29.944Z"),
            // 第二次生成：无缓存命中（cached 0）
            generationLine(spanId: "span_g2", model: "hy4flash-free", input: 8000, output: 200,
                           cached: 0, endedAt: "2026-12-19T09:16:55.000Z"),
            // 0 token 不产生桶
            generationLine(spanId: "span_g3", model: "hy4flash-free", input: 0, output: 0,
                           cached: 0, endedAt: "2026-12-19T09:16:56.000Z", includeUsage: false),
            #"{"type":"trace_end","trace":{"traceId":"trace_aaa","status":"ok","totalTokens":17542}}"#,
        ]
        write(trace, lines.joined(separator: "\n") + "\n")
        write(root + "/logs/2026-12-19/公众号自动发布__1b5b666796451b405041507710665790.log",
              "Workspace Path: /Users/kzhw/Documents/公众号自动发布\n"
              + "[12/19/2026, 5:16:21 PM.527] [Info] [pid=34620] [ModelTrace] session=\(sid) startupModel=hy4flash-free\n")

        let src = CodeBuddySource(root: root)
        let b = src.parseFile(path: trace)
        XCTAssertEqual(b.count, 1, "同小时同模型应合并成一个桶")
        let bucket = b[0]
        XCTAssertEqual(bucket.tool, "CodeBuddy")
        XCTAssertEqual(bucket.model, "hy4flash-free")
        XCTAssertEqual(bucket.project, "公众号自动发布", "项目来自日志首行 Workspace Path")
        XCTAssertEqual(bucket.counts.input, (8331 - 8320) + 8000, "inputTokens 含 cached，必须扣出来")
        XCTAssertEqual(bucket.counts.cacheRead, 8320)
        XCTAssertEqual(bucket.counts.output, 1011 + 200, "outputTokens 已含 reasoning，不重复加")
        XCTAssertEqual(bucket.counts.cacheWrite, 0)
        XCTAssertEqual(bucket.requests, 2, "重复 spanId 去重；0 token 跳过")
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(bucket.day, DayKey.key(for: iso.date(from: "2026-12-19T09:16:29.944Z")!))
    }

    /// 缓存明细缺失（toolOutput 被截断/没有 usage）时退回 inputTokens 原值，总量仍正确
    func testCodeBuddyMissingUsageFallbackAndUnknownProject() {
        let root = tmp + "/cb"
        let trace = root + "/traces/100/trace_deadbeef.jsonl"
        let lines = [
            traceStartLine(sessionId: "sid-unknown"),
            // 无 prompt_tokens_details：cached = 0 → input 不扣
            generationLine(spanId: "span_a", model: "glm-5.1", input: 500, output: 20,
                           cached: 0, endedAt: "2026-12-19T09:16:29.000Z", includeUsage: false),
        ]
        write(trace, lines.joined(separator: "\n") + "\n")
        let b = CodeBuddySource(root: root).parseFile(path: trace)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].project, "-", "找不到对应日志时归未归属")
        XCTAssertEqual(b[0].counts.input, 500)
        XCTAssertEqual(b[0].counts.cacheRead, 0)
        XCTAssertEqual(b[0].counts.output, 20)
    }

    /// 辅助函数：cachedTokens 只取 prompt_tokens_details 里的 cached_tokens；
    /// workspacePath 只认首行 Workspace Path
    func testCodeBuddyHelpers() {
        let raw = #"[{"usage":{"prompt_tokens":8331,"completion_tokens":1011,"prompt_tokens_details":{"accepted_prediction_tokens":0,"cached_tokens":8320},"completion_tokens_details":{"cached_tokens":0}}}]"#
        XCTAssertEqual(CodeBuddySource.cachedTokens(from: ["toolOutput": raw]), 8320)
        XCTAssertEqual(CodeBuddySource.cachedTokens(from: ["toolOutput": #"[{"usage":{"prompt_tokens":5}}]"#]), 0)
        XCTAssertEqual(CodeBuddySource.cachedTokens(from: [:]), 0)

        let log = Data(("Workspace Path: /Users/kzhw/Documents/公众号自动发布\nnoise\n").utf8)
        XCTAssertEqual(CodeBuddySource.workspacePath(fromLogData: log), "/Users/kzhw/Documents/公众号自动发布")
        XCTAssertNil(CodeBuddySource.workspacePath(fromLogData: Data("no header\n".utf8)))
    }

    func testCodeBuddyRegisteredAndInActivitySnapshot() {
        XCTAssertTrue(Aggregator.allSources().contains { $0.id == "codebuddy" && $0.displayName == "CodeBuddy" })
        let snap = ActivityDetector.activitySnapshot()
        XCTAssertTrue(snap.contains { $0.name == "CodeBuddy" }, "活动快照缺少 CodeBuddy")
    }
}

/// 项目名路径解析：hex / UUID 目录、runs 生成目录、临时目录、工具数据目录
final class ProjectNamePathTests: XCTestCase {
    func testAntigravityRunWorkspaceMapsToProject() {
        XCTAssertEqual(
            ProjectName.fromPath("/Users/kzhw/Documents/公众号自动发布/runs/tietu-flow/22695d9ffc58bfe9"),
            "公众号自动发布")
        XCTAssertEqual(
            ProjectName.fromPath("file:///Users/kzhw/Documents/%E5%85%AC%E4%BC%97%E5%8F%B7%E8%87%AA%E5%8A%A8%E5%8F%91%E5%B8%83/runs/tietu-flow/7fcf3f9a555b0336"),
            "公众号自动发布", "file:// 与百分号编码也要还原")
        XCTAssertEqual(ProjectName.fromPath("/Users/kzhw/Documents/公众号自动发布"), "公众号自动发布")
    }

    func testEphemeralAndToolPathsAreUnassigned() {
        XCTAssertEqual(ProjectName.fromPath("/private/var/folders/gp/c12qhwb13q90xb8p8sflmjr40000gn/T/tietu-flow-test-d8nhixt1/21650629357553cd"), "-")
        XCTAssertEqual(ProjectName.fromPath("/private/tmp/workbuddy-cli-login.8qNZ3h"), "-")
        XCTAssertEqual(ProjectName.fromPath("/tmp/foo/bar"), "-")
        XCTAssertEqual(ProjectName.fromPath(NSHomeDirectory()), "-")
        XCTAssertEqual(ProjectName.fromPath("/Users/x/.openmausbot/task-workspaces/edbfa6e3/735964dc/cb93debe99db"), "OpenMausBot 任务", "OpenMausBot 任务工作区归到显式标签，不显示 UUID")
        XCTAssertEqual(ProjectName.fromPath(""), "-")
    }

    func testDshDirectoryDecodeUsesFullPath() {
        // 普通 DSH 项目目录仍取项目名
        XCTAssertEqual(ProjectName.fromDshDir("--Users-kzhw-Documents-deepseek-harness-token~7EDF~8BA1~63D2~4EF6--"), "token统计插件")
        // OpenMausBot 任务工作区：不再把 UUID 尾段当项目名
        XCTAssertEqual(ProjectName.fromDshDir("--Users-kzhw-.openmausbot-task-workspaces-edbfa6e3-f341-4538-9b38-e1d68342556d-735964dc-9b52-455b-8f8d-cb93debe99db--"), "OpenMausBot 任务")
        XCTAssertEqual(ProjectName.fromDshDir("--tmp-acp-probe-1795013388--"), "-")
        XCTAssertEqual(ProjectName.decodeDsh("--Users-kzhw-Documents-deepseek-harness-token~7EDF~8BA1~63D2~4EF6--"), "token统计插件")
    }

    func testGeneratedIDsAndPlainNames() {
        XCTAssertTrue(ProjectName.isGeneratedID("22695d9ffc58bfe9"))
        XCTAssertTrue(ProjectName.isGeneratedID("cb93debe99db"))
        XCTAssertTrue(ProjectName.isGeneratedID("21650629357553cd"))
        XCTAssertTrue(ProjectName.isGeneratedID("1795013388"))
        XCTAssertTrue(ProjectName.isGeneratedID("0123456789abcdef"))
        XCTAssertTrue(ProjectName.isGeneratedID("01a28d96-8497-7e71-960e-16f5b8c4dcee"))
        XCTAssertFalse(ProjectName.isGeneratedID("GEO"))
        XCTAssertFalse(ProjectName.isGeneratedID("d"))
        XCTAssertFalse(ProjectName.isGeneratedID("公众号自动发布"))
        XCTAssertEqual(ProjectName.fromPath("/Users/kzhw/Documents/GEO"), "GEO")
        XCTAssertEqual(ProjectName.fromPath("/Users/kzhw/Nutstore Files/我的笔记-obsidian"), "我的笔记-obsidian")
        // 真正叫 d 的目录保持不变（Codex 历史 cwd）
        XCTAssertEqual(ProjectName.fromPath("/Users/kzhw/Documents/Codex/2026-11-29/d"), "d")
    }

    func testProcessArgumentsReadable() {
        let args = ActivityDetector.processArguments(pid: getpid())
        XCTAssertFalse(args.isEmpty, "应能读到自身进程的命令行参数")
        XCTAssertTrue(args.contains { $0.lowercased().contains("xctest") || $0.lowercased().contains("swift") },
                      "参数里应包含测试可执行文件：\(args.prefix(3))")
        // 不崩即可；结果取决于当前机器上是否真在跑 CLI
        _ = ActivityDetector.runningCLIs()
    }
}
