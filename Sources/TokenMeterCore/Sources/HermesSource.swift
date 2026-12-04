#if os(macOS)
import Foundation
import SQLite3

/// Hermes：~/.hermes/state.db 与 ~/.hermes/profiles/*/state.db 的 session_model_usage 表
public struct HermesSource: UsageSource {
    public var id: String { "hermes" }
    public var displayName: String { "Hermes" }
    public var enabledByDefault: Bool { true }

    public init() {}

    /// Hermes 的用量库：只认根库 + profiles/*/state.db。
    /// 不做全目录递归：~/.hermes 下有 installs/cache/tools 共十万级文件，
    /// 而且 state-snapshots/*/state.db 是备份，递归进去会重复计数。
    public static func stateDBPaths() -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        let root = SourcePaths.expand("~/.hermes/state.db")
        if fm.fileExists(atPath: root) { out.append(root) }
        let profilesDir = SourcePaths.expand("~/.hermes/profiles")
        if let names = try? fm.contentsOfDirectory(atPath: profilesDir) {
            for name in names {
                let p = profilesDir + "/" + name + "/state.db"
                if fm.fileExists(atPath: p) { out.append(p) }
            }
        }
        return out
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let dbs = Self.stateDBPaths()
        let builder = BucketBuilder(tool: "Hermes")
        var files = 0
        for dbPath in dbs {
            guard FileManager.default.fileExists(atPath: dbPath) else { continue }
            files += 1
            if let cached = cache.cachedBuckets(dbPath: dbPath) {
                builder.merge(cached)
                continue
            }
            let buckets = parse(dbPath: dbPath)
            cache.store(dbPath: dbPath, buckets: buckets)
            builder.merge(buckets)
        }
        return ScanResult(buckets: builder.buckets, files: files)
    }

    /// 供单元测试直接喂一个构造好的数据文件（正式路径由 scan 调 private parse）
    public func parseForTest(dbPath: String) -> [UsageBucket] { parse(dbPath: dbPath) }

    private func parse(dbPath: String) -> [UsageBucket] {
        var builders: [String: BucketBuilder] = [:]
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [] }
        defer { sqlite3_close(db) }
        // sessions 表里有 cwd / git_repo_root，用它把用量归到项目（取不到时退回 "-"）
        let sql = """
        SELECT u.model, u.input_tokens, u.output_tokens, u.cache_read_tokens, u.cache_write_tokens, u.last_seen,
               coalesce(nullif(s.git_repo_root,''), nullif(s.cwd,''))
        FROM session_model_usage u
        LEFT JOIN sessions s ON s.id = u.session_id
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let model = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "unknown"
            let counts = TokenCounts(
                input: sqlite3_column_int64(stmt, 1),
                output: sqlite3_column_int64(stmt, 2),
                cacheRead: sqlite3_column_int64(stmt, 3),
                cacheWrite: sqlite3_column_int64(stmt, 4)
            )
            guard counts.total > 0 else { continue }
            let ts = sqlite3_column_double(stmt, 5)
            let date = ts > 0 ? Date(timeIntervalSince1970: ts) : Date()
            // cwd 常常是家目录，那种情况按未归属处理，别造出一个叫「kzhw」的项目
            let project = sqlite3_column_text(stmt, 6).map { ProjectName.fromPath(String(cString: $0)) } ?? "-"
            let builder = builders[project] ?? {
                let b = BucketBuilder(tool: "Hermes"); b.project = project; builders[project] = b; return b
            }()
            builder.add(date: date, model: model, counts: counts)
        }
        return builders.values.flatMap(\.buckets)
    }
}
#endif
