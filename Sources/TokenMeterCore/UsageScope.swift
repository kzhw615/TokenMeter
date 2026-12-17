import Foundation

/// 导出、分享、面板和分析共用同一份筛选条件。日期另由快照和选中的范围决定。
public struct UsageScope: Equatable, Sendable {
    public var tool: String?
    public var project: String?
    public var includeCache: Bool

    public init(tool: String? = nil, project: String? = nil, includeCache: Bool = true) {
        self.tool = tool
        self.project = project
        self.includeCache = includeCache
    }

    public func matches(_ bucket: UsageBucket) -> Bool {
        (tool == nil || tool == bucket.tool) && (project == nil || project == bucket.project)
    }

    public func filter(_ buckets: [UsageBucket]) -> [UsageBucket] {
        tool == nil && project == nil ? buckets : buckets.filter(matches)
    }

    public func total(_ counts: TokenCounts) -> Int64 {
        includeCache ? counts.total : counts.input + counts.output
    }
}

/// 文件级分桶在查询时才按会话汇总。这里共享数组的只读存储，不复制日志或保存到汇总缓存。
public struct SessionIndex: Sendable {
    struct File: Sendable {
        let path: String
        let threadID: String?
        let buckets: [UsageBucket]
    }
    let files: [File]

    public var isEmpty: Bool { files.isEmpty }

    public init() { files = [] }

    public init(cache: ScanCache) {
        files = cache.sessionPaths.compactMap { path in
            guard let entry = cache.entries[path], !entry.buckets.isEmpty else { return nil }
            return File(path: path, threadID: entry.threadID, buckets: entry.buckets)
        }
    }

    /// 内存闲置释放后按需从磁盘缓存快照重建（仅收仍存在于磁盘且有分桶的日志）
    public init(existingEntriesIn cache: ScanCache) {
        let fm = FileManager.default
        files = cache.entries.compactMap { path, entry in
            guard !entry.buckets.isEmpty, fm.fileExists(atPath: path) else { return nil }
            return File(path: path, threadID: entry.threadID, buckets: entry.buckets)
        }
    }

    /// 仅供本机 UI 使用：按排行短标识反查对应日志路径（绝不进序列化或外部报告）
    public func localPaths(forShortID id: String, tool: String) -> [String] {
        var matched: [String] = []
        for file in files {
            guard file.buckets.contains(where: { $0.tool == tool }) else { continue }
            if tool == "OpenMausBot" {
                let projects = Set(file.buckets.filter { $0.tool == tool }.map(\.project))
                for project in projects {
                    if let key = SessionIdentity.key(for: file, tool: tool, project: project),
                       SessionIdentity.short(key) == id {
                        matched.append(file.path)
                        break
                    }
                }
            } else if let key = SessionIdentity.key(for: file, tool: tool),
                      SessionIdentity.short(key) == id {
                matched.append(file.path)
            }
        }
        return matched
    }
}
