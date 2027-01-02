#if os(macOS)
import Foundation

/// oh-my-pi（CLI 名 omp）：~/.omp/agent/sessions/<工作区编码>/<时间戳>_<uuid>.jsonl
///
/// 每个会话文件是 JSONL 事件流，用量出现在两类记录里：
///
///   1. `message`（role=assistant）：主对话每轮的用量
///      {"type":"message","timestamp":"2026-12-18T10:04:11.521Z",
///       "message":{"role":"assistant","model":"deepseek-v4.1-flash",
///                  "usage":{"input":14711,"output":78,"cacheRead":1024,"cacheWrite":0,
///                           "totalTokens":15813,"reasoningTokens":71,...}}}
///
///   2. `model_usage`：标题生成 / 补全预测等辅助调用的用量（purpose 区分）
///      {"type":"model_usage","purpose":"title","timestamp":"...","model":"deepseek-v4.1-flash",
///       "usage":{"input":330,"output":20,"cacheRead":256,"cacheWrite":0,"totalTokens":606,...}}
///
/// 两类记录互不重复，都要计入总用量。
///
/// 口径说明：实测 totalTokens == input + output + cacheRead + cacheWrite，
/// 即 `input` 不含 cacheRead（与 TokenMeter 的 TokenCounts 约定一致），直接取用即可。
public struct OhMyPiSource: UsageSource {
    public var id: String { "oh-my-pi" }
    public var displayName: String { "Oh My Pi" }
    public var enabledByDefault: Bool { true }
    private static let revision = 1   // v1: 保留消息里的 provider（如 opencode-go），用于跨工具订阅套餐

    public init() {}

    public func logFiles() -> [String] {
        SourcePaths.files(under: "~/.omp/agent/sessions", suffix: ".jsonl")
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let files = logFiles()
        guard !files.isEmpty else { return ScanResult() }
        let builder = BucketBuilder(tool: displayName)
        for path in files {
            if let cached = cache.cachedBuckets(path: path, parserRevision: Self.revision) {
                builder.merge(cached)
                continue
            }
            let buckets = parse(path: path)
            cache.store(path: path, buckets: buckets, parserRevision: Self.revision)
            builder.merge(buckets)
        }
        return ScanResult(buckets: builder.buckets, files: files.count, sessionPaths: files)
    }

    public func parseFile(path: String) -> [UsageBucket] { parse(path: path) }

    private func parse(path: String) -> [UsageBucket] {
        let builder = BucketBuilder(tool: displayName)
        guard let reader = LineReader(path: path) else { return [] }
        struct UsageEvent { let date: Date; let model: String; let provider: String?; let counts: TokenCounts }
        var events: [UsageEvent] = []
        events.reserveCapacity(64)
        var sessionCwd: String?
        var workdirs: [String] = []

        reader.forEachLine(where: { buf in
            // 字节层先过滤：用量行 / 会话头 / 工具结果里带 cwd 的行才值得解析 JSON
            JSONUtil.bytesContain(buf, "\"usage\"")
                || JSONUtil.bytesContain(buf, "\"session\"")
                || JSONUtil.bytesContain(buf, "\"cwd\"")
        }) { line in
            guard let o = JSONUtil.object(line) else { return }
            let type = JSONUtil.string(o, "type") ?? ""

            switch type {
            case "session":
                // 会话启动目录：有真实项目直接用它；临时目录/家目录稍后尝试会话内推断
                if sessionCwd == nil, let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty {
                    sessionCwd = cwd
                }
            case "message":
                guard let msg = JSONUtil.dict(o, "message") else { return }
                let role = JSONUtil.string(msg, "role") ?? ""
                if role == "toolResult" {
                    // omp 的 bash 工具在结果 details.cwd 里记录实际执行目录（解析命令里的 cd / workdir）
                    if let details = JSONUtil.dict(msg, "details"),
                       let cwd = JSONUtil.string(details, "cwd"), !cwd.isEmpty {
                        workdirs.append(cwd)
                    }
                    return
                }
                guard role == "assistant",
                      let usage = JSONUtil.dict(msg, "usage"),
                      let counts = Self.counts(from: usage) else { return }
                // 外层 timestamp 是 ISO 字符串；缺失时退回 message.timestamp（毫秒数）
                let date = JSONUtil.date(o, "timestamp")
                    ?? JSONUtil.intOrNil(msg, "timestamp").map(JSONUtil.dateFromMillis)
                    ?? Date()
                let model = JSONUtil.string(msg, "model") ?? "unknown"
                let provider = UsageProvider.preferExplicit(JSONUtil.string(msg, "provider"), model: model)
                events.append(UsageEvent(date: date, model: model, provider: provider, counts: counts))
            case "model_usage":
                guard let usage = JSONUtil.dict(o, "usage"),
                      let counts = Self.counts(from: usage) else { return }
                let date = JSONUtil.date(o, "timestamp") ?? Date()
                let model = JSONUtil.string(o, "model") ?? "unknown"
                let provider = UsageProvider.preferExplicit(JSONUtil.string(o, "provider"), model: model)
                events.append(UsageEvent(date: date, model: model, provider: provider, counts: counts))
            default:
                return
            }
        }

        // 项目归属：
        // 1) 会话 cwd 是真实项目 → 直接归属；
        // 2) cwd 是临时目录 / 家目录 → 用该会话工具调用的实际工作目录投票推断（带 inferred 标记）；
        // 3) 推不出来 → 保留 cwd 的未归属原因（临时目录 / 家目录 / 未知）。
        var resolution: ProjectName.Resolution
        var inferred = false
        if let cwd = sessionCwd {
            resolution = ProjectName.resolve(cwd)
            if resolution.name == "-",
               resolution.unassigned == .ephemeral || resolution.unassigned == .home,
               let guess = Self.inferProject(workdirs: workdirs) {
                resolution = guess
                inferred = true
            }
        } else {
            resolution = ProjectName.Resolution(name: "-", unassigned: .unknown)
        }
        builder.setProject(resolution)
        if inferred { builder.projectInferred = true }
        for e in events {
            builder.add(date: e.date, model: e.model, counts: e.counts, provider: e.provider)
        }
        return builder.buckets
    }

    /// 会话内推断（仅当会话 cwd 是临时目录 / 家目录时调用）：
    /// 统计该会话工具调用实际执行过的工作目录（bash 的 details.cwd），按真实项目名投票。
    /// 只有最高票达到 3 次，且 ≥ 次高票的 1.5 倍（明显领先）才采用；否则不猜（返回 nil）。
    static func inferProject(workdirs: [String]) -> ProjectName.Resolution? {
        var votes: [String: Int] = [:]
        for cwd in workdirs where !cwd.isEmpty {
            let res = ProjectName.resolve(cwd)
            guard res.name != "-", res.unassigned == nil else { continue }
            votes[res.name, default: 0] += 1
        }
        let ranked = votes.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let top = ranked.first, top.value >= 3 else { return nil }
        let second = ranked.dropFirst().first?.value ?? 0
        guard top.value * 2 >= second * 3 else { return nil }
        return ProjectName.Resolution(name: top.key)
    }

    /// omp 的 usage → TokenCounts。
    /// 字段为 camelCase：input / output / cacheRead / cacheWrite；input 不含 cacheRead。
    static func counts(from usage: [String: Any]) -> TokenCounts? {
        let counts = TokenCounts(
            input: JSONUtil.int(usage, "input"),
            output: JSONUtil.int(usage, "output"),
            cacheRead: JSONUtil.int(usage, "cacheRead"),
            cacheWrite: JSONUtil.int(usage, "cacheWrite")
        )
        return counts.total > 0 ? counts : nil
    }
}
#endif
