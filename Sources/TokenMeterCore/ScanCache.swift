import Foundation

/// 文件级扫描缓存：path -> (size, mtime, 已聚合桶)。
/// 只有指纹变化的文件才会重新解析，codex 6.9GB 日志二次扫描接近零成本。
public struct ScanCache: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var size: Int64
        public var mtime: Double
        public var buckets: [UsageBucket]
        /// 已解析到的字节偏移（append-only 日志增量解析用）
        public var offset: Int64
        /// 增量解析时需要沿用的上下文（如 DSH 会话当前模型）
        public var lastModel: String?
        /// 增量解析时沿用的 provider 上下文（DSH 会话当前 provider）
        public var lastProvider: String?
        /// 增量解析时沿用的去重签名（Codex 相邻重复 total_token_usage 去重）
        public var lastTotalSig: String?
        /// 分源迁移，避免新解析逻辑使无关的几千个缓存项失效。
        public var parserRevision: Int?
        public var threadID: String?
        public var parentID: String?
        public var project: String?
        /// 对文件标识和已消费前缀的多处样本做摘要，检测常见轮换或重写。
        public var tailDigest: UInt64?
        // 仅参与 T3 对账的 Codex 线程需要这些字段。旧缓存可直接读取。
        var t3Ledger: T3CodexSamples.NativeLedger?
        var t3Inputs: String?
        var t3Samples: [T3CodexSamples.Record]?
        public init(size: Int64, mtime: Double, buckets: [UsageBucket], offset: Int64 = 0,
                    lastModel: String? = nil, lastProvider: String? = nil, lastTotalSig: String? = nil,
                    parserRevision: Int? = nil, threadID: String? = nil, parentID: String? = nil, project: String? = nil,
                    tailDigest: UInt64? = nil) {
            self.size = size
            self.mtime = mtime
            self.buckets = buckets
            self.offset = offset
            self.lastModel = lastModel
            self.lastProvider = lastProvider
            self.lastTotalSig = lastTotalSig
            self.parserRevision = parserRevision
            self.threadID = threadID
            self.parentID = parentID
            self.project = project
            self.tailDigest = tailDigest
        }
    }
    public var version: Int = 9   // v9: 支持 Codex 重复 token_count 去重与 >272K 长上下文分桶标记，旧缓存需重建
    /// 分桶只保存本地日期和小时，跨时区后需要从日志的原始时间戳重建。
    var timeZone: String? = TimeZone.current.identifier
    public var entries: [String: Entry] = [:]
    /// 仅本轮扫描有效、不落盘的会话分桶（如 OpenMausBot 进行中回合的实时用量）。
    /// 不写入磁盘快照，避免实时数据被固化进缓存或触发每轮全量保存。
    var transientEntries: [String: Entry] = [:]
    /// 本次会话是否有新解析（决定是否值得写回磁盘），不持久化
    public var dirty: Bool = false
    var changedPaths = Set<String>()
    var diskState: CacheDiskState?
    /// 仅在本轮检测保存时发生的并发合并。跨轮比较使用稳定的磁盘指纹。
    public private(set) var snapshotID = UUID()
    public struct Revision: Equatable, Sendable {
        var base: CacheDiskState.Stamp?
        var delta: CacheDiskState.Stamp?
        var transient: UUID?
    }
    public var revision: Revision {
        Revision(base: diskState?.base, delta: diskState?.delta, transient: diskState == nil ? snapshotID : nil)
    }
    var sessionPaths: [String] = []

    /// 同进程的快速复用判断。即使文件总数未变，移出和恢复的文件也可能命中不同的旧缓存。
    /// 分桶来自字典，遍历顺序不稳定。摘要不落盘，不用它判断是否需要重读某个文件。
    public func usageSignature(_ buckets: [UsageBucket]) -> Int {
        var value = buckets.reduce(0) { $0 &+ $1.hashValue }
        for path in sessionPaths { value &+= path.hashValue }
        return value
    }

    /// 大型缓存只在扫描时持有。正常大小的快照可复用，省去下一次反序列化。
    public var canKeepInMemory: Bool {
        guard let state = diskState, let base = state.base else { return false }
        return base.size + (state.delta?.size ?? 0) <= 32 << 20
    }

    /// 线程 id → 模型名。Codex 的子智能体会话文件不记录模型，
    /// 只能靠父线程继承；这里持久化映射，避免每次都重建。
    public var threadModels: [String: String]?

    private enum CodingKeys: String, CodingKey { case version, entries, threadModels, timeZone }

    public init() {}

    public static let cacheDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenMeter", isDirectory: true)
    }()
    public static var url: URL { cacheDir.appendingPathComponent("scan-v1.json") }

    static func tailDigest(path: String, at offset: Int64) -> UInt64? {
        guard offset > 0, let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        var hash = UInt64(14695981039346656037) ^ inode
        // 小文件完整覆盖。大日志最多读 12 KiB，保留增量扫描的成本上界。
        let length: Int64 = offset <= 12288 ? offset : 4096
        let positions = length == offset ? [0] : [0, (offset - length) / 2, offset - length]
        for position in positions {
            guard (try? file.seek(toOffset: UInt64(position))) != nil,
                  let data = try? file.read(upToCount: Int(length)), data.count == length else { return nil }
            hash = data.reduce(hash) { ($0 ^ UInt64($1)) &* 1099511628211 }
        }
        return hash
    }

    mutating func put(_ entry: Entry, for path: String) {
        entries[path] = entry
        changedPaths.insert(path)
        dirty = true
    }

    /// SQLite 库的指纹：db 本身 + 同名 `-wal`。
    /// WAL 模式下新写入先落到 `-wal`，checkpoint 之前 db 的 size/mtime 都不变，
    /// 只看 db 会让缓存永久返回旧桶（表现为「用量数字不更新」）。
    public static func dbFingerprint(path: String) -> (size: Int64, mtime: Double)? {
        guard let base = fingerprint(path: path) else { return nil }
        guard let wal = fingerprint(path: path + "-wal") else { return base }
        return (base.size + wal.size, max(base.mtime, wal.mtime))
    }

    /// SQLite 库专用：指纹命中才返回缓存桶
    public func cachedBuckets(dbPath: String) -> [UsageBucket]? {
        guard let e = entries[dbPath], let fp = Self.dbFingerprint(path: dbPath) else { return nil }
        guard e.size == fp.size, abs(e.mtime - fp.mtime) < 0.001 else { return nil }
        return e.buckets
    }

    /// 只有解析器版本匹配时才复用 SQLite 桶；版本升级后自动重读一次。
    public func cachedBuckets(dbPath: String, parserRevision: Int) -> [UsageBucket]? {
        guard let e = entries[dbPath], e.parserRevision == parserRevision else { return nil }
        return cachedBuckets(dbPath: dbPath)
    }

    public mutating func store(dbPath: String, buckets: [UsageBucket]) {
        guard let fp = Self.dbFingerprint(path: dbPath) else { return }
        put(Entry(size: fp.size, mtime: fp.mtime, buckets: buckets), for: dbPath)
    }

    public mutating func store(dbPath: String, buckets: [UsageBucket], parserRevision: Int) {
        guard let fp = Self.dbFingerprint(path: dbPath) else { return }
        put(Entry(size: fp.size, mtime: fp.mtime, buckets: buckets, parserRevision: parserRevision), for: dbPath)
    }

    public static func fingerprint(path: String) -> (size: Int64, mtime: Double)? {
        // 目录遍历时已经拿到属性就直接用，省掉一次 stat（7000 文件能省 20~40ms）
        if let cached = SourcePaths.cachedAttr(path) { return cached }
        return currentFingerprint(path: path)
    }

    /// 不经过枚举缓存，用于独立重算和读前/读后核对。
    static func currentFingerprint(path: String) -> (size: Int64, mtime: Double)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 ?? (attrs[.size] as? NSNumber)?.int64Value,
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return (size, mtime.timeIntervalSince1970)
    }

    /// 用调用方已取得的指纹判断（避免重复 stat）
    public func cachedBuckets(path: String, size: Int64, mtime: Double) -> [UsageBucket]? {
        guard let e = entries[path],
              e.size == size, abs(e.mtime - mtime) < 0.001 else { return nil }
        return e.buckets
    }

    /// 若文件未变化返回缓存桶（可能为空数组，表示该文件确实无用量）；未变化才返回，否则 nil
    public func cachedBuckets(path: String) -> [UsageBucket]? {
        guard let e = entries[path],
              let fp = Self.fingerprint(path: path),
              e.size == fp.size, abs(e.mtime - fp.mtime) < 0.001 else { return nil }
        return e.buckets
    }

    /// 只有解析器版本匹配时才复用文件桶；版本升级后自动重读一次。
    public func cachedBuckets(path: String, parserRevision: Int) -> [UsageBucket]? {
        guard let e = entries[path], e.parserRevision == parserRevision else { return nil }
        return cachedBuckets(path: path)
    }

    public mutating func store(path: String, buckets: [UsageBucket]) {
        guard let fp = Self.fingerprint(path: path) else { return }
        put(Entry(size: fp.size, mtime: fp.mtime, buckets: buckets, offset: fp.size), for: path)
    }

    public mutating func store(path: String, buckets: [UsageBucket], parserRevision: Int) {
        guard let fp = Self.fingerprint(path: path) else { return }
        put(Entry(size: fp.size, mtime: fp.mtime, buckets: buckets, offset: fp.size,
                  parserRevision: parserRevision), for: path)
    }

    public mutating func store(path: String, buckets: [UsageBucket], offset: Int64,
                               lastModel: String? = nil, lastTotalSig: String? = nil) {
        // 空桶也可以落盘：条目只在「解析完成」后写入，空结果代表该文件确实没有用量。
        // （历史上曾因 App 与 CLI 并发写半成品缓存导致空桶被当有效缓存，现已用串行落盘 + 全量原子写修复）

        guard let fp = Self.fingerprint(path: path) else { return }
        put(Entry(size: fp.size, mtime: fp.mtime, buckets: buckets,
                  offset: offset, lastModel: lastModel, lastTotalSig: lastTotalSig), for: path)
    }

    /// P0 迁移：旧缓存里 project == "-" 的桶没有未归属原因（unassigned == nil），
    /// 丢掉这些条目让对应数据源重解析（只影响含未归属桶的少量文件，不是全量重扫）。
    /// 迁移后的桶一定会带上原因（BucketBuilder 兜底为 .unknown），不会反复触发。
    public mutating func dropLegacyUnassignedEntries() {
        let stale = entries.filter { _, e in
            e.buckets.contains { $0.project == "-" && $0.unassigned == nil }
        }.keys
        for path in stale { dropEntry(path: path) }
    }

    /// 项目归类规则变更时：丢掉「未归属临时目录」与「已按规则归类」的条目，让它们按新规则重解析。
    /// 其它真实项目的缓存不受影响（不触发全量重扫）。
    public mutating func dropEntriesAffectedByProjectRules() {
        let affected = entries.filter { _, e in
            e.buckets.contains { $0.projectFromRule || $0.project == "-" }
        }.keys
        for path in affected { dropEntry(path: path) }
    }

    /// 丢掉某个文件的缓存条目，强制下次重新解析。
    /// 用于「解析逻辑升级了，但文件本身没变」的情况——否则会一直用旧结果。
    public mutating func dropEntry(path: String) {
        guard entries.removeValue(forKey: path) != nil else { return }
        changedPaths.insert(path)
        dirty = true
    }

    /// 清理磁盘上已不存在的历史文件缓存，避免 scan-v1.json 无限膨胀
    public mutating func pruneMissingEntries() {
        let fm = FileManager.default
        let missing = entries.keys.filter { !fm.fileExists(atPath: $0) }
        guard !missing.isEmpty else { return }
        for k in missing { dropEntry(path: k) }
    }

    public func cachedEntry(path: String) -> Entry? {
        entries[path]
    }

    /// 仅当文件指纹未变时返回条目（含 offset，即使 buckets 为空也可用于增量解析）
    public func freshEntry(path: String) -> Entry? {
        guard let fp = Self.fingerprint(path: path), let e = entries[path] else { return nil }
        guard e.size == fp.size, abs(e.mtime - fp.mtime) < 0.001 else { return nil }
        return e
    }

    /// 更新条目（保留增量 offset 与解析上下文）
    public mutating func update(path: String, buckets: [UsageBucket], offset: Int64,
                                lastModel: String? = nil, lastTotalSig: String? = nil) {
        store(path: path, buckets: buckets, offset: offset, lastModel: lastModel, lastTotalSig: lastTotalSig)
    }
}
