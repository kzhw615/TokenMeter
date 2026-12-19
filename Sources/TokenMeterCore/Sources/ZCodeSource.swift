#if os(macOS)
import Foundation
import SQLite3

/// ZCode：~/.zcode/cli/db/db.sqlite 的 model_usage 表
public struct ZCodeSource: UsageSource {
    public var id: String { "zcode" }
    public var displayName: String { "ZCode" }
    public var enabledByDefault: Bool { true }

    public init() {}

    public func scan(cache: inout ScanCache) -> ScanResult {
        let dbPath = SourcePaths.expand("~/.zcode/cli/db/db.sqlite")
        guard FileManager.default.fileExists(atPath: dbPath) else { return ScanResult() }
        // 指纹含 -wal：WAL 未 checkpoint 时 db 的 size/mtime 不变，只看 db 会一直读旧桶
        if let cached = cache.cachedBuckets(dbPath: dbPath) {
            // 旧版本还没有做项目归属，缓存里全是 "-"。数据库没变 → 指纹命中 → 永远读不到
            // 项目名。这里检测到「全部未归属」就丢掉缓存重算一次。
            // marker 记住已试过：会话确实没写 directory 时不写 marker 就会每轮都全表重解析
            // （Codex / WorkBuddy 早就用同样的 marker 修过）。
            let allUnassigned = !cached.isEmpty && cached.allSatisfy { $0.project == "-" }
            let markKey = "__zcodeproj:\(dbPath)"
            if !allUnassigned || cache.threadModels?[markKey] != nil {
                return ScanResult(buckets: cached, files: 1)
            }
            cache.threadModels = (cache.threadModels ?? [:]).merging([markKey: "1"]) { _, new in new }
            cache.dropEntry(path: dbPath)
        }
        let buckets = parse(dbPath: dbPath)
        cache.store(dbPath: dbPath, buckets: buckets)
        return ScanResult(buckets: buckets, files: 1)
    }

    /// 供单元测试直接喂一个构造好的数据文件（正式路径由 scan 调 private parse）
    public func parseForTest(dbPath: String) -> [UsageBucket] { parse(dbPath: dbPath) }

    private func parse(dbPath: String) -> [UsageBucket] {
        var builders: [String: BucketBuilder] = [:]
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [] }
        defer { sqlite3_close(db) }
        // session.directory 是会话所在目录，用它归属项目；取不到时退回 "-"
        let sql = """
        SELECT m.model_id, m.started_at, m.input_tokens, m.output_tokens, m.reasoning_tokens,
               m.cache_creation_input_tokens, m.cache_read_input_tokens,
               coalesce(nullif(s.directory,''), nullif(s.path,''))
        FROM model_usage m
        LEFT JOIN session s ON s.id = m.session_id
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let model = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "unknown"
            let startedAt = sqlite3_column_int64(stmt, 1)
            let counts = TokenCounts(
                input: sqlite3_column_int64(stmt, 2),
                output: sqlite3_column_int64(stmt, 3) + sqlite3_column_int64(stmt, 4),
                cacheRead: sqlite3_column_int64(stmt, 6),
                cacheWrite: sqlite3_column_int64(stmt, 5)
            )
            guard counts.total > 0 else { continue }
            let date = startedAt > 0 ? JSONUtil.dateFromMillis(startedAt) : Date()
            let resolution = sqlite3_column_text(stmt, 7).map { ProjectName.resolve(String(cString: $0)) }
                ?? ProjectName.Resolution(name: "-", unassigned: .unknown)
            let key = resolution.name + "|" + (resolution.unassigned?.rawValue ?? "")
            let builder = builders[key] ?? {
                let b = BucketBuilder(tool: "ZCode"); b.setProject(resolution); builders[key] = b; return b
            }()
            builder.add(date: date, model: model, counts: counts)
        }
        return builders.values.flatMap(\.buckets)
    }
}
#endif
