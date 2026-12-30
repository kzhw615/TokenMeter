#if os(macOS)
import Foundation
import SQLite3

/// Antigravity（Google 的 agentic IDE）用量。
///
/// 数据在 `~/.gemini/<antigravity|antigravity-ide|antigravity-cli>/brain/<会话 id>/
/// .system_generated/logs/transcript_full.jsonl`：
///
///     {"type":"PLANNER_RESPONSE","model":"gemini-4-neon-xhigh","created_at":"2026-11-21T18:01:48Z",
///      "input_tokens":23720,"cache_read_tokens":0,"output_tokens":319, ...}
///
/// 注意 logs/chunks/ 下是同样内容的切片，扫了会重复计量，只读 transcript*.jsonl。
public struct AntigravitySource: UsageSource {
    public var id: String { "antigravity" }
    public var displayName: String { "Antigravity" }
    public var enabledByDefault: Bool { true }

    private let paths: AgentLogPaths
    public init(paths: AgentLogPaths = AgentLogPaths()) { self.paths = paths }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let builder = BucketBuilder(tool: "Antigravity")
        var files: [String] = []
        let bases = paths.antigravityBases
        // 同一会话可能在原生目录与多个 ACP 配置间迁移。只取一份用量记录最完整的转录。
        var chosen: [String: (base: String, path: String)] = [:]
        for base in bases {
            for path in Self.transcriptFiles(base: base) {
                guard let id = Self.conversationID(path: path) else { continue }
                let alternate = path.hasSuffix("/transcript_full.jsonl") ? "transcript.jsonl" : "transcript_full.jsonl"
                cache.dropEntry(path: (path as NSString).deletingLastPathComponent + "/" + alternate)
                if let prior = chosen[id] {
                    if priority(path, cache: cache) <= priority(prior.path, cache: cache) {
                        cache.dropEntry(path: path)
                        continue
                    }
                    cache.dropEntry(path: prior.path)
                }
                chosen[id] = (base, path)
            }
        }
        guard !chosen.isEmpty else { return ScanResult() }
        let dbg = ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil
        let byBase = Dictionary(grouping: chosen, by: { $0.value.base })
        // 命中空桶时没有需要归属的用量。只使用本次枚举已拿到的指纹，
        // 对这些文件不再二次采样，避免解析新追加的内容时缺少对应的映射。
        var toResolve = chosen
        if !dbg {
            for (id, file) in chosen where cache.entries[file.path]?.buckets.isEmpty == true {
                if let fp = SourcePaths.cachedAttr(file.path),
                   cache.cachedBuckets(path: file.path, size: fp.size, mtime: fp.mtime)?.isEmpty == true {
                    toResolve.removeValue(forKey: id)
                }
            }
        }
        let projectMaps = Self.projectMaps(bases: bases, chosen: toResolve, load: Self.projectMap)
        for base in bases {
            guard let group = byBase[base] else { continue }
            let transcripts = group.compactMap { id, file -> String? in
                files.append(file.path)
                guard toResolve[id] != nil else {
                    ScanProgressReporter.current?.bump()
                    return nil
                }
                return file.path
            }
            guard !transcripts.isEmpty else { continue }
            let projects = projectMaps[base] ?? [:]
            if dbg {
                let browserCount = projects.values.filter { $0.name == "浏览器会话" }.count
                let text = "DBG antigravity base=\(base) 映射=\(projects.count) 浏览器会话=\(browserCount)\n"
                FileHandle.standardError.write(Data(text.utf8))
            }
            let prints = SourcePaths.parallelFingerprints(transcripts)
            var toParse: [String] = []
            for (i, path) in transcripts.enumerated() {
                if let fp = prints[i],
                   let cached = cache.cachedBuckets(path: path, size: fp.size, mtime: fp.mtime),
                   !Self.needsRecompute(cached, path: path, projects: projects) {
                    ScanProgressReporter.current?.bump()
                    builder.merge(cached)
                } else {
                    toParse.append(path)
                }
            }
            BoundedParallel.chunkedMap(toParse, chunkSize: 16, transform: { path in
                let buckets = self.parse(path: path, projects: projects)
                ScanProgressReporter.current?.bump()
                return buckets
            }, handle: { path, buckets in
                if dbg {
                    let un = buckets.filter { $0.project == "-" }.count
                    let text = "DBG antigravity parse \(Self.conversationID(path: path) ?? "?") 项目=\(buckets.first?.project ?? "none") 未归属桶=\(un)\n"
                    FileHandle.standardError.write(Data(text.utf8))
                }
                cache.store(path: path, buckets: buckets)
                builder.merge(buckets)
            })
        }
        return ScanResult(buckets: builder.buckets, files: files.count, sessionPaths: files)
    }

    /// 只在跨目录出现相同会话 ID 时比较。旧目录的 full 可能早已停止更新。
    private func priority(_ path: String, cache: ScanCache) -> (Int, Int, Double) {
        let fp = ScanCache.fingerprint(path: path)
        let buckets = cache.cachedBuckets(path: path) ?? parse(path: path, projects: [:])
        let requests = buckets.reduce(0) { $0 + $1.requests }
        return (requests, path.hasSuffix("/transcript_full.jsonl") ? 1 : 0, fp?.mtime ?? 0)
    }

    /// brain/<会话 id>/.system_generated/logs/ 下的完整转录（不含 chunks/ 切片）
    static func transcriptFiles(base: String) -> [String] {
        let fm = FileManager.default
        let brain = base + "/brain"
        guard let sessions = try? fm.contentsOfDirectory(atPath: brain) else { return [] }
        let cutoff = SourcePaths.recentOnlyCutoff
        var out: [String] = []
        for s in sessions {
            let logs = "\(brain)/\(s)/.system_generated/logs"
            for name in ["transcript_full.jsonl", "transcript.jsonl"] {
                let p = "\(logs)/\(name)"
                let url = URL(fileURLWithPath: p)
                guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = vals.contentModificationDate else { continue }
                if vals.fileSize == 0 { continue }
                if let cutoff, mtime < cutoff { break }
                if let size = vals.fileSize {
                    SourcePaths.rememberAttr(p, size: Int64(size), mtime: mtime.timeIntervalSince1970)
                }
                out.append(p)
                break
            }
        }
        return out
    }

    /// 先解析有入选转录的配置。只有本地映射缺失时，才按原配置顺序跨库补名。
    static func projectMaps(bases: [String], chosen: [String: (base: String, path: String)],
                            load: (String) -> [String: ProjectName.Resolution])
        -> [String: [String: ProjectName.Resolution]] {
        let selected = Set(chosen.values.map(\.base))
        var maps: [String: [String: ProjectName.Resolution]] = [:]
        for base in bases where selected.contains(base) { maps[base] = load(base) }

        // 本地的 "-" 带有未归属原因，不能用其他目录的同名会话覆盖。
        var missing = chosen.compactMap { id, file in
            maps[file.base]?[id] == nil ? (id: id, owner: file.base) : nil
        }
        for base in bases {
            if missing.isEmpty { break }
            let candidates = maps[base] ?? load(base)
            if candidates.isEmpty { continue }
            missing.removeAll { item in
                guard let value = candidates[item.id], value.name != "-" else { return false }
                maps[item.owner]?[item.id] = value
                return true
            }
        }
        return maps
    }

    /// 会话 id → 项目名。
    ///
    /// 数据源是 conversation_summaries：
    ///   - workspace_uris：file:// 数组，取第一个工作区
    ///   - agent_name = "browser"：Antigravity 的浏览器 agent 会话，本来就没有 workspace
    ///   - project_id：同一项目下所有会话共享。没有 workspace 的会话可以借同项目的
    ///     其他会话推断出项目名；整个项目都没 workspace 时，只要其中有浏览器会话，
    ///     就把它们都归到「浏览器会话」，避免看起来像解析失败。
    static func projectMap(base: String) -> [String: ProjectName.Resolution] {
        let dbPath = base + "/conversation_summaries.db"
        guard FileManager.default.fileExists(atPath: dbPath) else { return [:] }
        // 这个库是 WAL 模式且 WAL 可能很大：
        // 只读连接无法创建 -shm，第一次 prepare 就会报 "unable to open database file"(rc=14)，
        // 项目归属会全部丢失。所以优先读写打开（只碰 -shm/-wal），失败再退回只读。
        guard let db = SourceDatabase.open(dbPath, flags: SQLITE_OPEN_READWRITE)
                ?? SourceDatabase.open(dbPath) else { return [:] }
        defer { sqlite3_close(db) }

        // 老库里没有 agent_name / project_id 列，先用 PRAGMA 探测，缺列时补空串
        let cols = columnNames(db: db, table: "conversation_summaries")
        let agentExpr = cols.contains("agent_name") ? "COALESCE(agent_name,'')" : "''"
        let projExpr = cols.contains("project_id") ? "COALESCE(project_id,'')" : "''"
        let sql = "SELECT conversation_id, workspace_uris, \(agentExpr), \(projExpr) FROM conversation_summaries"

        var rows: [(id: String, workspace: String, agent: String, project: String)] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            guard !id.isEmpty else { continue }
            rows.append((id,
                         sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "",
                         sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? "",
                         sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""))
        }

        // 第一轮：直接能从 workspace 得到名字的会话，并按 project_id 汇总
        var out: [String: ProjectName.Resolution] = [:]
        // project_id → 已知项目名集合。Antigravity CLI 的会话常共用 default-cli-project，
        // 同一个 project_id 下可能对应多个不同工作区：只有唯一名字时才允许借名。
        var projectNames: [String: Set<String>] = [:]
        var projectHasBrowser: Set<String> = []
        for r in rows {
            if let res = workspaceResolution(r.workspace) {
                out[r.id] = res
                if !r.project.isEmpty, res.name != "-" {
                    projectNames[r.project, default: []].insert(res.name)
                }
            }
            if r.agent == "browser" && !r.project.isEmpty { projectHasBrowser.insert(r.project) }
        }
        // 第二轮：没 workspace 的会话借同项目唯一的名字；整个项目只有浏览器会话就归到「浏览器会话」
        for r in rows where out[r.id] == nil {
            if let names = projectNames[r.project], names.count == 1, let name = names.first {
                out[r.id] = ProjectName.Resolution(name: name)
            } else if r.agent == "browser" || projectHasBrowser.contains(r.project) {
                out[r.id] = ProjectName.Resolution(name: "浏览器会话")
            }
        }
        return out
    }

    /// workspace_uris（file:// 数组）→ 项目解析结果（含「家目录 / 临时目录」等未归属原因）
    static func workspaceResolution(_ raw: String) -> ProjectName.Resolution? {
        guard !raw.isEmpty, raw != "[]",
              let data = raw.data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [String],
              let first = list.first else { return nil }
        let path = first.hasPrefix("file://") ? String(first.dropFirst(7)) : first
        // 通用路径解析：/项目/runs/<flow>/<请求 id> 归回项目；file://~ 归「家目录」；临时目录归「临时目录」
        let res = ProjectName.resolve(path)
        return res.name.isEmpty ? nil : res
    }

    /// 读表的列名（老库缺列时用来降级）
    static func columnNames(db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 1) { out.insert(String(cString: c)) }
        }
        return out
    }

    /// 会话现在能归属了、但缓存里还是未归属 → 这一份要重算
    /// （浏览器会话是新加的分类，老缓存不会自动更新）
    /// 另外项目名规则升级后（runs 目录归回项目、临时目录改未归属），与缓存不一致也要重算。
    static func needsRecompute(_ cached: [UsageBucket], path: String, projects: [String: ProjectName.Resolution]) -> Bool {
        guard let id = conversationID(path: path), let want = projects[id] else { return false }
        return cached.contains { b in
            if b.project != want.name { return true }
            // project == "-" 时原因变了也要重算（如家目录 / 临时目录分类）
            if want.name == "-" { return (b.unassigned ?? .unknown) != (want.unassigned ?? .unknown) }
            return false
        }
    }

    /// 路径里的会话 id：.../brain/<id>/.system_generated/logs/xxx.jsonl
    static func conversationID(path: String) -> String? {
        let parts = path.components(separatedBy: "/brain/")
        guard parts.count == 2 else { return nil }
        return parts[1].components(separatedBy: "/").first
    }

    public func parseForTest(path: String, projects: [String: ProjectName.Resolution] = [:]) -> [UsageBucket] {
        parse(path: path, projects: projects)
    }

    private func parse(path: String, projects: [String: ProjectName.Resolution]) -> [UsageBucket] {
        guard let reader = LineReader(path: path) else { return [] }
        let conversation = Self.conversationID(path: path) ?? ""
        let project = projects[conversation]

        let builder = BucketBuilder(tool: "Antigravity")
        if let project { builder.setProject(project) }
        // 在解码前排除不含用量的行，避免把大段工具结果和用户输入转成 String。
        reader.forEachLine(where: {
            $0.count > 40 && JSONUtil.bytesContain($0, "\"input_tokens\"")
                && JSONUtil.bytesContain($0, "PLANNER_RESPONSE")
        }) { line in
            // 字节命中只是候选，仍保留原来的 Unicode 字符串检查。
            guard line.count > 40,
                  line.contains("\"input_tokens\""),
                  line.contains("PLANNER_RESPONSE"),
                  let o = JSONUtil.object(line) else { return }
            let input = JSONUtil.int(o, "input_tokens")
            let output = JSONUtil.int(o, "output_tokens")
            let cacheRead = JSONUtil.int(o, "cache_read_tokens")
            let cacheWrite = JSONUtil.intOrNil(o, "cache_creation_tokens")
                ?? JSONUtil.intOrNil(o, "cache_write_tokens") ?? 0
            let counts = TokenCounts(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
            guard counts.total > 0 else { return }
            let model = JSONUtil.string(o, "model").flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
            let date = JSONUtil.date(o, "created_at") ?? Date()
            builder.add(date: date, model: model, counts: counts)
        }
        return builder.buckets
    }

    private static let isoLock = NSLock()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// created_at 形如 2026-11-21T18:01:48Z（UTC）
    static func parseISO(_ s: String) -> Date? {
        isoLock.withLock {
            isoPlain.date(from: s) ?? isoFrac.date(from: s)
        }
    }
}
#endif
