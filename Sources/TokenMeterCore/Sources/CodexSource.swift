import Foundation

/// Codex CLI / Desktop：~/.codex/sessions/**/rollout-*.jsonl（含 archived_sessions）
/// event_msg.payload.type == "token_count" 的 info.last_token_usage 为单次调用增量
///
/// 模型名来源有三层，因为不同版本的写法不一样：
/// 1. `payload.model`（字符串）
/// 2. `payload.thread_settings.model` / `payload.turn_context.model`
/// 3. `payload.base_instructions.provenance.model`（旧版）
/// 4. 子智能体会话（`thread_source: subagent`）的 session_meta 里**没有**模型字段，
///    只能按 `parent_thread_id` 从父线程继承（映射持久化在 ScanCache.threadModels）
public struct CodexSource: UsageSource {
    public var id: String { "codex" }
    public var displayName: String { "Codex" }
    public var enabledByDefault: Bool { true }

    private let base: String
    private let sampleRoot: String?
    public init(baseDir: String? = nil) {
        base = baseDir ?? ProcessInfo.processInfo.environment["TOKENMETER_CODEX_DIR"] ?? "~/.codex"
        // 指到隔离的 Codex 目录时，不能混入当前账号的 T3 用量。
        // .codex 可能还不存在，只解析父目录的 /var 与 /private/var 等别名。
        let root = URL(fileURLWithPath: SourcePaths.expand(base), isDirectory: true)
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let isDefault = base == "~/.codex" || (root.lastPathComponent == ".codex"
            && root.deletingLastPathComponent().resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().path)
        sampleRoot = baseDir == nil && isDefault ? AgentLogPaths().codexSamples : nil
    }

    init(baseDir: String, sampleRoot: String) {
        base = baseDir
        self.sampleRoot = sampleRoot
    }

    public func logFiles() -> [String] {
        // 一次遍历同时匹配两种后缀 × 两个目录（原来是 4 次全树遍历）
        return SourcePaths.files(under: ["\(base)/sessions", "\(base)/archived_sessions"],
                                 suffixes: [".jsonl", ".jsonl.zst"])
    }

    /// 一次解析的结果（含线程归属，供子会话继承模型）
    struct Parsed {
        var buckets: [UsageBucket]
        var model: String
        var threadID: String?
        var parentID: String?
        var lastTotalSig: String?
        var project = "-"
        var offset: Int64 = 0
        var readOK = true
        var ledger: T3CodexSamples.NativeLedger?
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let files = logFiles()
        let samples = T3CodexSamples(root: sampleRoot, cache: cache)
        let builder = BucketBuilder(tool: displayName)
        var threadModels = cache.threadModels ?? [:]
        typealias Job = (path: String, size: Int64, mtime: Double, old: ScanCache.Entry?)
        var jobs: [Job] = []
        var waiting: [(path: String, entry: ScanCache.Entry)] = []
        var failed = samples.failed
        let prints = SourcePaths.parallelFingerprints(files)
        for (i, path) in files.enumerated() {
            var old = cache.entries[path]
            // 只有新出现 T3 补充记录的原生线程需要补建去重索引。
            if let id = old?.threadID, samples.threads.contains(id), old?.t3Ledger == nil { old = nil }
            guard let fp = prints[i] else {
                failed += 1
                if let old { builder.merge(old.buckets) }
                ScanProgressReporter.current?.bump()
                continue
            }
            if let entry = old, entry.size == fp.size, entry.mtime == fp.mtime {
                let mark = "__codexfix:\(path)"
                // 旧缺失模型/项目的条目最多迁移一次。
                if entry.parserRevision == nil,
                   entry.buckets.contains(where: { ($0.model == "unknown" || ($0.project == "-" && threadModels[mark] == nil)) && $0.counts.total > 0 }) {
                    // 修订号在成功提交后才写。失败则留待下次迁移。
                    old = nil
                } else {
                    ScanProgressReporter.current?.bump()
                    if entry.lastModel == "unknown", entry.parentID != nil {
                        waiting.append((path, entry))
                    } else { builder.merge(entry.buckets) }
                    continue
                }
            }
            jobs.append((path, fp.size, fp.mtime, old))
        }

        BoundedParallel.chunkedMap(jobs, chunkSize: 16, transform: { job in
            defer { ScanProgressReporter.current?.bump() }
            return parseFileDetailed(path: job.path, size: job.size, old: job.old, sampleThreads: samples.threads)
        }, handle: { job, parsed in
            guard parsed.readOK else {
                failed += 1
                if let old = cache.entries[job.path] { builder.merge(old.buckets) }
                return
            }
            var entry = ScanCache.Entry(size: job.size, mtime: job.mtime, buckets: parsed.buckets,
                                        offset: parsed.offset, lastModel: parsed.model, lastTotalSig: parsed.lastTotalSig,
                                        parserRevision: 1, threadID: parsed.threadID, parentID: parsed.parentID,
                                        project: parsed.project, tailDigest: ScanCache.tailDigest(path: job.path, at: parsed.offset))
            entry.t3Ledger = parsed.ledger
            cache.put(entry, for: job.path)
            if parsed.model == "unknown", parsed.parentID != nil {
                waiting.append((job.path, entry))
            } else {
                if let id = parsed.threadID, parsed.model != "unknown" { threadModels[id] = parsed.model }
                builder.merge(entry.buckets)
            }
        })
        // 父会话可能晚于子会话落盘，也可能跨多级。只回填尚未解析的模型，不重读静止的子日志。
        var parents: [String: String] = [:]
        for (_, entry) in waiting {
            if let id = entry.threadID { parents[id] = entry.parentID }
        }
        for (path, original) in waiting {
            var entry = original
            var next = entry.parentID
            var visited = Set<String>()
            while let parent = next, visited.insert(parent).inserted {
                if let model = threadModels[parent], model != "unknown" {
                    entry.lastModel = model
                    for i in entry.buckets.indices where entry.buckets[i].model == "unknown" {
                        entry.buckets[i].model = model
                    }
                    if let id = entry.threadID { threadModels[id] = model }
                    cache.put(entry, for: path)
                    break
                }
                next = parents[parent]
            }
            builder.merge(entry.buckets)
        }
        cache.threadModels = threadModels
        let paths = files + samples.merge(native: files, cache: &cache, into: builder)
        return ScanResult(buckets: builder.buckets, files: paths.count,
                          note: failed == 0 ? nil : "\(failed) 份 Codex 日志未能更新，将重试",
                          failedFiles: failed, sessionPaths: paths)
    }

    /// 旧 v9 可能将半条 JSON 的末尾当成了偏移。只在该文件首次增长时核对旧位置。
    private func canResume(_ entry: ScanCache.Entry, path: String, size: Int64) -> Bool {
        guard size > entry.size, entry.offset > 0, entry.offset <= entry.size else { return false }
        if let digest = entry.tailDigest {
            return ScanCache.tailDigest(path: path, at: entry.offset) == digest
        }
        return entry.parserRevision == nil &&
            LineReader.lastCompleteLineBoundary(path: path, limit: entry.offset, acceptFinalJSON: true) == entry.offset
    }

    /// 从文件首行（session_meta）取模型与线程归属；只读开头一段，成本可忽略
    static func headMeta(path: String) -> (model: String?, threadID: String?, parentID: String?, project: ProjectName.Resolution?) {
        guard let reader = LineReader(path: path, offset: 0, endOffset: 256 * 1024) else {
            return (nil, nil, nil, nil)
        }
        let state = ParseState()
        reader.forEachLine(where: { JSONUtil.bytesContain($0, "\"session_meta\"") }) { line in
            if state.threadID == nil { state.consume(line) }
        }
        let proj: ProjectName.Resolution? = state.builder.project == "-"
            ? ProjectName.Resolution(name: "-", unassigned: state.builder.unassigned ?? .unknown)
            : ProjectName.Resolution(name: state.builder.project)
        return (state.model == "unknown" ? nil : state.model, state.threadID, state.parentID, proj)
    }

    /// 从 session_meta / thread_settings_applied / turn_context 事件里提取模型名。
    /// 续会话文件（文件名带双 uuid）的 session_meta 没有顶层 model，
    /// 模型藏在 thread_settings.model 或 base_instructions.provenance.model 里。
    private static func extractModel(line: String) -> String? {
        guard let o = JSONUtil.object(line), let payload = JSONUtil.dict(o, "payload") else { return nil }
        if let m = JSONUtil.string(payload, "model") { return m }
        if let ts = JSONUtil.dict(payload, "thread_settings"), let m = JSONUtil.string(ts, "model") { return m }
        if let tc = JSONUtil.dict(payload, "turn_context"), let m = JSONUtil.string(tc, "model") { return m }
        // 新版把 model 写成对象：{"model":"gpt-6.1-sol", ...}
        if let m = JSONUtil.dict(payload, "model"), let name = JSONUtil.string(m, "model") ?? JSONUtil.string(m, "id") {
            return name
        }
        if let bi = JSONUtil.dict(payload, "base_instructions"),
           let prov = JSONUtil.dict(bi, "provenance"),
           let m = JSONUtil.string(prov, "model") {
            return m
        }
        return nil
    }

    public func parseFile(path: String) -> [UsageBucket] {
        parseFileDetailed(path: path).buckets
    }

    func parseFileDetailed(path: String, size: Int64? = nil, old: ScanCache.Entry? = nil,
                           sampleThreads: Set<String> = []) -> Parsed {
        let state = ParseState()
        state.sampleThreads = sampleThreads
        let keep: (UnsafeRawBufferPointer) -> Bool = { buf in
            Self.needsLine(buf) || (state.ledger != nil && JSONUtil.bytesContain(buf, "\"token_usage_record\""))
        }
        let failed = Parsed(buckets: [], model: "unknown", readOK: false)
        var boundary: Int64 = 0
        if path.hasSuffix(".zst") {
            guard Zstd.forEachDecompressedLine(path: path, where: keep, state.consume) else { return failed }
        } else {
            guard let size = size ?? ScanCache.currentFingerprint(path: path)?.size,
                  let end = LineReader.lastCompleteLineBoundary(path: path, limit: size, acceptFinalJSON: true)
            else { return failed }
            boundary = end
            var start: Int64 = 0
            if let old, end >= old.offset, canResume(old, path: path, size: size) {
                start = old.offset
                state.builder.merge(old.buckets)
                state.model = old.lastModel ?? "unknown"
                state.threadID = old.threadID
                state.ledger = old.t3Ledger
                state.parentID = old.parentID
                state.lastTotalSig = old.lastTotalSig
                state.builder.project = old.project ?? old.buckets.first?.project ?? "-"
                if state.builder.project == "-" {
                    state.builder.unassigned = old.buckets.first?.unassigned ?? .unknown
                }
                if state.model == "unknown" || state.threadID == nil || old.project == nil && old.buckets.isEmpty {
                    let head = Self.headMeta(path: path)
                    if state.model == "unknown" { state.model = head.model ?? "unknown" }
                    state.threadID = state.threadID ?? head.threadID
                    state.parentID = state.parentID ?? head.parentID
                    if state.builder.project == "-", let res = head.project { state.builder.setProject(res) }
                }
            }
            guard let reader = LineReader(path: path, offset: UInt64(start), endOffset: UInt64(end)) else { return failed }
            reader.forEachLine(where: keep, state.consume)
            guard reader.readSucceeded else { return failed }
        }
        return Parsed(buckets: state.builder.buckets, model: state.model,
                      threadID: state.threadID, parentID: state.parentID, lastTotalSig: state.lastTotalSig,
                      project: state.builder.project, offset: boundary, ledger: state.ledger)
    }

    /// 字节层谓词：这行是否可能影响解析结果。
    /// 实测 552MB 的 codex 日志里 98207 行只有 11496 行含 token_count，
    /// 剩下的行若先解码成 String 再 `contains` 丢弃，等于白付一次分配 + UTF-8 校验。
    static func needsLine(_ buf: UnsafeRawBufferPointer) -> Bool {
        JSONUtil.bytesContain(buf, "\"token_count\"")
            || JSONUtil.bytesContain(buf, "\"session_meta\"")
            || JSONUtil.bytesContain(buf, "thread_settings_applied")
            || JSONUtil.bytesContain(buf, "\"turn_context\"")
    }

    static func counts(_ usage: [String: Any]) -> TokenCounts {
        let input = JSONUtil.int(usage, "input_tokens")
        let cached = JSONUtil.int(usage, "cached_input_tokens")
        let written = JSONUtil.int(usage, "cache_write_input_tokens")
        // output_tokens 已含 reasoning_output_tokens。
        return TokenCounts(input: max(0, input - cached - written), output: JSONUtil.int(usage, "output_tokens"),
                           cacheRead: cached, cacheWrite: written)
    }

    final class ParseState {
        let builder = BucketBuilder(tool: "Codex")
        var model = "unknown"
        var threadID: String?
        var parentID: String?
        var lastTotalSig: String?
        var sampleThreads = Set<String>()
        var ledger: T3CodexSamples.NativeLedger?

        func consume(_ line: String) {
            if ledger != nil, line.contains("\"token_usage_record\""),
               let o = JSONUtil.object(line), JSONUtil.string(o, "type") == "token_usage_record",
               let payload = JSONUtil.dict(o, "payload") {
                ledger?.response(payload)
                return
            }
            if line.contains("\"session_meta\"") || line.contains("thread_settings_applied") || line.contains("\"turn_context\"") {
                if let m = CodexSource.extractModel(line: line) { model = m }
                if let o = JSONUtil.object(line), let payload = JSONUtil.dict(o, "payload") {
                    if JSONUtil.string(o, "type") == "session_meta" {
                        threadID = JSONUtil.string(payload, "id") ?? JSONUtil.string(payload, "session_id")
                        if let threadID, sampleThreads.contains(threadID), ledger == nil { ledger = .init() }
                        parentID = JSONUtil.string(payload, "parent_thread_id")
                            ?? JSONUtil.dict(payload, "source")
                                .flatMap { JSONUtil.dict($0, "subagent") }
                                .flatMap { JSONUtil.dict($0, "thread_spawn") }
                                .flatMap { JSONUtil.string($0, "parent_thread_id") }
                    }
                    if builder.project == "-",
                       let cwd = JSONUtil.string(payload, "cwd"), !cwd.isEmpty {
                        builder.setProject(path: cwd)
                    }
                }
                if !line.contains("\"token_count\"") { return }
            }
            guard line.contains("\"token_count\"") else { return }
            guard let o = JSONUtil.object(line),
                  JSONUtil.string(o, "type") == "event_msg",
                  let payload = JSONUtil.dict(o, "payload"),
                  JSONUtil.string(payload, "type") == "token_count",
                  let info = JSONUtil.dict(payload, "info"),
                  let u = JSONUtil.dict(info, "last_token_usage") else { return }
            // Codex 日志偶尔会对同一笔调用连续写两条 total_token_usage 完全相同的 token_count；
            // 若不清掉相邻重复事件，会按双倍请求重复计费。
            if let tot = JSONUtil.dict(info, "total_token_usage") {
                let ti = JSONUtil.int(tot, "input_tokens")
                let tcr = JSONUtil.int(tot, "cached_input_tokens")
                let to = JSONUtil.int(tot, "output_tokens")
                if ti != 0 || tcr != 0 || to != 0 {
                    let sig = "\(ti):\(tcr):\(to)"
                    if sig == lastTotalSig { return }
                    lastTotalSig = sig
                }
            }
            let inputAll = JSONUtil.int(u, "input_tokens")
            let counts = CodexSource.counts(u)
            guard counts.total > 0 else { return }
            let date = JSONUtil.date(o, "timestamp") ?? Date()
            ledger?.counted(counts, at: date, id: JSONUtil.string(payload, "response_id"))
            let isLongContext = Int64(inputAll) > PricingTable.openAILongContextThreshold
            builder.add(date: date, model: model, counts: counts, longContext: isLongContext)
        }
    }
}
