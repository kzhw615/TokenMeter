import Foundation

/// 分块 + 限流并行：边解析边回收，避免上千个压缩日志全量驻留造成内存尖峰
public enum BoundedParallel {
    /// 分块并行：每块用 concurrentPerform 并行解析，块间串行入库，
    /// 峰值内存只与块大小相关（避免上千个解压日志同时驻留）
    public static func chunkedMap<T, R>(
        _ items: [T],
        chunkSize: Int = 8,
        transform: @escaping (T) -> R,
        handle: (T, R) -> Void
    ) {
        guard !items.isEmpty else { return }
        var index = 0
        while index < items.count {
            let end = min(index + chunkSize, items.count)
            let slice = Array(items[index..<end])
            let lock = NSLock()
            var results = [R?](repeating: nil, count: slice.count)
            DispatchQueue.concurrentPerform(iterations: slice.count) { i in
                let value = transform(slice[i])
                lock.lock()
                results[i] = value
                lock.unlock()
            }
            for (i, item) in slice.enumerated() {
                if let value = results[i] { handle(item, value) }
            }
            index = end
        }
    }

    public static func forEach<T>(_ items: [T], _ body: @escaping (T) -> Void) {
        chunkedMap(items, transform: { body($0); return () }, handle: { _, _ in })
    }
}

public protocol UsageSource {
    var id: String { get }
    var displayName: String { get }
    /// 是否参与统计
    var enabledByDefault: Bool { get }
    /// 扫描并返回聚合桶；利用 cache 跳过未变化文件
    func scan(cache: inout ScanCache) -> ScanResult
    /// 全部日志文件路径（供热扫描/速率计算）
    func logFiles() -> [String]
    /// 解析单个文件（不经过缓存）
    func parseFile(path: String) -> [UsageBucket]
}

public extension UsageSource {
    func logFiles() -> [String] { [] }
    func parseFile(path: String) -> [UsageBucket] { [] }
}

public struct ScanResult {
    public var buckets: [UsageBucket]
    public var files: Int
    public var note: String?
    public var failedFiles: Int
    /// 仅本轮实际纳入、且可以映射至单个会话的文件。不要将路径写入报表。
    var sessionPaths: [String]
    public init(buckets: [UsageBucket] = [], files: Int = 0, note: String? = nil,
                failedFiles: Int = 0, sessionPaths: [String] = []) {
        self.buckets = buckets
        self.files = files
        self.note = note
        self.failedFiles = failedFiles
        self.sessionPaths = sessionPaths
    }
}

public enum ProjectName {
    /// dsh 会话目录名形如 --Users-kzhw-Documents-foo--，非 ASCII 字符编码为 ~HEXHEXHEXHEX 连续段
    /// 通用目录名解码：DSH 的 --Users-xx-Projects-foo-- 或普通目录名都尽量还原
    public static func decodeGeneric(_ raw: String) -> String {
        raw.hasPrefix("--") ? decodeDsh(raw) : raw
    }

    /// DSH 目录名 → 完整解码路径（/Users/kzhw/Documents/...）
    public static func decodeDshPath(_ raw: String) -> String {
        var s = raw
        while s.hasPrefix("-") { s.removeFirst() }
        while s.hasSuffix("-") { s.removeLast() }
        s = s.replacingOccurrences(of: "-", with: "/")
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "~" {
                let hexStart = s.index(after: i)
                let hexEnd = s.index(hexStart, offsetBy: 4, limitedBy: s.endIndex) ?? s.endIndex
                let hex = String(s[hexStart..<hexEnd])
                if hex.count == 4, let scalar = UInt32(hex, radix: 16), let uni = Unicode.Scalar(scalar) {
                    out.append(Character(uni))
                    i = hexEnd
                } else {
                    out.append(s[i])
                    i = s.index(after: i)
                }
            } else {
                out.append(s[i])
                i = s.index(after: i)
            }
        }
        return "/" + out
    }

    public static func decodeDsh(_ raw: String) -> String {
        let path = decodeDshPath(raw)
        return (path.split(separator: "/").last.map(String.init)) ?? raw
    }

    /// DSH 目录名 → 项目名：解码出完整路径后按通用规则取项目名。
    /// 之前直接取路径最后一段，会把 OpenMausBot 的 task-workspaces UUID 尾段
    /// （cb93debe99db…）当成项目名。
    public static func fromDshDir(_ raw: String) -> String {
        fromPath(decodeDshPath(raw))
    }

    /// Claude 项目目录名：-Users-kzhw-Documents-foo → foo（取最后一段）；
    /// Windows 扁平布局（projects/xxx.jsonl）时返回未归属
    public static func decodeClaude(_ raw: String) -> String {
        if raw.hasSuffix(".jsonl") { return "-" }
        let parts = raw.split(separator: "-")
        return parts.last.map(String.init) ?? raw
    }

    public static func basename(_ path: String) -> String {
        let comps = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return comps.last.map(String.init) ?? path
    }

    /// 自动化/任务工具在项目里生成的子目录名；从路径里选项目名时跳过这些段
    static let generatedContainers: Set<String> = [
        "runs", "run", "workspaces", "workspace", "tasks", "task", "worktrees", "worktree",
    ]
    /// 只是容器、不能当项目名的目录
    static let containerDirs: Set<String> = [
        "documents", "desktop", "downloads", "library", "applications", "users", "home",
        "volumes", "private", "var", "tmp", "temp",
    ]

    /// 生成的请求 / 会话 ID：纯 hex（22695d9ffc58bfe9、cb93debe99db、0123456789abcdef）、
    /// 纯数字时间戳（1795013388、20261118）、带连字符的 UUID。
    public static func isGeneratedID(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.count >= 8 else { return false }
        if s.allSatisfy({ $0.isNumber }) { return true }
        if s.allSatisfy({ $0.isHexDigit }) { return true }
        let parts = s.split(separator: "-")
        if parts.count >= 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }),
           parts.reduce(0, { $0 + $1.count }) >= 24 { return true }
        return false
    }

    private static func isEphemeralPath(_ path: String) -> Bool {
        let tmp = NSTemporaryDirectory()
        let tmpDir = tmp.hasSuffix("/") ? String(tmp.dropLast()) : tmp
        let prefixes = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp",
                        "/var/folders", "/private/var/folders", "/dev", tmpDir]
        for prefix in prefixes where !prefix.isEmpty {
            if path == prefix || path.hasPrefix(prefix + "/") { return true }
        }
        return false
    }

    /// 目录 → 项目名；规则：
    /// - 家目录、/tmp、/private/var/folders 等临时目录、家目录下的隐藏工具目录 → "-"（未归属）
    /// - 项目里的生成目录 `<项目>/runs/<flow>/<请求 id>` → 归回 `<项目>`
    /// - 路径尾部的生成 ID（hex / 时间戳 / UUID）跳过，取最近一个像项目名的段
    public static func fromPath(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix("file://") { p = String(p.dropFirst("file://".count)) }
        if let decoded = p.removingPercentEncoding, !decoded.isEmpty { p = decoded }
        guard !p.isEmpty else { return "-" }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let trivial: Set<String> = [basename(home), "tmp", "private", "var", "Volumes", "/", "~"]
        let comps = p.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        guard !comps.isEmpty else { return "-" }
        if p == "/" || p == "~" || p == home || isEphemeralPath(p) { return "-" }

        // 家目录下的隐藏目录是工具数据目录（~/.openmausbot/task-workspaces/...、~/.t3/...），不算用户项目
        let homeComps = home.split(separator: "/").map(String.init)
        if comps.count > homeComps.count, Array(comps.prefix(homeComps.count)) == homeComps {
            if let first = comps.dropFirst(homeComps.count).first, first.hasPrefix(".") { return "-" }
        }

        // `<项目>/runs/<flow>/<请求 id>`：自动化运行目录，归回 runs 前的项目目录
        if let i = comps.lastIndex(where: { $0 == "runs" || $0 == "run" }), i > 0 {
            let before = comps[i - 1]
            let lower = before.lowercased()
            if !before.hasPrefix("."), !trivial.contains(before), !containerDirs.contains(lower),
               !isGeneratedID(before) {
                return before
            }
        }

        // 从后往前：跳过生成 ID / 容器目录 / 隐藏段，取第一个像项目名的段
        for seg in comps.reversed() {
            if seg.hasPrefix(".") { continue }
            let lower = seg.lowercased()
            if generatedContainers.contains(lower) || containerDirs.contains(lower) { continue }
            if isGeneratedID(seg) { continue }
            if trivial.contains(seg) { return "-" }
            return seg
        }
        return "-"
    }
}

/// 把 (day, hour, model, project, session) 粒度的累加器转成 UsageBucket 列表
public final class BucketBuilder {
    // 项目名可能包含分隔符或以 "|L" 结尾，不能把字段拼成字符串再判等。
    private struct Key: Hashable {
        let day: String
        let hour: Int
        let model: String
        let project: String
        let longContext: Bool
    }
    private var map: [Key: UsageBucket] = [:]
    private let tool: String
    public var project: String = "-"
    public init(tool: String) { self.tool = tool }

    public func add(date: Date, model: String, counts: TokenCounts, longContext: Bool = false, calendar: Calendar = .current) {
        let day = DayKey.key(for: date, calendar: calendar)
        let hour = calendar.component(.hour, from: date)
        add(day: day, hour: hour, model: model, counts: counts, longContext: longContext)
    }

    public func add(day: String, model: String, counts: TokenCounts, longContext: Bool = false) {
        add(day: day, hour: 0, model: model, counts: counts, longContext: longContext)
    }

    public func add(day: String, hour: Int, model: String, counts: TokenCounts, longContext: Bool = false) {
        let model = Self.normalizeModel(model)
        let key = Key(day: day, hour: hour, model: model, project: project, longContext: longContext)
        if var b = map[key] {
            b.counts += counts
            b.requests += 1
            map[key] = b
        } else {
            map[key] = UsageBucket(day: day, hour: hour, tool: tool, model: model, project: project,
                                   counts: counts, requests: 1, longContext: longContext)
        }
    }

    /// 去掉 provider 前缀：cjj-jksb/qwenwork/qwen3.8-max -> qwen3.8-max
    public static func normalizeModel(_ model: String) -> String {
        if let idx = model.lastIndex(of: "/") {
            let suffix = String(model[model.index(after: idx)...])
            if !suffix.isEmpty { return suffix }
        }
        return model
    }

    public func merge(_ buckets: [UsageBucket]) {
        for b in buckets {
            let key = Key(day: b.day, hour: b.hour, model: b.model, project: b.project, longContext: b.longContext)
            if var e = map[key] {
                e.counts += b.counts
                e.requests += b.requests
                map[key] = e
            } else {
                map[key] = b
            }
        }
    }

    public var buckets: [UsageBucket] { Array(map.values) }
}

public enum SourcePaths {
    static var home: String { NSHomeDirectory() }
    public static func expand(_ p: String) -> String {
        p.hasPrefix("~") ? home + String(p.dropFirst(1)) : p
    }
    /// 首屏两阶段扫描：非 nil 时 files(under:) 只返回该时刻之后修改过的文件。
    /// 阶段一用它把「今天/昨天」的数据在几秒内算出来，阶段二再后台补齐历史。
    nonisolated(unsafe) public static var recentOnlyCutoff: Date?

    /// 遍历时顺手记下的文件属性（路径 → size/mtime），供扫描阶段复用，
    /// 免得紧接着又对 7000 多个文件 stat 一遍。
    private static let attrCacheLock = NSLock()
    private static var attrCache: [String: (size: Int64, mtime: Double)] = [:]

    static func cachedAttr(_ path: String) -> (size: Int64, mtime: Double)? {
        attrCacheLock.lock(); defer { attrCacheLock.unlock() }
        return attrCache[path]
    }

    static func rememberAttr(_ path: String, size: Int64, mtime: Double) {
        attrCacheLock.lock()
        if attrCache.count > 40_000 { attrCache.removeAll(keepingCapacity: true) }
        attrCache[path] = (size, mtime)
        attrCacheLock.unlock()
    }

    /// 多个目录 × 多个后缀，只遍历一次。
    /// 之前 Codex 为了匹配 4 种后缀把 7000 多个文件的目录树走了 4 遍（实测 110~150ms）。
    static func files(under dirs: [String], suffixes: [String]) -> [String] {
        let fm = FileManager.default
        let cutoff = recentOnlyCutoff
        var out: [String] = []
        for dir in dirs {
            let base = expand(dir)
            guard fm.fileExists(atPath: base) else { continue }
            // 用 URL 版 enumerator 并预取属性：需要 mtime 时不必再 stat 一次
            guard let root = fm.enumerator(at: URL(fileURLWithPath: base),
                                           includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                                           options: [], errorHandler: nil) else { continue }
            for case let url as URL in root {
                let name = url.lastPathComponent
                guard suffixes.contains(where: { name.hasSuffix($0) }) else { continue }
                let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = vals?.contentModificationDate
                if let cutoff, let mtime, mtime < cutoff { continue }
                if let mtime, let size = vals?.fileSize {
                    rememberAttr(url.path, size: Int64(size), mtime: mtime.timeIntervalSince1970)
                }
                out.append(url.path)
            }
        }
        return out
    }

    static func files(under dir: String, suffix: String) -> [String] {
        let fm = FileManager.default
        let base = expand(dir)
        guard let root = fm.enumerator(atPath: base) else { return [] }
        var out: [String] = []
        let cutoff = recentOnlyCutoff
        for case let rel as String in root {
            if rel.hasSuffix(suffix) {
                let full = base + "/" + rel
                if let cutoff, let m = mtime(full), m < cutoff { continue }
                out.append(full)
            }
        }
        return out
    }
    static func mtime(_ path: String) -> Date? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// 并行取文件指纹：数千个 stat 串行是扫描的主要开销
    public static func parallelFingerprints(_ paths: [String]) -> [(size: Int64, mtime: Double)?] {
        guard !paths.isEmpty else { return [] }
        var out = [(size: Int64, mtime: Double)?](repeating: nil, count: paths.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: paths.count) { i in
            let fp = ScanCache.fingerprint(path: paths[i])
            lock.lock(); out[i] = fp; lock.unlock()
        }
        return out
    }
}
