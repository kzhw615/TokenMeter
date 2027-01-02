#if os(macOS)
import Foundation

/// 实时指挥台里的一个运行中工具。
public struct LiveToolSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var lastActive: Date?
    public var todayTokens: Int64
    public var todayCost: Double

    public init(name: String, lastActive: Date?, todayTokens: Int64, todayCost: Double) {
        self.name = name
        self.lastActive = lastActive
        self.todayTokens = todayTokens
        self.todayCost = todayCost
    }
}

/// 实时指挥台里的一个活跃/近期会话。
/// localPath 与 projectDirectory 只在本机内存中供 Finder 按钮使用，不编码进 JSON/导出。
public struct LiveSessionSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var tool: String
    public var project: String
    public var models: [String]
    public var title: String?
    public var tokens: Int64
    public var cost: Double
    public var requests: Int
    public var lastActive: Date
    public var startedAt: Date?
    public var isActive: Bool
    public var localPath: String?
    /// 会话真实项目目录（来自日志里的 cwd；无法确定或目录不存在时为 nil）。
    public var projectDirectory: String?

    public init(id: String, tool: String, project: String, models: [String], title: String?,
                tokens: Int64, cost: Double, requests: Int, lastActive: Date,
                startedAt: Date?, isActive: Bool, localPath: String? = nil,
                projectDirectory: String? = nil) {
        self.id = id
        self.tool = tool
        self.project = project
        self.models = models
        self.title = title
        self.tokens = tokens
        self.cost = cost
        self.requests = requests
        self.lastActive = lastActive
        self.startedAt = startedAt
        self.isActive = isActive
        self.localPath = localPath
        self.projectDirectory = projectDirectory
    }

    private enum CodingKeys: String, CodingKey {
        case id, tool, project, models, title, tokens, cost, requests, lastActive, startedAt, isActive
    }
}

public struct LiveWarning: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var message: String
    public init(id: String, message: String) {
        self.id = id
        self.message = message
    }
}

public struct LiveBoard: Codable, Sendable, Equatable {
    public var generatedAt: Date
    public var activeTools: [LiveToolSummary]
    public var sessions: [LiveSessionSummary]
    public var warnings: [LiveWarning]

    public init(generatedAt: Date, activeTools: [LiveToolSummary] = [],
                sessions: [LiveSessionSummary] = [], warnings: [LiveWarning] = []) {
        self.generatedAt = generatedAt
        self.activeTools = activeTools
        self.sessions = sessions
        self.warnings = warnings
    }
}

/// 实时 Agent 指挥台：汇总当前运行中的工具、活跃/近期会话以及异常提示。
public enum LiveCommandCenter {
    public static let defaultRecentWindow: TimeInterval = 15 * 60
    public static let stalledAfter: TimeInterval = 5 * 60
    public static let longTaskAfter: TimeInterval = 2 * 3600
    public static let highSessionShare: Double = 0.5
    public static let highSessionTokens: Int64 = 200_000_000
    public static let lowCacheHitRate: Double = 0.5
    public static let defaultMaxSessions = 6

    public static func snapshot(summary: Summary?, index: SessionIndex,
                                activeSources: [String],
                                lastActiveBySource: [String: Date] = [:],
                                pricing: PricingTable,
                                titles: [String: String] = [:],
                                now: Date = Date(),
                                recentWindow: TimeInterval = defaultRecentWindow,
                                maxSessions: Int = defaultMaxSessions) -> LiveBoard {
        let english = Fmt.english
        let activeSet = Set(activeSources)
        // 只给当前工具列表提供今日用量。
        let toolStats = Dictionary(uniqueKeysWithValues: (summary?.tools ?? []).map { ($0.tool, $0) })
        let activeTools = activeSources.map { name -> LiveToolSummary in
            let stat = toolStats[name]
            return LiveToolSummary(name: name, lastActive: lastActiveBySource[name],
                                   todayTokens: stat?.counts.total ?? 0,
                                   todayCost: stat?.cost ?? 0)
        }

        // 只检查最近两天的会话文件：既覆盖跨午夜会话，也避免扫描全部历史文件。
        let today = DayKey.key(for: now)
        let yesterday = DayKey.key(for: now.addingTimeInterval(-86_400))
        let fm = FileManager.default
        struct Candidate {
            let path: String
            let mtime: Date
            let created: Date?
            let tool: String
            let project: String
            let models: [String]
            let tokens: Int64
            let cost: Double
            let requests: Int
            let isActive: Bool
        }
        var candidates: [Candidate] = []
        var prices = BucketPricing(pricing)
        for file in index.files {
            guard file.buckets.contains(where: { $0.day == today || $0.day == yesterday }) else { continue }
            guard let attrs = try? fm.attributesOfItem(atPath: file.path),
                  let mtime = attrs[.modificationDate] as? Date else { continue }
            // 按工具聚合；一个文件一般只有一个工具。
            var byTool: [String: [UsageBucket]] = [:]
            for b in file.buckets where b.day == today || b.day == yesterday {
                byTool[b.tool, default: []].append(b)
            }
            guard let (tool, toolBuckets) = byTool.max(by: {
                $0.value.reduce(Int64(0)) { $0 + $1.counts.total } < $1.value.reduce(Int64(0)) { $0 + $1.counts.total }
            }) else { continue }
            var projectTokens: [String: Int64] = [:]
            var modelTokens: [String: Int64] = [:]
            for b in toolBuckets {
                projectTokens[b.project, default: 0] += b.counts.total
                modelTokens[b.model, default: 0] += b.counts.total
            }
            let project = projectTokens.max { $0.value < $1.value }?.key ?? "-"
            let models = modelTokens.sorted { $0.value > $1.value }.prefix(2).map(\.key)
            var totals = UsageTotals()
            let scope = UsageScope(tool: tool, includeCache: true)
            for b in toolBuckets {
                totals.add(b, quote: prices.quote(b), scope: scope)
            }
            let isActive = activeSet.contains(tool)
            var created: Date?
            if tool != "OpenMausBot", let d = attrs[.creationDate] as? Date, d <= now,
               now.timeIntervalSince(d) <= 48 * 3600 {
                created = d
            }
            candidates.append(Candidate(path: file.path, mtime: mtime, created: created,
                                        tool: tool, project: project, models: models,
                                        tokens: totals.tokens, cost: totals.cost, requests: totals.requests,
                                        isActive: isActive))
        }

        // 每个工具最新写入的一个文件：即使日志暂时停更，只要工具仍被判定运行中也要展示。
        var latestByTool: [String: String] = [:]
        for c in candidates {
            if let current = latestByTool[c.tool] {
                if let old = candidates.first(where: { $0.path == current }), c.mtime > old.mtime {
                    latestByTool[c.tool] = c.path
                }
            } else {
                latestByTool[c.tool] = c.path
            }
        }
        let kept = candidates.filter { c in
            now.timeIntervalSince(c.mtime) <= recentWindow
                || (c.isActive && latestByTool[c.tool] == c.path)
        }
        let ordered = kept.sorted { a, b in
            if a.isActive != b.isActive { return a.isActive }
            if a.mtime != b.mtime { return a.mtime > b.mtime }
            return a.path < b.path
        }
        let sessions: [LiveSessionSummary] = ordered.prefix(maxSessions).map { c in
            let tool = c.tool
            let projectForID = tool == "OpenMausBot" ? c.project : nil
            let rawKey = SessionIdentity.key(for: SessionIndex.File(path: c.path, threadID: nil, buckets: []),
                                             tool: tool, project: projectForID)
                ?? (tool + "\u{0}" + c.path)
            let localTitle = titles[c.path].flatMap { $0.isEmpty ? nil : $0 }
            let projectDirectory = SessionProjectDirectory.resolve(
                tool: tool, logPath: c.path, project: c.project, startedAt: c.created)
            return LiveSessionSummary(
                id: SessionIdentity.short(rawKey),
                tool: tool, project: c.project, models: c.models, title: localTitle,
                tokens: c.tokens, cost: c.cost, requests: c.requests,
                lastActive: c.mtime, startedAt: c.created, isActive: c.isActive,
                localPath: c.path, projectDirectory: projectDirectory)
        }

        var warnings: [LiveWarning] = []
        var latestFileByTool: [String: Date] = [:]
        for c in candidates {
            if let old = latestFileByTool[c.tool], old >= c.mtime { continue }
            latestFileByTool[c.tool] = c.mtime
        }
        for tool in activeTools {
            let last = [tool.lastActive, latestFileByTool[tool.name]].compactMap { $0 }.max()
            guard let last else { continue }
            let age = now.timeIntervalSince(last)
            if age > stalledAfter {
                warnings.append(LiveWarning(
                    id: "stall-\(tool.name)",
                    message: english
                        ? "\(tool.name) is marked running but has no new log writes for \(span(age, english: true)) — it may be stuck or waiting."
                        : "\(tool.name) 显示运行中，但已超过 \(span(age, english: false))没有新日志写入，可能卡住或等待输入。"))
            }
        }
        let shownTotal = summary?.counts.total ?? 0
        for session in sessions.prefix(2) {
            if session.tokens >= highSessionTokens
                || (shownTotal > 0 && Double(session.tokens) / Double(shownTotal) >= highSessionShare && session.tokens >= 1_000_000) {
                let share = shownTotal > 0 ? Double(session.tokens) / Double(shownTotal) * 100 : 0
                let name = session.project == "-" ? (english ? "(unassigned)" : "未归属") : session.project
                warnings.append(LiveWarning(
                    id: "session-\(session.id)",
                    message: english
                        ? "Session \(name) (\(session.tool)) used \(Fmt.tokens(session.tokens)) tokens, \(String(format: "%.0f", share))% of today."
                        : "单会话消耗较高：\(name) · \(session.tool) 已用 \(Fmt.tokens(session.tokens)) tokens，占今日 \(String(format: "%.0f", share))%。"))
            }
        }
        if let summary, summary.requests >= 20, summary.cacheHitRate < lowCacheHitRate {
            warnings.append(LiveWarning(
                id: "cache-hit",
                message: english
                    ? "Cache hit rate is only \(Fmt.percent(summary.cacheHitRate)) — long contexts may be reread without cache."
                    : "今日缓存命中率仅 \(Fmt.percent(summary.cacheHitRate))，可能存在重复上下文或冷启动。"))
        }
        for session in sessions where session.isActive {
            guard let started = session.startedAt else { continue }
            let elapsed = now.timeIntervalSince(started)
            if elapsed >= longTaskAfter {
                let name = session.project == "-" ? (english ? "(unassigned)" : "未归属") : session.project
                warnings.append(LiveWarning(
                    id: "long-\(session.id)",
                    message: english
                        ? "Long task: \(name) (\(session.tool)) has been running for \(span(elapsed, english: true))."
                        : "长任务：\(name)（\(session.tool)）已持续运行 \(span(elapsed, english: false))，注意检查是否仍在推进。"))
            }
        }
        return LiveBoard(generatedAt: now, activeTools: activeTools,
                         sessions: sessions, warnings: Array(warnings.prefix(5)))
    }

    private static func span(_ seconds: TimeInterval, english: Bool) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        if hours > 0 {
            return english ? "\(hours)h \(mins)m" : "\(hours) 小时 \(mins) 分钟"
        }
        if mins > 0 {
            return english ? "\(mins)m" : "\(mins) 分钟"
        }
        return english ? "<1m" : "不到 1 分钟"
    }
}
#endif
