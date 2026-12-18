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

    public init() {}

    public func logFiles() -> [String] {
        SourcePaths.files(under: "~/.omp/agent/sessions", suffix: ".jsonl")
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
        let builder = BucketBuilder(tool: displayName)
        guard let reader = LineReader(path: path) else { return [] }
        reader.forEachLine(where: { buf in
            // 字节层先过滤：只有带用量或会话头的行才值得解析 JSON
            JSONUtil.bytesContain(buf, "\"usage\"") || JSONUtil.bytesContain(buf, "\"session\"")
        }) { line in
            guard let o = JSONUtil.object(line) else { return }
            let type = JSONUtil.string(o, "type") ?? ""

            switch type {
            case "session":
                // 项目归属：会话启动目录（/tmp、家目录这类不算项目，返回 "-"）
                if let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty {
                    builder.project = ProjectName.fromPath(cwd)
                }
                return
            case "message":
                guard let msg = JSONUtil.dict(o, "message"),
                      JSONUtil.string(msg, "role") == "assistant",
                      let usage = JSONUtil.dict(msg, "usage"),
                      let counts = Self.counts(from: usage) else { return }
                // 外层 timestamp 是 ISO 字符串；缺失时退回 message.timestamp（毫秒数）
                let date = JSONUtil.date(o, "timestamp")
                    ?? JSONUtil.intOrNil(msg, "timestamp").map(JSONUtil.dateFromMillis)
                    ?? Date()
                let model = JSONUtil.string(msg, "model") ?? "unknown"
                builder.add(date: date, model: model, counts: counts)
            case "model_usage":
                guard let usage = JSONUtil.dict(o, "usage"),
                      let counts = Self.counts(from: usage) else { return }
                let date = JSONUtil.date(o, "timestamp") ?? Date()
                let model = JSONUtil.string(o, "model") ?? "unknown"
                builder.add(date: date, model: model, counts: counts)
            default:
                return
            }
        }
        return builder.buckets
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
