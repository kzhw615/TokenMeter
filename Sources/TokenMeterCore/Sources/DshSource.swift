import Foundation

/// DSH harness：~/.dsh/sessions/*/*/session.v4.jsonl.zstd（zstd 压缩）
/// chunk.usage{inputTokens,outputTokens,cacheReadTokens,cacheWriteTokens} + 紧随的 finish chunk 带模型名
public struct DshSource: UsageSource {
    public var id: String { "dsh" }
    public var displayName: String { "DSH" }
    public var enabledByDefault: Bool { true }

    private let directory: String
    private static let revision = 4   // v4: 保留 provider 标识（模型 ID 命名空间优先，如 opencode-go/...），用于跨工具订阅套餐

    public init(baseDir: String? = nil) { directory = baseDir ?? "~/.dsh/sessions" }

    public func logFiles() -> [String] {
        SourcePaths.files(under: [directory], suffixes: [".zstd", ".jsonl"])
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let files = logFiles()
        let builder = BucketBuilder(tool: displayName)
        let prints = SourcePaths.parallelFingerprints(files)
        var jobs: [(path: String, size: Int64, mtime: Double, old: ScanCache.Entry?)] = []
        var failed = 0
        for (i, path) in files.enumerated() {
            let old = cache.entries[path].flatMap { $0.parserRevision == Self.revision ? $0 : nil }
            guard let fp = prints[i] else {
                failed += 1
                if let saved = cache.entries[path] { builder.merge(saved.buckets) }
                ScanProgressReporter.current?.bump()
                continue
            }
            if let old, old.size == fp.size, old.mtime == fp.mtime {
                builder.merge(old.buckets)
                ScanProgressReporter.current?.bump()
                continue
            }
            jobs.append((path, fp.size, fp.mtime, old))
        }

        BoundedParallel.chunkedMap(jobs, chunkSize: 8, transform: { job in
            defer { ScanProgressReporter.current?.bump() }
            return read(path: job.path, size: job.size, mtime: job.mtime, old: job.old)
        }, handle: { job, result in
            if let result {
                cache.put(result, for: job.path)
                builder.merge(result.buckets)
            } else {
                // 解压失败时不提交已输出的半份内容，也不缓存空结果。下次仍会重试。
                if let saved = cache.entries[job.path] { builder.merge(saved.buckets) }
                failed += 1
            }
        })
        let note = failed == 0 ? nil : (Zstd.zstdPath() == nil
            ? "未找到 zstd，压缩会话暂未更新" : "\(failed) 份 DSH 日志未能更新，将重试")
        return ScanResult(buckets: builder.buckets, files: files.count, note: note,
                          failedFiles: failed, sessionPaths: files)
    }

    /// 已提交的桶只覆盖 [0, offset)。若帧尾有跨帧的半行，下一轮从头读，避免保存日志原文。
    private func read(path: String, size: Int64, mtime: Double, old: ScanCache.Entry?) -> ScanCache.Entry? {
        let builder = makeBuilder(path: path)
        let state = ParseState(builder: builder)
        var offset: Int64 = 0
        if path.hasSuffix(".zstd") {
            if let old, size > old.size, old.offset > 0, old.offset <= old.size,
               let digest = old.tailDigest, ScanCache.tailDigest(path: path, at: old.offset) == digest {
                offset = old.offset
                builder.merge(old.buckets)
                // 增量从 session 头之后开始读，读不到 cwd；沿用旧桶已解析好的项目（可能是 cwd 得来的）
                if let sample = old.buckets.first(where: { $0.project != "-" }) ?? old.buckets.first {
                    builder.setProject(name: sample.project, unassigned: sample.unassigned,
                                       fromRule: sample.projectFromRule)
                }
                state.currentModel = old.lastModel ?? "unknown"
                state.currentProvider = old.lastProvider
            }
            guard let end = Zstd.completeFrameEnd(path: path, from: offset, through: size) else { return nil }
            if end > offset {
                guard let endedOnNewline = Zstd.streamFrames(path: path, from: offset, to: end,
                                                             where: Self.needsLine, state.consume) else { return nil }
                offset = endedOnNewline ? end : 0
            }
        } else {
            guard let reader = LineReader(path: path, offset: 0, endOffset: UInt64(size)) else { return nil }
            reader.forEachLine(where: Self.needsLine, state.consume)
            guard reader.readSucceeded else { return nil }
        }
        return ScanCache.Entry(size: size, mtime: mtime, buckets: builder.buckets,
                               offset: offset, lastModel: state.currentModel,
                               lastProvider: state.currentProvider, parserRevision: Self.revision,
                               tailDigest: ScanCache.tailDigest(path: path, at: offset))
    }

    private func makeBuilder(path: String) -> BucketBuilder {
        let builder = BucketBuilder(tool: "DSH")
        let comps = path.split(separator: "/")
        if comps.count >= 3 {
            builder.setProject(ProjectName.resolveDshDir(String(comps[comps.count - 3])))
        }
        return builder
    }

    public func parseFile(path: String) -> [UsageBucket] {
        verifiedFile(path: path)?.buckets ?? []
    }

    func verifiedFile(path: String) -> ScanCache.Entry? {
        guard let fp = ScanCache.currentFingerprint(path: path) else { return nil }
        return read(path: path, size: fp.size, mtime: fp.mtime, old: nil)
    }

    /// 会话是否仍在推进：解析最新会话日志尾部最后一条生命周期事件。
    /// 长工具执行期间日志可能几分钟不 flush，mtime 会误判为「已结束」，所以要看事件本身。
    /// 返回 true=运行中, false=已结束, nil=无法判断
    /// 会话日志多久没写入就认为任务已停。
    /// 实测同一轮任务内部的静默：p95=52s、p99=126s，最长可到 990s（长工具执行）。
    /// 因此纯靠时间无法兼顾，主判据用「会话锁」；此值仅在没有锁文件可查时生效。
    public static let runningStaleness: TimeInterval = 180

    /// 纯判定：结合「多久没写入」与「会话锁是否被持有」得出任务是否还在跑。
    /// 返回 nil 表示需要继续看日志尾部事件。
    public static func resolveTaskRunning(silent: TimeInterval, lockHeld: Bool?) -> Bool? {
        switch lockHeld {
        case .some(false):
            // 锁已释放 ⇒ DSH 进程退出，任务必然停止（留 30s 容忍落盘延迟）
            return silent > 30 ? false : nil
        case .some(true):
            // 锁仍被持有 ⇒ 进程活着，长工具执行（实测可达 990s）不应误判为停止；
            // 仅极端情况下兜底，避免灯永远亮
            return silent > 1800 ? false : nil
        case .none:
            // 没有锁文件可查，退回保守的时间上限
            return silent > runningStaleness ? false : nil
        }
    }

    /// 会话是否仍被 DSH 进程持有（flock）。
    /// DSH 用 BSD flock 独占 session.lock，进程退出即自动释放 ⇒ 可以精确判断"会话是否还活着"。
    /// 返回 nil 表示无法判断（没有 lock 文件等）。
    public static func isSessionLockHeld(lockPath: String) -> Bool? {
        guard FileManager.default.fileExists(atPath: lockPath) else { return nil }
        let fd = open(lockPath, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // 共享锁试探：被独占持有则失败（EWOULDBLOCK），否则瞬时获取后立即释放
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return true
    }

    /// - Parameter baseDir: 会话根目录（默认 ~/.dsh/sessions，测试时可注入临时目录）
    /// 尾部数据缓存：解压 + 跑 zstd 进程要 ~180ms，同一份内容没必要反复解压。
    /// 注意缓存的是【数据】而不是【判定结果】——判定里的 silent<=120/300 依赖当前时间，
    /// 只按 mtime 缓存结论会让指示灯停在旧状态。
    private static var tailCache: (path: String, mtime: Date, data: Data?)?
    private static let tailCacheLock = NSLock()

    public static func isTaskRunning(now: Date = Date(), baseDir: String? = nil) -> Bool? {
        let fm = FileManager.default
        let base = baseDir ?? SourcePaths.expand("~/.dsh/sessions")
        guard let projects = try? fm.contentsOfDirectory(atPath: base) else { return nil }
        var newest: (path: String, mtime: Date)?
        for project in projects {
            let projDir = base + "/" + project
            guard let sessions = try? fm.contentsOfDirectory(atPath: projDir) else { continue }
            for session in sessions {
                let sdir = projDir + "/" + session
                guard let names = try? fm.contentsOfDirectory(atPath: sdir) else { continue }
                for name in names {
                    guard name.hasPrefix("session.v"),
                          name.hasSuffix(".jsonl.zstd") || name.hasSuffix(".jsonl") else { continue }
                    let path = sdir + "/" + name
                    guard let m = SourcePaths.mtime(path) else { continue }
                    if newest == nil || m > newest!.mtime { newest = (path, m) }
                }
            }
        }
        guard let target = newest else { return nil }
        return isTaskRunning(now: now, target: target)
    }

    static func isTaskRunning(now: Date, target: (path: String, mtime: Date)) -> Bool? {
        let silent = now.timeIntervalSince(target.mtime)
        let lockPath = (target.path as NSString).deletingLastPathComponent + "/session.lock"
        let lockHeld = isSessionLockHeld(lockPath: lockPath)
        if let decided = resolveTaskRunning(silent: silent, lockHeld: lockHeld) { return decided }
        // 解压结果按 (path, mtime) 缓存；判定本身每次都按当前时间重算，保证指示灯不会滞后
        tailCacheLock.lock()
        let cachedData = tailCache.flatMap { c in
            (c.path == target.path && c.mtime == target.mtime) ? c.data : nil
        }
        tailCacheLock.unlock()
        let data: Data?
        if let cachedData {
            data = cachedData
        } else if target.path.hasSuffix(".zstd") {
            // 只读尾部 192KB：判定只需要最近几条生命周期事件，原来固定 512KB
            data = Zstd.decompressTailFrames(path: target.path, window: 192 * 1024)
            tailCacheLock.lock()
            tailCache = (target.path, target.mtime, data)
            tailCacheLock.unlock()
        } else {
            data = readPlainTail(path: target.path, window: 192 * 1024)
            tailCacheLock.lock()
            tailCache = (target.path, target.mtime, data)
            tailCacheLock.unlock()
        }
        guard let data else { return nil }
        // 只看尾部事件：从后往前找第一条生命周期标记
        var lines = LineReader.split(data)
        if !target.path.hasSuffix(".zstd"), lines.count > 1 { lines.removeFirst() }
        // 仍在跑的「后台作业」是唯一不受静默时长限制的信号：
        // job/registered 之后没有对应的 job/settled，说明真的有进程在跑。
        var jobSettled = false
        for line in lines.reversed() {
            guard let o = JSONUtil.object(line), let type = JSONUtil.string(o, "type") else { continue }
            switch type {
            case "turn/end":
                return false
            case "job/settled":
                jobSettled = true
                continue
            case "job/registered":
                if !jobSettled { return true }
                continue
            case "tool/call", "step/start":
                // 工具/步骤可能很久（长命令实测 990 秒），但不能无限等：
                // 静默超过 5 分钟且没有未结束的作业，就认为这一轮已经停了。
                return silent <= 300
            case "assistant/message":
                // 一条产出结束的标志；之后长时间没有写入说明被打断（不写 turn/end）
                return silent <= 120
            default:
                continue
            }
        }
        return nil
    }

    private static func readPlainTail(path: String, window: Int64) -> Data? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return nil }
        let start: UInt64 = size > UInt64(window) ? size - UInt64(window) : 0
        do { try fh.seek(toOffset: start) } catch { return nil }
        return try? fh.readToEnd()
    }

    /// 字节层谓词：这行是否可能影响解析结果（跳过无关行的 UTF-8 解码）
    static func needsLine(_ buf: UnsafeRawBufferPointer) -> Bool {
        JSONUtil.bytesContain(buf, "\"usage\"") || JSONUtil.bytesContain(buf, "\"model/selection\"")
            || JSONUtil.bytesContain(buf, "\"type\":\"session\"")
    }

    private final class ParseState {
        let builder: BucketBuilder
        var currentModel = "unknown"
        var currentProvider: String?

        init(builder: BucketBuilder) { self.builder = builder }

        func consume(_ line: String) {
            guard let o = JSONUtil.object(line), let type = JSONUtil.string(o, "type") else { return }
            if type == "session" {
                // DSH 的会话目录名把 "/" 编码成 "-"，真实目录自身含 "-" 时会被拆错
                // （如 default-workspace → default）。session 头里的 cwd 是权威路径。
                if let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty {
                    builder.setProject(path: cwd)
                }
                return
            }
            guard let data = JSONUtil.dict(o, "data") else { return }
            if type == "model/selection" {
                if let m = JSONUtil.string(data, "model") { currentModel = m }
                currentProvider = JSONUtil.string(data, "provider")
                return
            }
            guard type == "assistant/message", let usage = JSONUtil.dict(data, "usage") else { return }
            let counts = TokenCounts(
                input: JSONUtil.int(usage, "inputTokens"),
                output: JSONUtil.int(usage, "outputTokens"),
                cacheRead: JSONUtil.int(usage, "cacheReadTokens"),
                cacheWrite: JSONUtil.int(usage, "cacheWriteTokens")
            )
            guard counts.total > 0 else { return }
            var model = currentModel
            var explicitProvider = currentProvider
            if let stream = data["stream"] as? [[String: Any]] {
                for ch in stream {
                    // stream 元素形如 {"type":"chunk","chunk":{...}}，也可能直接是内层对象
                    let inner = (JSONUtil.string(ch, "type") == "chunk" && JSONUtil.dict(ch, "chunk") != nil)
                        ? JSONUtil.dict(ch, "chunk")!
                        : ch
                    if JSONUtil.string(inner, "type") == "finish",
                       let replay = JSONUtil.dict(inner, "replayState"),
                       let resp = JSONUtil.dict(replay, "response") {
                        if let m = JSONUtil.string(resp, "model") { model = m }
                        if let p = JSONUtil.string(resp, "provider"), !p.isEmpty { explicitProvider = p }
                        break
                    }
                }
            }
            let date = JSONUtil.dateFromMillis(JSONUtil.int(o, "time"))
            let provider = UsageProvider.preferModel(model, fallback: explicitProvider)
            builder.add(date: date, model: model, counts: counts, provider: provider)
        }

    }

    // MARK: 调试

    public func debugParse(path: String) {
        guard let data = Zstd.decompress(path: path) else {
            print("decompress failed: \(path)")
            return
        }
        print("bytes: \(data.count)")
        var lines = 0
        var containsUsage = 0
        var objOK = 0
        var typeChunk = 0
        var chunkTypeUsage = 0
        var firstUsageLine: String?
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let buf = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: raw.count)
            var start = 0
            for i in 0..<buf.count {
                if buf[i] == 0x0A {
                    if i > start {
                        let line = String(decoding: buf[start..<i], as: UTF8.self)
                        lines += 1
                        if line.contains("\"usage\"") {
                            containsUsage += 1
                            if let o = JSONUtil.object(line) {
                                objOK += 1
                                if JSONUtil.string(o, "type") == "chunk" {
                                    typeChunk += 1
                                    if let chunk = JSONUtil.dict(o, "chunk"), JSONUtil.string(chunk, "type") == "usage" {
                                        chunkTypeUsage += 1
                                        if firstUsageLine == nil { firstUsageLine = line }
                                    }
                                }
                            }
                        }
                    }
                    start = i + 1
                }
            }
        }
        print("lines=\(lines) containsUsage=\(containsUsage) objOK=\(objOK) typeChunk=\(typeChunk) chunkTypeUsage=\(chunkTypeUsage)")
        if let l = firstUsageLine { print("sample: \(String(l.prefix(300)))") }
        let buckets = parseFile(path: path)
        print("buckets: \(buckets.count)")
        for b in buckets.prefix(5) { print("  \(b.day) \(b.model) total=\(b.counts.total)") }
    }
}
