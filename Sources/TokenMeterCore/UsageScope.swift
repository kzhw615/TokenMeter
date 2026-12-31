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
        let persisted: [File] = cache.sessionPaths.compactMap { path in
            guard let entry = cache.entries[path], !entry.buckets.isEmpty else { return nil }
            return File(path: path, threadID: entry.threadID, buckets: entry.buckets)
        }
        let transient: [File] = cache.transientEntries.compactMap { path, entry -> File? in
            entry.buckets.isEmpty ? nil : File(path: path, threadID: entry.threadID, buckets: entry.buckets)
        }
        files = persisted + transient
    }

    /// 内存闲置释放后按需从磁盘缓存快照重建（仅收仍存在于磁盘且有分桶的日志）
    public init(existingEntriesIn cache: ScanCache) {
        let fm = FileManager.default
        files = cache.entries.compactMap { path, entry in
            guard !entry.buckets.isEmpty, fm.fileExists(atPath: path) else { return nil }
            return File(path: path, threadID: entry.threadID, buckets: entry.buckets)
        }
    }

    /// 只用于本机排行视图，路径不进入可编码的 SessionRanking。
    package struct LocalPaths: Sendable {
        fileprivate var matches: [String: [String: [String]]] = [:]

        package subscript(row: SessionRanking.Row) -> [String] {
            matches[row.tool]?[row.id] ?? []
        }
    }

    public func localPaths(forShortID id: String, tool: String) -> [String] {
        localPaths(requested: [tool: [id]]).matches[tool]?[id] ?? []
    }

    package func localPaths(for rows: [SessionRanking.Row]) -> LocalPaths {
        var requested: [String: Set<String>] = [:]
        for row in rows { requested[row.tool, default: []].insert(row.id) }
        return localPaths(requested: requested)
    }

    private func localPaths(requested: [String: Set<String>]) -> LocalPaths {
        var result = LocalPaths()
        guard !requested.isEmpty else { return result }
        // 同一会话可能跨文件和日期，沿用完整索引及其顺序，Finder 取第一个路径。
        for file in files {
            for (tool, ids) in requested where file.buckets.contains(where: { $0.tool == tool }) {
                if tool == "OpenMausBot" {
                    let projects = Set(file.buckets.filter { $0.tool == tool }.map(\.project))
                    var seen = Set<String>()
                    for project in projects {
                        guard let key = SessionIdentity.key(for: file, tool: tool, project: project) else { continue }
                        let id = SessionIdentity.short(key)
                        if ids.contains(id), seen.insert(id).inserted {
                            result.matches[tool, default: [:]][id, default: []].append(file.path)
                        }
                    }
                } else if let key = SessionIdentity.key(for: file, tool: tool) {
                    let id = SessionIdentity.short(key)
                    if ids.contains(id) {
                        result.matches[tool, default: [:]][id, default: []].append(file.path)
                    }
                }
            }
        }
        return result
    }
}
