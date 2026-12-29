import Foundation

/// T3 的 Codex 样本文件每轮可另记一次有独立 response_id 的调用。
/// 同一个线程下还会有原生 rollout，不能按线程整份排除，也不能把副本再加一次。
struct T3CodexSamples {
    struct Record: Codable, Sendable {
        let key: String
        let date: Date
        let model: String
        let counts: TokenCounts

        /// 旧版 token_count 没有响应 ID，只在同一时刻四项计数也完全相同时认作同一笔。
        static func timestampKey(_ date: Date, _ counts: TokenCounts) -> String {
            let ms = (date.timeIntervalSince1970 * 1000).rounded()
            return SessionIdentity.short("\(ms)/\(counts.input)/\(counts.output)/\(counts.cacheRead)/\(counts.cacheWrite)")
        }
    }

    /// 原生流水的 token_usage_record 往往先于实际入账的 token_count，二者可能跨扫描。
    /// 只有已经计入分桶的响应才能抵消样本。缓存只保存短指纹，不保存响应正文。
    struct NativeLedger: Codable, Sendable {
        private struct Pending: Codable, Sendable {
            let key: String
            let counts: TokenCounts
        }
        private var pending: Pending?
        private(set) var ids: Set<String> = []
        private(set) var anonymous: [String: Int] = [:]

        mutating func response(_ payload: [String: Any]) {
            pending = nil
            guard let id = JSONUtil.string(payload, "response_id"), !id.isEmpty,
                  let usage = JSONUtil.dict(payload, "usage") else { return }
            pending = Pending(key: SessionIdentity.short(id), counts: CodexSource.counts(usage))
        }

        mutating func counted(_ counts: TokenCounts, at date: Date, id: String?) {
            defer { pending = nil }
            if let id, !id.isEmpty {
                ids.insert(SessionIdentity.short(id))
            } else if let pending, pending.counts == counts {
                ids.insert(pending.key)
            } else {
                anonymous[Record.timestampKey(date, counts), default: 0] += 1
            }
        }
    }

    private var files: [(thread: String, path: String, entry: ScanCache.Entry, changed: Bool)] = []
    private(set) var threads = Set<String>()
    private(set) var failed = 0

    init(root: String?, cache: ScanCache) {
        guard let root else { return }
        for path in SourcePaths.files(under: [root], suffixes: [".jsonl"]).sorted() {
            defer { ScanProgressReporter.current?.bump() }
            guard let fp = ScanCache.fingerprint(path: path) else { failed += 1; continue }
            let old = cache.entries[path]
            var entry: ScanCache.Entry
            let changed = old?.size != fp.size || old?.mtime != fp.mtime || old?.t3Samples == nil
            if let old, !changed {
                entry = old
            } else if let parsed = Self.read(path, size: fp.size, mtime: fp.mtime, old: old) {
                entry = parsed
            } else {
                failed += 1
                guard let old else { continue }
                entry = old
            }
            guard let id = entry.threadID else { continue }
            threads.insert(id)
            files.append((id, path, entry, changed))
        }
    }

    private static func read(_ path: String, size: Int64, mtime: Double,
                             old: ScanCache.Entry?) -> ScanCache.Entry? {
        guard let end = LineReader.lastCompleteLineBoundary(path: path, limit: size, acceptFinalJSON: true) else { return nil }
        var entry = ScanCache.Entry(size: size, mtime: mtime, buckets: [])
        if let old, old.t3Samples != nil, size > old.size, old.offset <= end,
           let digest = old.tailDigest, ScanCache.tailDigest(path: path, at: old.offset) == digest {
            entry = old
            entry.size = size
            entry.mtime = mtime
        }
        guard let reader = LineReader(path: path, offset: UInt64(entry.offset), endOffset: UInt64(end)) else { return nil }
        var model = entry.lastModel
        var records = entry.t3Samples ?? []
        reader.forEachLine { line in
            guard let o = JSONUtil.object(line), let payload = JSONUtil.dict(o, "payload") else { return }
            switch JSONUtil.string(o, "type") {
            case "session_meta":
                let id = JSONUtil.string(payload, "id")
                if entry.threadID == nil, let id, !id.isEmpty { entry.threadID = id }
                model = nil
            case "turn_context":
                model = JSONUtil.string(payload, "model")
            case "token_usage_record":
                guard let id = JSONUtil.string(payload, "response_id"), !id.isEmpty,
                      let date = JSONUtil.date(o, "timestamp"),
                      let usage = JSONUtil.dict(payload, "usage"),
                      let input = JSONUtil.intOrNil(usage, "input_tokens"),
                      let output = JSONUtil.intOrNil(usage, "output_tokens"),
                      let cached = JSONUtil.intOrNil(usage, "cached_input_tokens"),
                      cached >= 0, input >= cached, output >= 0, input > 0 || output > 0 else { return }
                records.append(Record(key: SessionIdentity.short(id), date: date,
                                      model: model ?? "unknown", counts: CodexSource.counts(usage)))
            default: break
            }
        }
        guard reader.readSucceeded else { return nil }
        entry.t3Samples = records
        entry.lastModel = model
        entry.offset = end
        entry.tailDigest = ScanCache.tailDigest(path: path, at: end)
        return entry
    }

    /// 每次用本轮原生索引重新判定重合和项目。样本未变、原生日志晚到也会纠正。
    func merge(native: [String], cache: inout ScanCache, into builder: BucketBuilder) -> [String] {
        guard !files.isEmpty else { return [] }
        var byThread: [String: [String]] = [:]
        for path in native {
            guard let entry = cache.entries[path], let id = entry.threadID, threads.contains(id) else { continue }
            byThread[id, default: []].append(path)
        }
        for (id, samples) in Dictionary(grouping: files, by: \.thread) {
            let originals = (byThread[id] ?? []).sorted().compactMap { path in cache.entries[path].map { (path, $0) } }
            // 同线程的原生日志和全部 T3 配置都不变时，直接复用上次对账后的分桶。
            let inputs = (originals + samples.map { ($0.path, $0.entry) }).map { path, entry in
                "\(path):\(entry.size):\(entry.mtime):\(entry.project ?? "")"
            }
            let signature = SessionIdentity.short(inputs.joined(separator: "\0"))
            if samples.allSatisfy({ !$0.changed && $0.entry.t3Inputs == signature }) {
                for file in samples { builder.merge(file.entry.buckets) }
                continue
            }
            var ids = Set<String>()
            var anonymous: [String: Int] = [:]
            var project: String?
            for (_, entry) in originals {
                if let name = entry.project, name != "-" { project = name }
                if let ledger = entry.t3Ledger {
                    ids.formUnion(ledger.ids)
                    anonymous.merge(ledger.anonymous, uniquingKeysWith: +)
                }
            }
            for file in samples {
                var entry = file.entry
                let local = BucketBuilder(tool: "Codex")
                if let project { local.setProject(name: project) }
                for sample in entry.t3Samples ?? [] {
                    guard ids.insert(sample.key).inserted else { continue }
                    if !anonymous.isEmpty {
                        let key = Record.timestampKey(sample.date, sample.counts)
                        if let n = anonymous[key], n > 0 {
                            anonymous[key] = n - 1
                            continue
                        }
                    }
                    let input = sample.counts.input + sample.counts.cacheRead + sample.counts.cacheWrite
                    local.add(date: sample.date, model: sample.model, counts: sample.counts,
                              longContext: input > PricingTable.openAILongContextThreshold)
                }
                entry.t3Inputs = signature
                entry.buckets = local.buckets
                cache.put(entry, for: file.path)
                builder.merge(entry.buckets)
            }
        }
        return files.map(\.path)
    }
}
