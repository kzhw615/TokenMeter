import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 排行与核对结果仅使用短标识。完整会话号、文件路径和日志内容都留在本机扫描器。
enum SessionIdentity {
    static func short(_ raw: String) -> String {
        #if canImport(CryptoKit)
        let bytes = SHA256.hash(data: Data(raw.utf8)).prefix(6)
        return bytes.map { String(format: "%02x", $0) }.joined()
        #else
        let value = raw.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return String(String(format: "%016llx", value).prefix(12))
        #endif
    }

    static func key(for file: SessionIndex.File, tool: String, project: String? = nil) -> String? {
        let path = file.path as NSString
        let parent = path.deletingLastPathComponent
        let value: String
        switch tool {
        case "Codex":
            let name = path.lastPathComponent.replacingOccurrences(of: ".jsonl.zst", with: "")
                .replacingOccurrences(of: ".jsonl", with: "")
            let suffix = String(name.suffix(36))
            if let id = file.threadID, !id.isEmpty { value = id }
            else if UUID(uuidString: suffix) != nil { value = suffix }
            else { value = file.path }
        case "DSH": value = parent
        case "Claude Code": value = file.path  // 子代理文件单列
        case "WorkBuddy":
            guard WorkBuddySource.isSessionLog(file.path) else { return nil }
            value = file.path
        case "Antigravity": value = parent
        case "OpenMausBot":
            guard let project else { return nil }
            value = file.path + "\u{0}" + project
        case "Oh My Pi": value = file.path
        case "CodeBuddy": value = file.path
        default: return nil
        }
        return tool + "\u{0}" + value
    }
}

public struct SessionRanking: Codable, Sendable {
    public struct Row: Codable, Sendable {
        public let id: String
        public let tool: String
        public let projects: [String]
        public let models: [String]
        public let usage: UsageTotals
        public let firstDay: String?
        public let lastDay: String?
        /// projects == ["-"] 时无法归属的原因（临时目录/家目录/工具目录/未知）；旧数据为 nil → unknown
        public let unassigned: UnassignedReason?
        /// 项目名由会话内工具调用推断得出（UI/CLI 标识「推断」）
        public let inferred: Bool?
    }
    public let range: RangeKind
    public let includeCache: Bool
    public let byCost: Bool
    public let sessions: [Row]
    public let sessionCount: Int
    public let attributedTokens: Int64
    public let totalTokens: Int64
    public let unattributedTools: [String]

    public init(index: SessionIndex, buckets: [UsageBucket], pricing: PricingTable, range: RangeKind,
                scope: UsageScope = UsageScope(), now: Date = Date(), byCost: Bool = true, limit: Int = 10) {
        self.range = range
        self.includeCache = scope.includeCache
        self.byCost = byCost
        let first = range.startDayKey(now: now)
        let last = range.reportEndDay(now: now)
        func include(_ b: UsageBucket) -> Bool {
            scope.matches(b) && (first.map { b.day >= $0 } ?? true) && b.day <= last
        }
        struct Accumulator {
            var tool: String
            var projects = Set<String>()
            var models = Set<String>()
            var usage = UsageTotals()
            var firstDay: String?
            var lastDay: String?
            var unassignedCounts: [UnassignedReason: Int64] = [:]
            var inferred = false
            mutating func add(_ b: UsageBucket, _ quote: BucketPricing.Quote, scope: UsageScope) {
                projects.insert(b.project)
                models.insert(quote.model)
                usage.add(b, quote: quote, scope: scope)
                if b.project == "-" {
                    unassignedCounts[b.unassigned ?? .unknown, default: 0] += scope.total(b.counts)
                }
                if b.projectInferred { inferred = true }
                if let cur = firstDay { if b.day < cur { firstDay = b.day } } else { firstDay = b.day }
                if let cur = lastDay { if b.day > cur { lastDay = b.day } } else { lastDay = b.day }
            }
        }
        var totals: [String: Int64] = [:], covered: [String: Int64] = [:]
        var calls: [String: Int] = [:], assigned: [String: Int] = [:]
        for b in buckets where include(b) {
            totals[b.tool, default: 0] += scope.total(b.counts)
            calls[b.tool, default: 0] += b.requests
        }
        var prices = BucketPricing(pricing)
        var groups: [String: Accumulator] = [:]
        for file in index.files {
            var cachedKey: String?
            var unkeyedFile = false
            for b in file.buckets where include(b) {
                let key: String?
                if b.tool == "OpenMausBot" {
                    key = SessionIdentity.key(for: file, tool: b.tool, project: b.project)
                } else {
                    if !unkeyedFile && cachedKey == nil {
                        cachedKey = SessionIdentity.key(for: file, tool: b.tool)
                        if cachedKey == nil { unkeyedFile = true }
                    }
                    key = cachedKey
                }
                guard let key else { continue }
                let quote = prices.quote(b)
                groups[key, default: .init(tool: b.tool)].add(b, quote, scope: scope)
                covered[b.tool, default: 0] += scope.total(b.counts)
                assigned[b.tool, default: 0] += b.requests
            }
        }
        sessionCount = groups.count
        totalTokens = totals.values.reduce(0, +)
        attributedTokens = covered.values.reduce(0, +)
        unattributedTools = totals.keys.filter { totals[$0] != covered[$0] || calls[$0] != assigned[$0] }.sorted()
        let ranked = groups.sorted { a, b in
            let left = a.value.usage, right = b.value.usage
            if byCost && left.cost != right.cost { return left.cost > right.cost }
            if left.tokens != right.tokens { return left.tokens > right.tokens }
            return a.key < b.key
        }
        sessions = ranked.prefix(max(1, limit)).map { key, value in
            let onlyUnassigned = value.projects.count == 1 && value.projects.contains("-")
            let reason: UnassignedReason? = onlyUnassigned
                ? value.unassignedCounts.max { $0.value < $1.value }?.key
                : nil
            return Row(id: SessionIdentity.short(key), tool: value.tool,
                       projects: value.projects.sorted(), models: value.models.sorted(), usage: value.usage,
                       firstDay: value.firstDay, lastDay: value.lastDay,
                       unassigned: reason, inferred: value.inferred ? true : nil)
        }
    }
}
