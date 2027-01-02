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

/// 没有项目（project == "-"）的原因分类：把原来混在一个「未归属」里的情况分开。
/// - ephemeral：在 /tmp、/private/tmp、/var/folders/.../T 等临时目录启动
/// - home：在用户主目录（~）启动
/// - toolDir：在工具自己的数据/任务目录里（隐藏目录且不是 git 仓库）
/// - unknown：日志里没有 cwd/工作区字段，或无法判断
public enum UnassignedReason: String, Codable, Sendable, CaseIterable {
    case ephemeral, home, toolDir, unknown
}

public enum ProjectName {
    /// 路径解析结果：项目名（无法归属时为 "-"）+ 无法归属的原因。
    public struct Resolution: Equatable, Sendable {
        public var name: String
        public var unassigned: UnassignedReason?
        /// true = 由 project-rules.json 的路径前缀规则归类（不是日志自带项目）
        public var viaRule: Bool
        public init(name: String, unassigned: UnassignedReason? = nil, viaRule: Bool = false) {
            self.name = name
            self.unassigned = unassigned
            self.viaRule = viaRule
        }
    }

    /// OpenMausBot 自动化子任务工作区（~/.openmausbot/task-workspaces/<uuid>/<uuid>）的显式归属名
    public static let openMausBotTaskLabel = "OpenMausBot 任务"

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

    /// DSH 目录名 → 解析结果（解码完整路径后按通用规则，带着未归属原因）
    public static func resolveDshDir(_ raw: String) -> Resolution {
        resolve(decodeDshPath(raw))
    }

    /// DSH 目录名 → 项目名（兼容旧调用）
    public static func fromDshDir(_ raw: String) -> String {
        resolveDshDir(raw).name
    }

    /// Claude 项目目录名：-Users-kzhw-Documents-foo → foo（取最后一段）；
    /// Windows 扁平布局（projects/xxx.jsonl）时返回未归属
    public static func decodeClaude(_ raw: String) -> String {
        if raw.hasSuffix(".jsonl") { return "-" }
        let parts = raw.split(separator: "-")
        return parts.last.map(String.init) ?? raw
    }

    /// Claude 编码目录名 → 解析结果：家目录启动的会话（-Users-kzhw）归「家目录」，不再造一个叫 kzhw 的项目
    public static func resolveClaude(_ raw: String) -> Resolution {
        let name = decodeClaude(raw)
        if name == "-" { return Resolution(name: "-", unassigned: .unknown) }
        if name == basename(FileManager.default.homeDirectoryForCurrentUser.path) {
            return Resolution(name: "-", unassigned: .home)
        }
        return Resolution(name: name)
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

    // MARK: 隐藏目录里的 git 仓库

    private static let gitRepoCacheLock = NSLock()
    nonisolated(unsafe) private static var gitRepoCache: [String: Bool] = [:]

    static func isGitRepo(_ dir: String) -> Bool {
        gitRepoCacheLock.lock()
        if let hit = gitRepoCache[dir] { gitRepoCacheLock.unlock(); return hit }
        gitRepoCacheLock.unlock()
        // .git 可能是目录（普通仓库）也可能是文件（worktree/submodule）
        let ok = FileManager.default.fileExists(atPath: dir + "/.git")
        gitRepoCacheLock.lock()
        if gitRepoCache.count > 512 { gitRepoCache.removeAll(keepingCapacity: true) }
        gitRepoCache[dir] = ok
        gitRepoCacheLock.unlock()
        return ok
    }

    /// 隐藏目录之内的最深 git 仓库目录名（只在「路径含隐藏目录」分支调用）。
    /// 例：~/.omp/local-plugins/omp-shortcut-hints/src/index.ts → omp-shortcut-hints。
    /// 只在隐藏目录这一层及以下找：不往隐藏目录外面（上层项目/家目录 dotfiles 仓库）找，
    /// 否则任何隐藏工具目录都会被算进所在的外层仓库。
    static func nearestGitRepo(comps: [String], hiddenIndex: Int) -> String? {
        var prefix = comps
        while prefix.count > hiddenIndex {
            let dir = "/" + prefix.joined(separator: "/")
            if isGitRepo(dir) { return prefix.last }
            prefix.removeLast()
        }
        return nil
    }

    /// 路径 → 解析结果（项目名 + 未归属原因）。规则：
    /// - 空/根 → "-"（unknown）；家目录 → "-"（home）；/tmp、/var/folders/... → "-"（ephemeral）
    /// - 含隐藏目录段：默认是工具数据目录（toolDir）；例外：
    ///   ① 其中某层是 git 仓库（含 .git）→ 用仓库目录名当项目（omp 本地插件 omp-shortcut-hints）
    ///   ② OpenMausBot 的 task-workspaces → 「OpenMausBot 任务」
    /// - 项目里的自动生成目录 `<项目>/runs/<flow>/<请求 id>` → 归回 `<项目>`
    /// - 路径尾部的生成 ID（hex / 时间戳 / UUID）跳过，取最近一个像项目名的段
    public static func resolve(_ path: String) -> Resolution {
        resolve(path, rules: ProjectPathRules.load())
    }

    /// 纯解析版本（可注入规则，供测试与规则变更使用；不读磁盘）。
    static func resolve(_ path: String, rules: [ProjectPathRule]) -> Resolution {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix("file://") { p = String(p.dropFirst("file://".count)) }
        if let decoded = p.removingPercentEncoding, !decoded.isEmpty { p = decoded }
        guard !p.isEmpty else { return Resolution(name: "-", unassigned: .unknown) }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if p == "~" { p = home }
        else if p.hasPrefix("~/") { p = home + String(p.dropFirst(1)) }
        // 用户配置的「路径前缀 → 项目」归类规则优先（如 /private/tmp/ledger- → 记账）；
        // 规则命中的 cwd 即使本来是临时目录，也算回指定项目，并带 viaRule 标记。
        if let rule = ProjectPathRules.match(path: p, rules: rules) {
            return Resolution(name: rule.project, viaRule: true)
        }
        let trivial: Set<String> = [basename(home), "tmp", "private", "var", "Volumes", "/", "~"]
        let comps = p.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        guard !comps.isEmpty else { return Resolution(name: "-", unassigned: .unknown) }
        if p == "/" { return Resolution(name: "-", unassigned: .unknown) }
        if p == home { return Resolution(name: "-", unassigned: .home) }
        if isEphemeralPath(p) { return Resolution(name: "-", unassigned: .ephemeral) }

        // 路径含隐藏目录段：默认是工具数据目录，不算项目。两个例外见上。
        if let hiddenIndex = comps.firstIndex(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }) {
            if let repo = nearestGitRepo(comps: comps, hiddenIndex: hiddenIndex) { return Resolution(name: repo) }
            if let idx = comps.firstIndex(of: ".openmausbot") {
                // DSH 编码把 "-" 还原成 "/"：task-workspaces 会被拆成 task/workspaces 两段
                let rest = Array(comps.dropFirst(idx + 1))
                if rest.first == "task-workspaces" || (rest.first == "task" && rest.dropFirst().first == "workspaces") {
                    return Resolution(name: openMausBotTaskLabel)
                }
            }
            return Resolution(name: "-", unassigned: .toolDir)
        }

        // `<项目>/runs/<flow>/<请求 id>`：自动化运行目录，归回 runs 前的项目目录
        if let i = comps.lastIndex(where: { $0 == "runs" || $0 == "run" }), i > 0 {
            let before = comps[i - 1]
            let lower = before.lowercased()
            if !before.hasPrefix("."), !trivial.contains(before), !containerDirs.contains(lower),
               !isGeneratedID(before) {
                return Resolution(name: before)
            }
        }

        // 从后往前：跳过生成 ID / 容器目录 / 隐藏段，取第一个像项目名的段
        for seg in comps.reversed() {
            if seg.hasPrefix(".") { continue }
            let lower = seg.lowercased()
            if generatedContainers.contains(lower) || containerDirs.contains(lower) { continue }
            if isGeneratedID(seg) { continue }
            if trivial.contains(seg) {
                return Resolution(name: "-", unassigned: seg == basename(home) ? .home : .ephemeral)
            }
            return Resolution(name: seg)
        }
        return Resolution(name: "-", unassigned: .unknown)
    }

    /// 目录 → 项目名（兼容旧调用；需要原因时用 resolve）
    public static func fromPath(_ path: String) -> String { resolve(path).name }
}

/// 把 (day, hour, model, project, session) 粒度的累加器转成 UsageBucket 列表
public final class BucketBuilder {
    // 项目名可能包含分隔符或以 "|L" 结尾，不能把字段拼成字符串再判等。
    private struct Key: Hashable {
        let day: String
        let hour: Int
        let model: String
        let provider: String?
        let project: String
        let longContext: Bool
        let unassigned: UnassignedReason?
        let inferred: Bool
        let fromRule: Bool
    }
    private var map: [Key: UsageBucket] = [:]
    private let tool: String
    public var project: String = "-"
    /// project == "-" 时的原因；nil 在写入 bucket 时兜底成 .unknown（旧行为）
    public var unassigned: UnassignedReason?
    /// 项目名是否由「会话内工具调用」推断得出（UI 标记「推断」，不当精确归属）
    public var projectInferred = false
    /// 项目名是否由 project-rules.json 的路径前缀规则归类（UI 标记「规则」）
    public var projectFromRule = false
    public init(tool: String) { self.tool = tool }

    /// 用路径解析结果设置项目（同时记录未归属原因、规则归类标记，清掉推断标记）
    public func setProject(_ resolution: ProjectName.Resolution) {
        project = resolution.name
        unassigned = resolution.unassigned
        projectInferred = false
        projectFromRule = resolution.viaRule
    }
    public func setProject(path: String) { setProject(ProjectName.resolve(path)) }
    /// 直接按名字设置（用于「浏览器会话」、推断出的项目、OpenMausBot 任务等）
    public func setProject(name: String, unassigned: UnassignedReason? = nil, inferred: Bool = false,
                           fromRule: Bool = false) {
        project = name
        self.unassigned = unassigned ?? (name == "-" ? .unknown : nil)
        projectInferred = inferred
        projectFromRule = fromRule
    }

    private var effectiveUnassigned: UnassignedReason? {
        project == "-" ? (unassigned ?? .unknown) : nil
    }

    public func add(date: Date, model: String, counts: TokenCounts, longContext: Bool = false,
                    provider: String? = nil, calendar: Calendar = .current) {
        let day = DayKey.key(for: date, calendar: calendar)
        let hour = calendar.component(.hour, from: date)
        add(day: day, hour: hour, model: model, counts: counts, longContext: longContext, provider: provider)
    }

    public func add(day: String, model: String, counts: TokenCounts, longContext: Bool = false,
                    provider: String? = nil) {
        add(day: day, hour: 0, model: model, counts: counts, longContext: longContext, provider: provider)
    }

    public func add(day: String, hour: Int, model: String, counts: TokenCounts, longContext: Bool = false,
                    provider: String? = nil) {
        let model = Self.normalizeModel(model)
        let provider = UsageProvider.normalize(provider)
        let reason = effectiveUnassigned
        let fromRule = project == "-" ? false : projectFromRule
        let key = Key(day: day, hour: hour, model: model, provider: provider, project: project, longContext: longContext,
                      unassigned: reason, inferred: projectInferred, fromRule: fromRule)
        if var b = map[key] {
            b.counts += counts
            b.requests += 1
            map[key] = b
        } else {
            map[key] = UsageBucket(day: day, hour: hour, tool: tool, model: model, project: project,
                                   counts: counts, requests: 1, longContext: longContext,
                                   unassigned: reason, projectInferred: projectInferred,
                                   projectFromRule: fromRule, provider: provider)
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
            let reason = b.project == "-" ? (b.unassigned ?? .unknown) : nil
            let key = Key(day: b.day, hour: b.hour, model: b.model, provider: b.provider, project: b.project,
                          longContext: b.longContext, unassigned: reason, inferred: b.projectInferred,
                          fromRule: b.projectFromRule)
            if var e = map[key] {
                e.counts += b.counts
                e.requests += b.requests
                map[key] = e
            } else {
                var nb = b
                if nb.project == "-" { nb.unassigned = reason }
                map[key] = nb
            }
        }
    }

    public var buckets: [UsageBucket] { Array(map.values) }
}

/// 日志里的模型供应商标识归集（billing provider）。
/// 只在日志明确写出时保留，不拿模型名或工具名猜测。
public enum UsageProvider {
    /// 统一成小写、去首尾空白；空值返回 nil。
    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty ? nil : value
    }

    /// 从带命名空间的模型 ID 取 provider：`opencode-go/deepseek-v4.1-flash` → `opencode-go`。
    /// `auto/...` 是路由别名而不是真实供应商，忽略；`chatgpt-http::...` 这类驱动前缀也不当作 provider。
    public static func fromModel(_ model: String) -> String? {
        guard let slash = model.firstIndex(of: "/") else { return nil }
        let prefix = String(model[..<slash])
        guard !prefix.contains("::") else { return nil }
        let value = normalize(prefix)
        guard let value, value != "auto" else { return nil }
        return value
    }

    /// 模型名里显式带 provider 命名空间时优先用它（DSH 的 provider 字段可能是路由层 magpie）。
    public static func preferModel(_ model: String, fallback: String?) -> String? {
        fromModel(model) ?? normalize(fallback)
    }

    /// 日志有独立 provider 字段时优先用它（OpenCode / omp），缺失时退回模型命名空间。
    public static func preferExplicit(_ explicit: String?, model: String) -> String? {
        normalize(explicit) ?? fromModel(model)
    }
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
        files(under: dir, suffixes: [suffix])
    }

    /// 单次遍历，按传入的后缀分组，保留逐个后缀扫描时的顺序。
    static func files(under dir: String, suffixes: [String]) -> [String] {
        let base = expand(dir)
        guard !suffixes.isEmpty, let root = FileManager.default.enumerator(atPath: base) else { return [] }
        var groups = Array(repeating: [String](), count: suffixes.count)
        let cutoff = recentOnlyCutoff
        for case let rel as String in root {
            for i in suffixes.indices where rel.hasSuffix(suffixes[i]) {
                let full = base + "/" + rel
                if let cutoff, let m = mtime(full), m < cutoff { continue }
                groups[i].append(full)
            }
        }
        return groups.count == 1 ? groups[0] : groups.flatMap { $0 }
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
