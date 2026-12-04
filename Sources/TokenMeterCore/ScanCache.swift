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
        /// 增量解析时沿用的去重签名（Codex 相邻重复 total_token_usage 去重）
        public var lastTotalSig: String?
        public init(size: Int64, mtime: Double, buckets: [UsageBucket], offset: Int64 = 0,
                    lastModel: String? = nil, lastTotalSig: String? = nil) {
            self.size = size
            self.mtime = mtime
            self.buckets = buckets
            self.offset = offset
            self.lastModel = lastModel
            self.lastTotalSig = lastTotalSig
        }
    }
    public var version: Int = 9   // v9: 支持 Codex 重复 token_count 去重与 >272K 长上下文分桶标记，旧缓存需重建
    public var entries: [String: Entry] = [:]
    /// 本次会话是否有新解析（决定是否值得写回磁盘），不持久化
    public var dirty: Bool = false

    /// 线程 id → 模型名。Codex 的子智能体会话文件不记录模型，
    /// 只能靠父线程继承；这里持久化映射，避免每次都重建。
    public var threadModels: [String: String]?

    private enum CodingKeys: String, CodingKey { case version, entries, threadModels }

    public init() {}

    public static let cacheDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenMeter", isDirectory: true)
    }()
    public static var url: URL { cacheDir.appendingPathComponent("scan-v1.json") }

    public static func load() -> ScanCache {
        guard let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(ScanCache.self, from: data),
              // v5+ 兼容：会话维度是从缓存分桶现场派生的，不进缓存结构，
              // 因此升级不会触发全量重建
              c.version >= 9 else { return ScanCache() }
        return c
    }

    public func save() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.cacheDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        if let data = try? enc.encode(self) {
            try? data.write(to: Self.url, options: .atomic)
        }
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
        guard let fp = Self.dbFingerprint(path: dbPath), let e = entries[dbPath] else { return nil }
        guard e.size == fp.size, abs(e.mtime - fp.mtime) < 0.001 else { return nil }
        return e.buckets
    }

    public mutating func store(dbPath: String, buckets: [UsageBucket]) {
        guard let fp = Self.dbFingerprint(path: dbPath) else { return }
        entries[dbPath] = Entry(size: fp.size, mtime: fp.mtime, buckets: buckets)
        dirty = true
    }

    public static func fingerprint(path: String) -> (size: Int64, mtime: Double)? {
        // 目录遍历时已经拿到属性就直接用，省掉一次 stat（7000 文件能省 20~40ms）
        if let cached = SourcePaths.cachedAttr(path) { return cached }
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
        guard let fp = Self.fingerprint(path: path),
              let e = entries[path],
              e.size == fp.size, abs(e.mtime - fp.mtime) < 0.001 else { return nil }
        return e.buckets
    }

    public mutating func store(path: String, buckets: [UsageBucket]) {
        store(path: path, buckets: buckets, offset: Self.fingerprint(path: path)?.size ?? 0)
    }

    public mutating func store(path: String, buckets: [UsageBucket], offset: Int64,
                               lastModel: String? = nil, lastTotalSig: String? = nil) {
        // 空桶也可以落盘：条目只在「解析完成」后写入，空结果代表该文件确实没有用量。
        // （历史上曾因 App 与 CLI 并发写半成品缓存导致空桶被当有效缓存，现已用串行落盘 + 全量原子写修复）

        guard let fp = Self.fingerprint(path: path) else { return }
        entries[path] = Entry(size: fp.size, mtime: fp.mtime, buckets: buckets,
                              offset: offset, lastModel: lastModel, lastTotalSig: lastTotalSig)
        dirty = true
    }

    /// 丢掉某个文件的缓存条目，强制下次重新解析。
    /// 用于「解析逻辑升级了，但文件本身没变」的情况——否则会一直用旧结果。
    public mutating func dropEntry(path: String) {
        guard entries.removeValue(forKey: path) != nil else { return }
        dirty = true
    }

    /// 清理磁盘上已不存在的历史文件缓存，避免 scan-v1.json 无限膨胀
    public mutating func pruneMissingEntries() {
        let fm = FileManager.default
        let missing = entries.keys.filter { !fm.fileExists(atPath: $0) }
        guard !missing.isEmpty else { return }
        for k in missing { entries.removeValue(forKey: k) }
        dirty = true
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
        guard let fp = Self.fingerprint(path: path) else { return }
        entries[path] = Entry(size: fp.size, mtime: fp.mtime, buckets: buckets,
                              offset: offset, lastModel: lastModel, lastTotalSig: lastTotalSig)
        dirty = true
    }
}
