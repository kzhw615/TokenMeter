import Foundation

/// 只核对静置且前后指纹一致的文件。比较的是缓存与独立全读结果，不代表供应商账单核验。
public struct CacheVerification: Codable, Sendable {
    public struct Totals: Codable, Sendable, Equatable {
        public let counts: TokenCounts
        public let requests: Int
        init(_ buckets: [UsageBucket]) {
            counts = buckets.reduce(TokenCounts()) { $0 + $1.counts }
            requests = buckets.reduce(0) { $0 + $1.requests }
        }
    }
    public struct Difference: Codable, Sendable {
        public let tool: String
        public let id: String
        public let cached: Totals
        public let recomputed: Totals
    }
    public private(set) var checked = 0
    public private(set) var skipped = 0
    public private(set) var unreadable = 0
    public private(set) var differences: [Difference] = []

    public init(cache: ScanCache, limit: Int = 10, now: Date = Date(), quietSeconds: TimeInterval = 60) {
        let candidates = cache.entries.filter { path, entry in
            // T3 补充记录需要与原生线程合并去重，不能用单份 rollout 的解析器复算。
            guard entry.t3Samples == nil else { return false }
            guard let name = entry.buckets.first?.tool else {
                return path.contains("/.dsh/sessions/") || path.contains("/.codex/sessions/") ||
                    path.contains("/.codex/archived_sessions/")
            }
            return name == "Codex" || name == "DSH"
        }.sorted {
            $0.value.mtime == $1.value.mtime ? $0.key < $1.key : $0.value.mtime > $1.value.mtime
        }
        for (path, entry) in candidates {
            if checked + unreadable >= limit { break }
            func unchanged() -> Bool {
                guard let fp = ScanCache.currentFingerprint(path: path) else { return false }
                return fp.size == entry.size && abs(fp.mtime - entry.mtime) < 0.000001
            }
            guard now.timeIntervalSince1970 - entry.mtime >= quietSeconds, unchanged() else {
                skipped += 1
                continue
            }
            let tool = entry.buckets.first?.tool ?? (path.contains("/.dsh/sessions/") ? "DSH" : "Codex")
            let result: [UsageBucket]?
            if tool == "DSH" {
                result = DshSource().verifiedFile(path: path)?.buckets
            } else {
                let parsed = CodexSource().parseFileDetailed(path: path)
                result = parsed.readOK ? parsed.buckets : nil
            }
            guard unchanged() else { skipped += 1; continue }
            guard let result else { unreadable += 1; continue }
            checked += 1
            let old = Totals(entry.buckets), new = Totals(result)
            if old != new {
                differences.append(.init(tool: tool, id: SessionIdentity.short(path), cached: old, recomputed: new))
            }
        }
    }

    public var issues: [DataIssue] {
        var issues = differences.map {
            DataIssue(level: .warning, title: "\($0.tool) 缓存与重算不符 · \($0.id)",
                      detail: "缓存 \($0.cached.counts.total) tokens / \($0.cached.requests) 次，重算 \($0.recomputed.counts.total) tokens / \($0.recomputed.requests) 次。详见 --json 分项。")
        }
        if unreadable > 0 {
            issues.append(.init(level: .warning, title: "部分日志无法独立重算", detail: "\(unreadable) 个文件读取或解压失败"))
        }
        if checked == 0 {
            issues.append(.init(level: .info, title: "没有完成文件核对", detail: "需有缓存且静置至少 60 秒的 Codex 或 DSH 日志"))
        }
        return issues
    }
}
