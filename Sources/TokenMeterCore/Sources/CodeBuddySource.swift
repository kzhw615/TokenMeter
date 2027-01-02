#if os(macOS)
import Foundation

/// CodeBuddy Code CLI（`@tencent-ai/codebuddy-code`，T3 Code 里显示为 Codebuddy Code，
/// 常被叫作 WorkBuddy CLI）。数据在 `~/.codebuddy/traces/<pid>/trace_<traceId>.jsonl`：
///
///   {"type":"trace_start","trace":{"agent":{"sessionId":"…"},"workerPid":34620,"startedAt":"…"}}
///   {"type":"span_end","span":{"type":"generation","model":"hy4flash-free",
///      "startedAt":"2026-12-19T09:16:24.076Z","endedAt":"2026-12-19T09:16:29.944Z",
///      "inputTokens":8331,"outputTokens":1011,
///      "toolOutput":"[{\"usage\":{\"prompt_tokens\":8331,\"completion_tokens\":1011,
///        \"prompt_tokens_details\":{…,\"cached_tokens\":8320},…}}]"}}
///
/// 口径（实测 53 条 generation 全部吻合）：
/// - 只统计 `type == "span_end"` 且 `span.type == "generation"` 的记录（trace 级 totalTokens
///   是这些 generation 的合计，不再加一次；function/agent 等 span 没有 token 用量）
/// - `inputTokens == prompt_tokens`，**包含** `cached_tokens`（在 toolOutput 的 usage 里）
///   → input = inputTokens - cached，cacheRead = cached
/// - `outputTokens == completion_tokens`（已含 reasoning_tokens，不重复加）
/// - 项目归属：trace 里没有 cwd；CLI 的运行日志
///   `~/.codebuddy/logs/<日期>/<项目>__<hash>.log` 首行是 `Workspace Path: …`，
///   日志正文里会出现该会话的 sessionId。按 sessionId 找到日志后取 workspace。
public struct CodeBuddySource: UsageSource {
    public var id: String { "codebuddy" }
    public var displayName: String { "CodeBuddy" }
    public var enabledByDefault: Bool { true }

    /// 根目录（测试时可替换）
    private let root: String

    public init(root: String = "~/.codebuddy") {
        self.root = root
    }

    public func logFiles() -> [String] {
        SourcePaths.files(under: [root + "/traces"], suffixes: [".jsonl"])
            .filter { ($0 as NSString).lastPathComponent.hasPrefix("trace_") }
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let files = logFiles()
        guard !files.isEmpty else { return ScanResult() }
        let builder = BucketBuilder(tool: displayName)
        for path in files {
            if let cached = cache.cachedBuckets(path: path) {
                builder.merge(cached)
                continue
            }
            let buckets = parse(path: path)
            cache.store(path: path, buckets: buckets)
            builder.merge(buckets)
        }
        return ScanResult(buckets: builder.buckets, files: files.count, sessionPaths: files)
    }

    public func parseFile(path: String) -> [UsageBucket] { parse(path: path) }

    private func parse(path: String) -> [UsageBucket] {
        guard let reader = LineReader(path: path) else { return [] }
        let builder = BucketBuilder(tool: displayName)
        var sessionId: String?
        var project: ProjectName.Resolution?
        var seenSpans = Set<String>()

        reader.forEachLine(where: { buf in
            // 字节层先过滤：只有 trace 头和 generation 结束行才值得解析 JSON
            JSONUtil.bytesContain(buf, "\"span_end\"") || JSONUtil.bytesContain(buf, "\"trace_start\"")
        }) { line in
            guard let o = JSONUtil.object(line) else { return }
            let type = JSONUtil.string(o, "type") ?? ""
            if type == "trace_start" {
                if sessionId == nil, let trace = JSONUtil.dict(o, "trace") {
                    let agent = JSONUtil.dict(trace, "agent")
                    sessionId = agent.flatMap { JSONUtil.string($0, "sessionId") }
                    if let sid = sessionId {
                        project = Self.projectResolution(root: root, sessionId: sid,
                                                         startedAt: JSONUtil.date(trace, "startedAt"))
                    }
                }
                return
            }
            guard type == "span_end", let span = JSONUtil.dict(o, "span"),
                  JSONUtil.string(span, "type") == "generation" else { return }
            let spanId = JSONUtil.string(span, "spanId") ?? ""
            if !spanId.isEmpty, !seenSpans.insert(spanId).inserted { return }
            guard let counts = Self.counts(from: span) else { return }
            if project == nil, let sid = sessionId {
                project = Self.projectResolution(root: root, sessionId: sid, startedAt: nil)
            }
            if let project, builder.project != project.name || builder.unassigned != project.unassigned {
                builder.setProject(project)
            }
            let model = JSONUtil.string(span, "model").flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
            let date = JSONUtil.date(span, "endedAt") ?? JSONUtil.date(span, "startedAt") ?? Date()
            builder.add(date: date, model: model, counts: counts)
        }
        return builder.buckets
    }

    /// generation span → TokenCounts。inputTokens 含 cached，需扣出来记 cacheRead。
    static func counts(from span: [String: Any]) -> TokenCounts? {
        let inputTokens = JSONUtil.int(span, "inputTokens")
        let output = JSONUtil.int(span, "outputTokens")
        guard inputTokens > 0 || output > 0 else { return nil }
        let cached = cachedTokens(from: span)
        let cacheRead = min(max(cached, 0), max(inputTokens, 0))
        return TokenCounts(input: max(0, inputTokens - cacheRead), output: output,
                           cacheRead: cacheRead, cacheWrite: 0)
    }

    /// 从 toolOutput（模型原始响应 JSON 字符串）里取
    /// `usage.prompt_tokens_details.cached_tokens`；不整段反序列化（正文可能很长）。
    static func cachedTokens(from span: [String: Any]) -> Int64 {
        guard let out = JSONUtil.string(span, "toolOutput"), !out.isEmpty,
              let details = out.range(of: "\"prompt_tokens_details\"") else { return 0 }
        let tail = out[details.upperBound...]
        guard let key = tail.range(of: "\"cached_tokens\""),
              let colon = tail[key.upperBound...].firstIndex(of: ":") else { return 0 }
        var digits = ""
        for ch in tail[tail.index(after: colon)...] {
            if ch.isNumber {
                digits.append(ch)
            } else if ch == " " || ch == "\t" {
                if digits.isEmpty { continue }
                break
            } else {
                break
            }
        }
        return Int64(digits) ?? 0
    }

    /// 日志首行 `Workspace Path: <path>`
    static func workspacePath(fromLogData data: Data) -> String? {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        guard let firstLine = head.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return nil
        }
        let line = String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "Workspace Path:"
        guard line.hasPrefix(prefix) else { return nil }
        let ws = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return ws.isEmpty ? nil : ws
    }

    /// sessionId → 日志文件 → 首行记录的真实工作区路径（找不到返回 nil）。
    static func workspacePath(root: String = "~/.codebuddy", sessionId: String, startedAt: Date?) -> String? {
        let base = SourcePaths.expand(root) + "/logs"
        let fm = FileManager.default
        guard let days = try? fm.contentsOfDirectory(atPath: base), !days.isEmpty else { return nil }
        let wanted = startedAt.map { localDay($0) }
        // 优先 trace 当天的日志目录，其次由新到旧
        let ordered = days.sorted { a, b in
            if a == wanted { return true }
            if b == wanted { return false }
            return a > b
        }
        let needle = Data(sessionId.utf8)
        for day in ordered {
            let dir = base + "/" + day
            guard let logs = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in logs.sorted() where name.hasSuffix(".log") {
                guard let data = fm.contents(atPath: dir + "/" + name) else { continue }
                guard data.range(of: needle) != nil else { continue }
                if let ws = workspacePath(fromLogData: data) { return ws }
            }
        }
        return nil
    }

    /// sessionId → 日志文件 → Workspace Path → 项目解析结果；找不到返回 "-"（未知原因）
    static func projectResolution(root: String, sessionId: String, startedAt: Date?) -> ProjectName.Resolution {
        let unknown = ProjectName.Resolution(name: "-", unassigned: .unknown)
        guard let ws = workspacePath(root: root, sessionId: sessionId, startedAt: startedAt) else { return unknown }
        return ProjectName.resolve(ws)
    }

    static func localDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
#endif
