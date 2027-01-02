#if os(macOS)
import Foundation

/// OpenMausBot：
/// - 已结束回合：`~/.openmausbot/usage/YYYY-MM.jsonl`，每行一次回合的用量
/// - 进行中回合：`~/.openmausbot/events/<threadId>.ndjson` 的 `thread.token-usage.updated` 事件
///   （usage 行只在回合结束时追加，长任务期间只看 usage 文件会一直不更新）
public struct OpenMausBotSource: UsageSource {
    public var id: String { "openmausbot" }
    public var displayName: String { "OpenMausBot" }
    public var enabledByDefault: Bool { true }
    private static let revision = 1   // v1: 保留 provider 标识（模型命名空间如 opencode-go/...），用于跨工具订阅套餐

    /// 事件文件多久没有写入就认为回合已不在实时状态。
    /// 活跃回合通常每几十秒就有一次事件（工具心跳 / token 更新）。
    static let liveFreshness: TimeInterval = 15 * 60

    public init() {}

    struct BotDirectory: Sendable {
        var projects: [String: String] = [:]        // botId -> 分组/名称
        var threadProjects: [String: String] = [:]  // threadId -> 分组/名称
        var threadModels: [String: String] = [:]    // threadId -> 回合缺少 session.started 时的模型兜底
    }

    struct LiveTurn: Sendable {
        let eventPath: String
        let fileSize: Int64
        let fileMtime: Double
        let threadId: String
        let turnId: String
        let bucket: UsageBucket
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let files = SourcePaths.files(under: "~/.openmausbot/usage", suffix: ".jsonl")
        let directory = Self.botDirectory()
        let botProjects = directory.projects
        var builders: [String: BucketBuilder] = [:]
        for path in files {
            let buckets: [UsageBucket]
            if let cached = cache.cachedBuckets(path: path, parserRevision: Self.revision) {
                buckets = cached
            } else {
                let parsed = parse(path: path, botProjects: botProjects)
                cache.store(path: path, buckets: parsed, parserRevision: Self.revision)
                buckets = parsed
            }
            for b in buckets {
                let builder = builders[b.project] ?? {
                    let x = BucketBuilder(tool: displayName); x.project = b.project; builders[b.project] = x; return x
                }()
                builder.merge([b])
            }
        }

        // 进行中回合的实时用量：只进本轮结果和内存会话索引，不写入磁盘缓存。
        let liveTurns = Self.liveTurns(
            eventsDirectory: SourcePaths.expand("~/.openmausbot/events"),
            threadProjects: directory.threadProjects,
            threadModels: directory.threadModels,
            now: Date(),
            freshness: Self.liveFreshness)
        var transient: [String: ScanCache.Entry] = [:]
        for live in liveTurns {
            let b = live.bucket
            let builder = builders[b.project] ?? {
                let x = BucketBuilder(tool: displayName); x.project = b.project; builders[b.project] = x; return x
            }()
            builder.merge([b])
            if var entry = transient[live.eventPath] {
                entry.buckets.append(b)
                transient[live.eventPath] = entry
            } else {
                transient[live.eventPath] = ScanCache.Entry(
                    size: live.fileSize, mtime: live.fileMtime,
                    buckets: [b], offset: live.fileSize)
            }
        }
        cache.transientEntries = transient
        return ScanResult(buckets: builders.values.flatMap(\.buckets), files: files.count, sessionPaths: files)
    }

    /// bots.json 里 botId → 分组名（section），没有分组时用 bot 名称
    static func botProjectMap() -> [String: String] {
        botDirectory().projects
    }

    static func botDirectory(base: String = SourcePaths.expand("~/.openmausbot")) -> BotDirectory {
        var out = BotDirectory()
        let path = base + "/bots.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for bot in list {
                guard let id = bot["id"] as? String else { continue }
                let section = (bot["section"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let name = (bot["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let project = section ?? name
                if let project { out.projects[id] = project }
                let defaultModel = modelName(bot["modelSelection"])
                if let threadId = bot["threadId"] as? String, !threadId.isEmpty {
                    if let project { out.threadProjects[threadId] = project }
                    if let defaultModel { out.threadModels[threadId] = defaultModel }
                }
                if let tasks = bot["tasks"] as? [[String: Any]] {
                    for task in tasks {
                        guard let threadId = task["threadId"] as? String, !threadId.isEmpty else { continue }
                        if let project { out.threadProjects[threadId] = project }
                        let taskModel = (task["lastContextModel"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        if let model = taskModel ?? defaultModel { out.threadModels[threadId] = model }
                    }
                }
            }
        }
        // bots.json 还没写进新任务/旧任务时，任务工作区目录名也记录了 botId/threadId。
        let workspaceRoot = base + "/task-workspaces"
        if let botDirs = try? FileManager.default.contentsOfDirectory(atPath: workspaceRoot) {
            for botId in botDirs {
                guard let project = out.projects[botId] else { continue }
                let botRoot = workspaceRoot + "/" + botId
                guard let threadDirs = try? FileManager.default.contentsOfDirectory(atPath: botRoot) else { continue }
                for threadId in threadDirs where out.threadProjects[threadId] == nil {
                    out.threadProjects[threadId] = project
                }
            }
        }
        return out
    }

    private static func modelName(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let dict = value as? [String: Any], let s = dict["model"] as? String, !s.isEmpty { return s }
        return nil
    }

    /// 模型名归一：
    /// - 去掉驱动前缀：chatgpt-http::gpt-6.1-sol / auto/gpt-6.1-sol → gpt-6.1-sol
    /// - 去掉上下文变体后缀：deepseek-flash[1m] → deepseek-flash
    ///   （[1m] 是 OpenMausBot 标注的百万上下文版本，同一个模型，不拆成两行）
    static func normalizeModel(_ raw: String) -> String {
        var s = raw
        if let r = s.range(of: "::", options: .backwards) { s = String(s[r.upperBound...]) }
        if let r = s.range(of: "/", options: .backwards) { s = String(s[r.upperBound...]) }
        if s.hasSuffix("]"), let r = s.range(of: "[", options: .backwards) {
            s = String(s[..<r.lowerBound])
        }
        return s.isEmpty ? "unknown" : s
    }

    private func parse(path: String, botProjects: [String: String]) -> [UsageBucket] {
        var builders: [String: BucketBuilder] = [:]
        guard let reader = LineReader(path: path) else { return [] }
        reader.forEachLine { line in
            guard line.contains("\"model\""), let o = JSONUtil.object(line) else { return }
            let rawInput = JSONUtil.intOrNil(o, "input") ?? 0
            let output = JSONUtil.intOrNil(o, "output") ?? 0
            guard rawInput + output > 0 else { return }   // usageStatus=unavailable 的行为 0，跳过
            // 注意：这里的 input **已经包含** cachedInput（实测 contextTokens == input，
            // cachedInput 是其中命中的部分）。之前把 input 全额按输入价算、再按缓存价加一次
            // cachedInput，等于缓存部分被计了两遍——11 月因此多算了约 $400（471 vs 42）。
            let cached = min(JSONUtil.intOrNil(o, "cachedInput") ?? 0, rawInput)
            let uncached = max(0, rawInput - cached)
            let counts = TokenCounts(input: uncached, output: output,
                                     cacheRead: cached,
                                     cacheWrite: 0)
            let rawModel = JSONUtil.string(o, "model") ?? "unknown"
            let model = Self.normalizeModel(rawModel)
            let provider = UsageProvider.fromModel(rawModel)
            let project = (JSONUtil.string(o, "botId").flatMap { botProjects[$0] })
                ?? JSONUtil.string(o, "botName") ?? "-"
            guard let date = Self.date(from: o) else { return }
            let builder = builders[project] ?? {
                let b = BucketBuilder(tool: displayName); b.project = project; builders[project] = b; return b
            }()
            let isLongContext = rawInput > PricingTable.openAILongContextThreshold
            builder.add(date: date, model: model, counts: counts, longContext: isLongContext, provider: provider)
        }
        return builders.values.flatMap(\.buckets)
    }

    // MARK: - 进行中回合的实时用量

    private struct TokenUsage {
        var input: Int64
        var output: Int64
        var cachedInput: Int64
        var contextTokens: Int64
    }

    private struct TurnState {
        let threadId: String
        let turnId: String
        var startedAt: Date?
        var firstSeen: Date?
        var model: String?
        var items: [String: TokenUsage] = [:]
        var aggregate: TokenUsage?
        var completed = false
    }

    /// 扫描近期事件文件，返回每个仍在进行中的回合（每个 thread 最多一个）的实时用量桶。
    static func liveTurns(eventsDirectory: String,
                          threadProjects: [String: String],
                          threadModels: [String: String] = [:],
                          now: Date = Date(),
                          freshness: TimeInterval = liveFreshness) -> [LiveTurn] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: eventsDirectory) else { return [] }
        let cutoff = now.addingTimeInterval(-freshness)
        let effectiveCutoff = SourcePaths.recentOnlyCutoff.map { max($0, cutoff) } ?? cutoff
        var out: [LiveTurn] = []
        for name in names where name.hasSuffix(".ndjson") {
            let path = eventsDirectory + "/" + name
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let mtime = attrs[.modificationDate] as? Date,
                  mtime >= effectiveCutoff else { continue }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let fallbackThread = (name as NSString).deletingPathExtension
            if let turn = parseLiveTurn(path: path, fallbackThreadId: fallbackThread,
                                        fileSize: size, fileMtime: mtime.timeIntervalSince1970,
                                        threadProjects: threadProjects, threadModels: threadModels) {
                out.append(turn)
            }
        }
        return out
    }

    private static func parseLiveTurn(path: String, fallbackThreadId: String,
                                      fileSize: Int64, fileMtime: Double,
                                      threadProjects: [String: String],
                                      threadModels: [String: String]) -> LiveTurn? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fmt2 = ISO8601DateFormatter()
        func parseDate(_ raw: String?) -> Date? {
            guard let raw, !raw.isEmpty else { return nil }
            return fmt.date(from: raw) ?? fmt2.date(from: raw)
        }

        var turns: [String: TurnState] = [:]
        var order: [String] = []
        func ensure(_ turnId: String, threadId: String, at date: Date?) {
            if turns[turnId] == nil {
                var state = TurnState(threadId: threadId, turnId: turnId)
                state.firstSeen = date
                turns[turnId] = state
                order.append(turnId)
            }
        }
        func usage(from o: [String: Any]) -> TokenUsage? {
            let input = JSONUtil.intOrNil(o, "input") ?? 0
            let output = JSONUtil.intOrNil(o, "output") ?? 0
            let cached = JSONUtil.intOrNil(o, "cachedInput") ?? 0
            let context = JSONUtil.intOrNil(o, "contextTokens") ?? 0
            guard input > 0 || output > 0 || cached > 0 else { return nil }
            return TokenUsage(input: input, output: output,
                              cachedInput: max(0, cached), contextTokens: max(0, context))
        }

        text.enumerateLines { line, _ in
            let relevant = line.contains("\"thread.token-usage.updated\"")
                || line.contains("\"turn.started\"")
                || line.contains("\"session.started\"")
                || line.contains("\"turn.completed\"")
                || line.contains("\"turn.failed\"")
                || line.contains("\"turn.cancelled\"")
                || line.contains("\"session.exited\"")
            guard relevant, let o = JSONUtil.object(line),
                  let type = JSONUtil.string(o, "type") else { return }
            let date = parseDate(JSONUtil.string(o, "createdAt"))
            let threadId = JSONUtil.string(o, "threadId").flatMap { $0.isEmpty ? nil : $0 } ?? fallbackThreadId
            let turnId = JSONUtil.string(o, "turnId").flatMap { $0.isEmpty ? nil : $0 }
            switch type {
            case "turn.started":
                guard let turnId else { return }
                ensure(turnId, threadId: threadId, at: date)
                if let date, turns[turnId]?.startedAt == nil { turns[turnId]?.startedAt = date }
            case "session.started":
                guard let turnId else { return }
                ensure(turnId, threadId: threadId, at: date)
                if let model = JSONUtil.string(o, "model"), !model.isEmpty { turns[turnId]?.model = model }
                if let date, turns[turnId]?.startedAt == nil { turns[turnId]?.startedAt = date }
            case "thread.token-usage.updated":
                guard let turnId, let usage = usage(from: o) else { return }
                ensure(turnId, threadId: threadId, at: date)
                if let itemId = JSONUtil.string(o, "itemId"), !itemId.isEmpty {
                    turns[turnId]?.items[itemId] = usage
                } else {
                    turns[turnId]?.aggregate = usage
                }
            case "turn.completed", "turn.failed", "turn.cancelled":
                guard let turnId else { return }
                turns[turnId]?.completed = true
            case "session.exited":
                if let turnId {
                    turns[turnId]?.completed = true
                } else {
                    for id in turns.keys { turns[id]?.completed = true }
                }
            default:
                break
            }
        }

        guard let lastId = order.last, let state = turns[lastId], !state.completed else { return nil }
        let rawInput: Int64
        let output: Int64
        let cached: Int64
        if !state.items.isEmpty {
            // claudeAgent 每次模型调用一个 item：每个 item 取最后一次非零更新。
            // contextTokens = fresh + cache_read + cache_write，等于 usage 行的 input 口径；
            // 它们相加与回合结束时写入 usage 的 input/output/cachedInput 完全一致。
            var inputSum: Int64 = 0
            var outputSum: Int64 = 0
            var cachedSum: Int64 = 0
            for u in state.items.values {
                inputSum += u.contextTokens > 0 ? u.contextTokens : u.input
                outputSum += u.output
                cachedSum += u.cachedInput
            }
            rawInput = inputSum
            output = outputSum
            cached = min(cachedSum, inputSum)
        } else if let agg = state.aggregate {
            // 非 claudeAgent 驱动发的是累计值（不带 itemId），取最后一次即可。
            rawInput = agg.contextTokens > 0 ? agg.contextTokens : agg.input
            output = agg.output
            cached = min(agg.cachedInput, rawInput)
        } else {
            return nil
        }
        guard rawInput + output > 0 else { return nil }
        let date = state.startedAt ?? state.firstSeen ?? Date(timeIntervalSince1970: fileMtime)
        let rawModel = state.model ?? threadModels[state.threadId] ?? "unknown"
        let model = normalizeModel(rawModel)
        let provider = UsageProvider.fromModel(rawModel)
        let project = threadProjects[state.threadId] ?? "-"
        let counts = TokenCounts(input: max(0, rawInput - cached), output: output,
                                 cacheRead: cached, cacheWrite: 0)
        let builder = BucketBuilder(tool: "OpenMausBot")
        builder.project = project
        builder.add(date: date, model: model, counts: counts,
                    longContext: rawInput > PricingTable.openAILongContextThreshold, provider: provider)
        guard let bucket = builder.buckets.first else { return nil }
        return LiveTurn(eventPath: path, fileSize: fileSize, fileMtime: fileMtime,
                        threadId: state.threadId, turnId: state.turnId, bucket: bucket)
    }

    /// startedAt 是 ISO8601 带毫秒（"2026-11-16T15:33:42.890Z"），退回 endedAt / at
    static func date(from o: [String: Any]) -> Date? {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fmt2 = ISO8601DateFormatter()
        for key in ["startedAt", "endedAt", "at"] {
            guard let s = JSONUtil.string(o, key), !s.isEmpty else { continue }
            if let d = fmt.date(from: s) ?? fmt2.date(from: s) { return d }
        }
        return nil
    }
}
#endif
