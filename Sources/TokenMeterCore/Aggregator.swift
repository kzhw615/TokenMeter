import Foundation

/// 扫描进度：线程安全计数，供 App 显示真实进度条
public final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var doneCount = 0
    private var totalCount = 0
    private var currentLabel = ""

    public init() {}

    public func start(total: Int) {
        lock.lock(); totalCount = total; doneCount = 0; lock.unlock()
    }
    public func bump(_ n: Int = 1) {
        lock.lock(); doneCount += n; lock.unlock()
    }
    public var done: Int { lock.lock(); defer { lock.unlock() }; return doneCount }
    /// 当前正在扫描的数据源（展示用，如 "Codex"）
    public func setLabel(_ l: String) { lock.lock(); currentLabel = l; lock.unlock() }
    public var label: String { lock.lock(); defer { lock.unlock() }; return currentLabel }
    public var total: Int { lock.lock(); defer { lock.unlock() }; return totalCount }
    public var fraction: Double {
        lock.lock(); defer { lock.unlock() }
        guard totalCount > 0 else { return 0 }
        return min(1, Double(doneCount) / Double(totalCount))
    }
}

/// 当前扫描的进度上报口（扫描期间由 Aggregator 设置，各数据源按文件 bump）
public enum ScanProgressReporter {
    public nonisolated(unsafe) static var current: ScanProgress?
}

public enum Aggregator {
    /// 内部噪音/非具体模型占位：不展示在「按模型」和图表里，也不计入未定价提示；token 仍计入总量。
    /// - wb-lite = WorkBuddy 给会话自动起标题用的小模型（累计两千多 token）。
    /// - auto = CodeBuddy 的 Auto 模型调度占位（日志未记录实际模型，官方按订阅积分计费，无单一 token 单价）。
    public static let ignoredModels: Set<String> = ["wb-lite", "auto"]

    /// 诊断开关：扫描时把每个数据源耗时打到 stderr
    public nonisolated(unsafe) static var timingEnabled = false


    /// 归一化模型名：去掉工具自己加的 provider 前缀。
    /// 例：WorkBuddy 把本地 provider 写成 `custom-local:deepseek-flash`，
    /// 直接展示会出现 "custom-local" 这个多余前缀，也会让价格表匹配不到。
    /// 中转 API 的 `auto-` 别名归一。
    /// 中转把「自动路由」写成 auto-<模型id>，且版本号用连字符：auto-gpt-6-1-terra。
    /// 通用规则：去掉 auto-，再把 gpt-<主版本>-<次版本>-<名> 还原成 gpt-<主>.<次>-<名>。
    /// 之前只硬编码了 auto-gpt-6-1-sol，一到 terra/astra 就又冒出来了。
    static func normalizeAutoAlias(_ raw: String) -> String? {
        guard raw.lowercased().hasPrefix("auto-") else { return nil }
        var rest = String(raw.dropFirst("auto-".count))
        let parts = rest.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 4, parts[0].lowercased() == "gpt",
           Int(parts[1]) != nil, Int(parts[2]) != nil {
            rest = "gpt-\(parts[1]).\(parts[2])-" + parts[3...].joined(separator: "-")
        }
        return rest
    }

    /// 中转 API 的模型别名 → 官方模型名。
    /// 例：Claude Code 日志里写的是 `group/auto-gpt-6-1-sol`（中转的自动路由分组，
    /// 且用连字符写版本号），实际就是 gpt-6.1-sol，不映射会单独占一行而且价格对不上。
    static let modelAliases: [String: String] = [
        "auto-gpt-6-1-sol": "gpt-6.1-sol",
        "gpt-6-1-sol": "gpt-6.1-sol",
        // DSH 的同一个「DeepSeek V4.1 Flash」有两个渠道 ID：
        // opencode-go/deepseek-v4.1-flash（OpenCode Go）与 deepseek/deepseek-flash（公司账号）。
        // 剥掉 provider 前缀后一个叫 deepseek-v4.1-flash、一个叫 deepseek-flash，需并回同一模型。
        "deepseek-flash": "deepseek-v4.1-flash",
    ]

    public static func normalizedModel(_ raw: String) -> String {
        var name = raw
        for prefix in ["custom-local:", "custom-remote:"] where name.lowercased().hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
            break
        }
        if let mapped = modelAliases[name.lowercased()] { return mapped }
        if let auto = normalizeAutoAlias(name) { name = auto }
        let stripped = strippingEffort(name)
        // 剥掉思考档位后可能才露出别名（如 deepseek-flash-xhigh → deepseek-flash）
        return modelAliases[stripped.lowercased()] ?? stripped
    }

    /// 思维强度/档位后缀：同一模型的不同思考强度不该拆成多行。
    /// 例：gemini-4-hydrogen-tiered-high → gemini-4-hydrogen、claude-opus-5-5-medium → claude-opus-5-5
    /// 只从**尾部**剥离，且保留至少两段（避免把整个名字剥空）。
    static let effortTokens: Set<String> = [
        "xhigh", "x-high", "high", "medium", "low", "minimal", "tiered",
        "thinking", "reasoning", "none",
    ]

    public static func strippingEffort(_ name: String) -> String {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 2 else { return name }
        var kept = parts
        // 从尾部连续剥离档位词（tiered-high 这种要剥两次）
        while kept.count > 2, let last = kept.last, effortTokens.contains(last.lowercased()) {
            kept.removeLast()
        }
        guard kept.count != parts.count else { return name }
        return kept.joined(separator: "-")
    }

    public static func allSources() -> [UsageSource] {
        var list: [UsageSource] = [ClaudeCodeSource(), CodexSource(), DshSource(), WorkBuddySource()]
        #if os(macOS)
        list += [OpenCodeSource(), HermesSource(), ZCodeSource(), OpenMausBotSource(), OhMyPiSource(), CodeBuddySource(), ImportedUsageSource()]
        #endif
        return list + ExtraSources.all()
    }

    /// 扫描所有来源；enabled 为来源 id 集合（nil = 用默认）
    public static func scan(enabled: Set<String>? = nil,
                            cache: inout ScanCache,
                            progress: ScanProgress? = nil,
                            recentOnlySince: Date? = nil) -> (buckets: [UsageBucket], statuses: [SourceStatus]) {
        SourcePaths.recentOnlyCutoff = recentOnlySince
        defer { SourcePaths.recentOnlyCutoff = nil }
        // P0 迁移：旧缓存里 project=="-" 的桶没有未归属原因（unassigned == nil）。
        // 只丢这些条目重解析（通常几十个文件），剩余缓存照常复用，不触发全量重扫。
        cache.dropLegacyUnassignedEntries()
        // 项目归类规则（project-rules.json）变更时，只重解析「临时目录 / 已按规则归类」的缓存条目；
        // 用单独的 stamp 文件记上次生效规则签名，避免修改 ScanCache 主/差量结构。
        ProjectPathRules.reload()
        let ruleSignature = ProjectPathRules.signature()
        let stampURL = ScanCache.cacheDir.appendingPathComponent("project-rules-applied.txt")
        let appliedRules = (try? String(contentsOf: stampURL, encoding: .utf8)) ?? ""
        if appliedRules != ruleSignature {
            cache.dropEntriesAffectedByProjectRules()
            try? FileManager.default.createDirectory(at: ScanCache.cacheDir, withIntermediateDirectories: true)
            try? ruleSignature.write(to: stampURL, atomically: true, encoding: .utf8)
        }
        let sources = allSources()
        cache.sessionPaths.removeAll(keepingCapacity: true)
        cache.transientEntries.removeAll(keepingCapacity: true)
        // 进度总数由调用方通过 progress.start(total:) 传入（上次扫描的文件数），
        // 避免为了拿总数而重复遍历一遍目录
        ScanProgressReporter.current = progress
        defer { ScanProgressReporter.current = nil }

        var buckets: [UsageBucket] = []
        var statuses: [SourceStatus] = []
        for source in sources {
            let on = enabled?.contains(source.id) ?? source.enabledByDefault
            guard on else {
                statuses.append(SourceStatus(id: source.id, name: source.displayName, enabled: false, files: 0, note: "已禁用"))
                continue
            }
            let t0 = Date()
            ScanProgressReporter.current?.setLabel(source.displayName)
            let r = source.scan(cache: &cache)
            cache.sessionPaths.append(contentsOf: r.sessionPaths)
            if Self.timingEnabled {
                let ms = Date().timeIntervalSince(t0) * 1000
                FileHandle.standardError.write(Data(String(format: "    %-14s %7.1f ms  files=%d\n",
                    (source.id as NSString).utf8String!, ms, r.files).utf8))
            }
            buckets.append(contentsOf: r.buckets)
            statuses.append(SourceStatus(id: source.id, name: source.displayName, enabled: true,
                                         files: r.files, note: r.note, failedFiles: r.failedFiles > 0 ? r.failedFiles : nil))
        }
        return (buckets, statuses)
    }

    public static func summarize(buckets: [UsageBucket],
                                 range: RangeKind,
                                 pricing: PricingTable,
                                 statuses: [SourceStatus],
                                 now: Date = Date()) -> Summary {
        summarizeAll(buckets: buckets, ranges: [range], pricing: pricing, statuses: statuses, now: now)[range]!
    }

    /// 自定义区间汇总（闭区间，日期键 yyyy-MM-dd）。
    /// 小票允许用户手选开始/结束日期，所以需要能按任意起止日统计，
    /// 而 RangeKind 只有预设档位。内部复用 summarizeAll：把自定义区间表示成
    /// 「起点=startKey、终点=endKey」的一次性范围。
    public static func summarizeCustom(buckets: [UsageBucket],
                                       startKey: String,
                                       endKey: String,
                                       pricing: PricingTable,
                                       statuses: [SourceStatus],
                                       now: Date = Date()) -> Summary {
        summarizeAll(buckets: buckets, ranges: [.all], pricing: pricing, statuses: statuses,
                     now: now, customWindow: (startKey, endKey))[.all]!
    }

    /// 一次遍历同时汇总多个时间范围，共享全量历史（趋势 / 日历 / 习惯矩阵）与模型/价格缓存，
    /// 避免 7 个范围各扫一遍 buckets 并重复构造 730 天历史序列。
    public static func summarizeAll(buckets: [UsageBucket],
                                    ranges: [RangeKind] = RangeKind.allCases,
                                    pricing: PricingTable,
                                    statuses: [SourceStatus],
                                    now: Date = Date(),
                                    customWindow: (start: String, end: String)? = nil,
                                    series: Bool = true) -> [RangeKind: Summary] {
        summarizeRanges(buckets: buckets, ranges: ranges, pricing: pricing, statuses: statuses, now: now,
                        customWindow: customWindow, series: series, detail: .full)
    }

    /// 终端 watch 每帧只展示总量、缓存命中率和工具排名。限定返回字段，避免调用方误用省略的明细。
    package static func summarizeWatch(buckets: [UsageBucket], range: RangeKind,
                                       pricing: PricingTable, now: Date = Date())
        -> (counts: TokenCounts, cost: Double, cacheHitRate: Double, tools: [ToolStat]) {
        let frame = summarizeRanges(buckets: buckets, ranges: [range], pricing: pricing, statuses: [],
                                    now: now, customWindow: nil, series: false, detail: .watch)[range]!
        return (frame.counts, frame.cost, frame.cacheHitRate, frame.tools)
    }

    /// 仅供终端文本 report / top，省去未显示的小时图和模型堆叠。JSON 仍走完整汇总。
    package static func summarizeText(buckets: [UsageBucket], range: RangeKind, pricing: PricingTable,
                                      statuses: [SourceStatus], now: Date) -> Summary {
        summarizeRanges(buckets: buckets, ranges: [range], pricing: pricing, statuses: statuses,
                        now: now, customWindow: nil, series: false, detail: .text)[range]!
    }

    private enum Detail { case full, text, watch }

    private static func summarizeRanges(buckets: [UsageBucket], ranges: [RangeKind], pricing: PricingTable,
                                        statuses: [SourceStatus], now: Date,
                                        customWindow: (start: String, end: String)?,
                                        series: Bool, detail: Detail) -> [RangeKind: Summary] {
        let cal0 = Calendar.current
        let todayKey = DayKey.key(for: cal0.startOfDay(for: now), calendar: cal0)
        let nowHour = cal0.component(.hour, from: now)

        struct RangeAccumulator {
            let range: RangeKind
            let startKey: String?
            let endKey: String?
            let prevRange: (start: String, end: String)?
            let sameTimeCutoff: Int?
            let previousLabel: String?

            var counts = TokenCounts()
            var cost = 0.0
            var requests = 0
            var toolMap: [String: (counts: TokenCounts, cost: Double, requests: Int)] = [:]
            var modelMap: [String: (counts: TokenCounts, cost: Double, requests: Int, tools: Set<String>)] = [:]
            var projectMap: [String: (counts: TokenCounts, cost: Double, tools: Set<String>)] = [:]
            var providerMap: [String: (counts: TokenCounts, cost: Double, requests: Int,
                                        tools: [String: (counts: TokenCounts, cost: Double, requests: Int)])] = [:]
            var hourMap: [Int: (counts: TokenCounts, cost: Double)] = [:]
            var hourModelMap: [Int: [String: (TokenCounts, Double)]] = [:]
            var dayMap: [String: (counts: TokenCounts, cost: Double)] = [:]
            var projectModelMap: [String: [String: (TokenCounts, Double)]] = [:]
            var toolModelMap: [String: [String: (TokenCounts, Double)]] = [:]
            /// 非项目会话按原因（临时目录 / 家目录 / 工具目录 / 未知）汇总
            var nonProjectMap: [UnassignedReason: (counts: TokenCounts, cost: Double, tools: Set<String>, toolCounts: [String: Int64])] = [:]
            /// 由会话内工具调用推断得出项目名的项目（UI 标「推断」）
            var inferredProjects = Set<String>()
            /// 含按路径规则归类用量的项目（UI 标「规则」）
            var ruleProjects = Set<String>()
            var prevCounts = TokenCounts()
            var prevCost = 0.0
            var comparableCounts = TokenCounts()
            var comparableCost = 0.0
            var unpriced = Set<String>()
            var comparisonMissingPrices = false
        }

        func md(_ key: String) -> String {
            let parts = key.split(separator: "-")
            guard parts.count == 3 else { return key }
            return "\(Int(parts[1]) ?? 0)/\(Int(parts[2]) ?? 0)"
        }

        var accs: [RangeAccumulator] = ranges.map { range in
            let noFullHour = range == .today && nowHour == 0
            let prevRange = noFullHour ? nil : range.previousDayRange(now: now, calendar: cal0)
            let sameTimeCutoff: Int? = range == .today && !noFullHour ? nowHour : nil
            var previousLabel: String?
            if noFullHour { previousLabel = Fmt.english ? "No full hour yet" : "暂无完整小时" }
            if let pr = prevRange {
                let cutoffText = String(format: "%02d", sameTimeCutoff ?? 0)
                if sameTimeCutoff != nil {
                    previousLabel = Fmt.english
                        ? "yesterday, same hours (0:00–\(cutoffText):00)"
                        : "昨天同期（0:00–\(cutoffText):00）"
                } else {
                    let name = range.previousPeriodName(now: now, calendar: cal0) ?? (Fmt.english ? "previous period" : "上一周期")
                    let span = pr.start == pr.end ? md(pr.start) : "\(md(pr.start))–\(md(pr.end))"
                    previousLabel = Fmt.english ? "\(name) (\(span))" : "\(name)（\(span)）"
                }
            }
            return RangeAccumulator(
                range: range,
                startKey: customWindow?.start ?? range.startDayKey(now: now, calendar: cal0),
                endKey: customWindow?.end ?? range.endDayKey(now: now, calendar: cal0),
                prevRange: prevRange,
                sameTimeCutoff: sameTimeCutoff,
                previousLabel: previousLabel
            )
        }

        var dayMapAll: [String: (counts: TokenCounts, cost: Double)] = [:]
        var dayToolMap: [String: [String: (TokenCounts, Double)]] = [:]
        var dayModelMap: [String: [String: (TokenCounts, Double)]] = [:]
        var habitGrid = [Int64](repeating: 0, count: 168)
        var weekdays: [String: Int] = [:]
        var quotes = BucketPricing(pricing)
        // 数据体检仍检查原始分桶。未来日期不能进入当前汇总、预算、日历或使用习惯。
        for b in buckets where b.day <= todayKey {
            let quote = quotes.quote(b)
            let model = quote.model
            let c = quote.cost
            let missingPrice = !quote.priced

            if series {
                var da = dayMapAll[b.day] ?? (TokenCounts(), 0)
                da.counts += b.counts; da.cost += c
                dayMapAll[b.day] = da
                var dt = dayToolMap[b.day]?[b.tool] ?? (TokenCounts(), 0)
                dt.0 += b.counts; dt.1 += c
                dayToolMap[b.day, default: [:]][b.tool] = dt
                var dm = dayModelMap[b.day]?[model] ?? (TokenCounts(), 0)
                dm.0 += b.counts; dm.1 += c
                dayModelMap[b.day, default: [:]][model] = dm

                if weekdays[b.day] == nil {
                    weekdays[b.day] = quotes.date(for: b.day).map { cal0.component(.weekday, from: $0) - 1 } ?? -1
                }
                if let wd = weekdays[b.day], wd >= 0, (0..<24).contains(b.hour) {
                    habitGrid[wd * 24 + b.hour] += b.counts.total
                }
            }

            for idx in accs.indices {
                // 上一周期累计（环比）
                if let pr = accs[idx].prevRange, b.day >= pr.start && b.day <= pr.end {
                    if missingPrice, b.hour < (accs[idx].sameTimeCutoff ?? 24) {
                        accs[idx].comparisonMissingPrices = true
                    }
                    if let cut = accs[idx].sameTimeCutoff {
                        if b.hour < cut {
                            accs[idx].prevCounts += b.counts
                            accs[idx].prevCost += c
                        }
                    } else {
                        accs[idx].prevCounts += b.counts
                        accs[idx].prevCost += c
                    }
                }
                // 同口径「本期」累计（今天只算已过完的整点）
                if let cut = accs[idx].sameTimeCutoff, b.day == todayKey, b.hour < cut {
                    accs[idx].comparableCounts += b.counts
                    accs[idx].comparableCost += c
                }

                if let startKey = accs[idx].startKey, b.day < startKey { continue }
                if let endKey = accs[idx].endKey, b.day > endKey { continue }
                if missingPrice && !Self.ignoredModels.contains(model.lowercased()) {
                    accs[idx].unpriced.insert(model)
                    if b.hour < (accs[idx].sameTimeCutoff ?? 24) { accs[idx].comparisonMissingPrices = true }
                }

                accs[idx].counts += b.counts
                accs[idx].cost += c
                accs[idx].requests += b.requests

                var t = accs[idx].toolMap[b.tool] ?? (TokenCounts(), 0, 0)
                t.counts += b.counts; t.cost += c; t.requests += b.requests
                accs[idx].toolMap[b.tool] = t
                if detail == .watch { continue }

                if let provider = b.provider, !provider.isEmpty {
                    var pv = accs[idx].providerMap[provider] ?? (TokenCounts(), 0, 0, [:])
                    pv.counts += b.counts; pv.cost += c; pv.requests += b.requests
                    var pt = pv.tools[b.tool] ?? (TokenCounts(), 0, 0)
                    pt.counts += b.counts; pt.cost += c; pt.requests += b.requests
                    pv.tools[b.tool] = pt
                    accs[idx].providerMap[provider] = pv
                }

                var m = accs[idx].modelMap[model] ?? (TokenCounts(), 0, 0, [])
                m.counts += b.counts; m.cost += c; m.requests += b.requests; m.tools.insert(b.tool)
                accs[idx].modelMap[model] = m

                var pj = accs[idx].projectMap[b.project] ?? (TokenCounts(), 0, [])
                pj.counts += b.counts; pj.cost += c; pj.tools.insert(b.tool)
                accs[idx].projectMap[b.project] = pj

                if b.project == "-" {
                    let reason = b.unassigned ?? .unknown
                    var np = accs[idx].nonProjectMap[reason]
                        ?? (counts: TokenCounts(), cost: 0, tools: [], toolCounts: [:])
                    np.counts += b.counts; np.cost += c; np.tools.insert(b.tool)
                    np.toolCounts[b.tool, default: 0] += b.counts.total
                    accs[idx].nonProjectMap[reason] = np
                }
                if b.projectInferred { accs[idx].inferredProjects.insert(b.project) }
                if b.projectFromRule { accs[idx].ruleProjects.insert(b.project) }

                var d = accs[idx].dayMap[b.day] ?? (TokenCounts(), 0)
                d.counts += b.counts; d.cost += c
                accs[idx].dayMap[b.day] = d
                if detail == .text { continue }

                var tm = accs[idx].toolModelMap[b.tool]?[model] ?? (TokenCounts(), 0)
                tm.0 += b.counts; tm.1 += c
                accs[idx].toolModelMap[b.tool, default: [:]][model] = tm

                var pm = accs[idx].projectModelMap[b.project]?[model] ?? (TokenCounts(), 0)
                pm.0 += b.counts; pm.1 += c
                accs[idx].projectModelMap[b.project, default: [:]][model] = pm

                var h = accs[idx].hourMap[b.hour] ?? (TokenCounts(), 0)
                h.counts += b.counts; h.cost += c
                accs[idx].hourMap[b.hour] = h

                var hm = accs[idx].hourModelMap[b.hour]?[model] ?? (TokenCounts(), 0)
                hm.0 += b.counts; hm.1 += c
                accs[idx].hourModelMap[b.hour, default: [:]][model] = hm
            }
        }

        // 全量历史序列（与范围无关，只计算一次）。
        // 冷启动预览和终端简报只需要所选范围，跳过全量历史序列。
        var trend: [DayStat] = []
        var trendByTool: [DayStack] = []
        var trendByModel: [DayStack] = []
        var calendarDays: [DayStat] = []
        var calendarByTool: [DayStack] = []
        var calendarByModel: [DayStack] = []
        if series {
            let startOfToday = cal0.startOfDay(for: now)
            func dayKeys(from start: Date, to end: Date) -> [String] {
                var out: [String] = []
                var d = cal0.startOfDay(for: start)
                let last = cal0.startOfDay(for: end)
                while d <= last {
                    out.append(DayKey.key(for: d, calendar: cal0))
                    guard let next = cal0.date(byAdding: .day, value: 1, to: d) else { break }
                    d = next
                }
                return out
            }
            let barsKeys = dayKeys(from: cal0.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday,
                                   to: startOfToday)
            let calendarKeys: [String] = {
                guard let earliest = dayMapAll.keys.min(), let d = DayKey.date(for: earliest) else { return barsKeys }
                let capped = max(d, cal0.date(byAdding: .day, value: -729, to: startOfToday) ?? d)
                let keys = dayKeys(from: capped, to: startOfToday)
                return keys.count > 1 ? keys : barsKeys
            }()
            func stack(_ m: [String: [String: (TokenCounts, Double)]], day key: String) -> DayStack {
                let parts = (m[key] ?? [:])
                    .filter { !ignoredModels.contains($0.key.lowercased()) }
                    .map { StackPart(name: $0.key, counts: $0.value.0, cost: $0.value.1) }
                    .sorted { $0.counts.total > $1.counts.total }
                return DayStack(day: key, parts: parts)
            }
            func dayStats(_ keys: [String]) -> [DayStat] {
                keys.map { key in
                    let e = dayMapAll[key]
                    return DayStat(day: key, counts: e?.counts ?? TokenCounts(), cost: e?.cost ?? 0)
                }
            }
            trend = dayStats(barsKeys)
            trendByTool = trend.map { stack(dayToolMap, day: $0.day) }
            trendByModel = trend.map { stack(dayModelMap, day: $0.day) }
            calendarDays = dayStats(calendarKeys)
            calendarByTool = calendarDays.map { stack(dayToolMap, day: $0.day) }
            calendarByModel = calendarDays.map { stack(dayModelMap, day: $0.day) }
        }

        var out: [RangeKind: Summary] = [:]
        out.reserveCapacity(accs.count)
        for acc in accs {
            let totalAll = max(1, acc.counts.total)
            let tools = acc.toolMap.map {
                ToolStat(tool: $0.key, counts: $0.value.counts, cost: $0.value.cost,
                         requests: $0.value.requests, share: Double($0.value.counts.total) / Double(totalAll))
            }.sorted { $0.counts.total > $1.counts.total }

            let models = acc.modelMap.filter { !Self.ignoredModels.contains($0.key.lowercased()) }.map {
                ModelStat(model: $0.key, counts: $0.value.counts, cost: $0.value.cost,
                          requests: $0.value.requests, share: Double($0.value.counts.total) / Double(totalAll),
                          tools: Array($0.value.tools).sorted())
            }.sorted { $0.counts.total > $1.counts.total }

            let providers = acc.providerMap.map { key, value in
                ProviderStat(
                    provider: key,
                    counts: value.counts,
                    cost: value.cost,
                    requests: value.requests,
                    tools: value.tools.map { tool, t in
                        ProviderToolStat(tool: tool, counts: t.counts, cost: t.cost, requests: t.requests)
                    }.sorted { ($0.cost, $0.counts.total) > ($1.cost, $1.counts.total) }
                )
            }.sorted { ($0.cost, $0.counts.total) > ($1.cost, $1.counts.total) }

            let days = acc.dayMap.map { DayStat(day: $0.key, counts: $0.value.counts, cost: $0.value.cost) }
                .sorted { $0.day < $1.day }

            let projectModels: [ProjectModels] = detail != .full ? [] : acc.projectMap.keys.map { key in
                let parts = (acc.projectModelMap[key] ?? [:])
                    .map { StackPart(name: $0.key, counts: $0.value.0, cost: $0.value.1) }
                    .sorted { $0.counts.total > $1.counts.total }
                return ProjectModels(project: key, parts: parts)   // 全量：面板/小票都要完整列表
            }
            let toolModels: [ToolModels] = detail != .full ? [] : acc.toolMap.keys.map { key in
                let parts = (acc.toolModelMap[key] ?? [:])
                    .map { StackPart(name: $0.key, counts: $0.value.0, cost: $0.value.1) }
                    .sorted { $0.counts.total > $1.counts.total }
                return ToolModels(tool: key, parts: parts)         // 全量：小票要求完整展示
            }

            let denom = Double(acc.counts.input + acc.counts.cacheRead)
            let hit = denom > 0 ? Double(acc.counts.cacheRead) / denom : 0

            let projects = acc.projectMap.map {
                ProjectStat(project: $0.key, counts: $0.value.counts, cost: $0.value.cost,
                            share: Double($0.value.counts.total) / Double(totalAll),
                            tools: Array($0.value.tools).sorted())
            }.sorted { $0.counts.total > $1.counts.total }
            let nonProject: [NonProjectStat] = acc.nonProjectMap.map { reason, v in
                NonProjectStat(reason: reason, counts: v.counts, cost: v.cost,
                               share: Double(v.counts.total) / Double(totalAll), toolCounts: v.toolCounts)
            }.sorted { $0.counts.total > $1.counts.total }

            let singleDay = (acc.range == .today || acc.range == .yesterday)
            let hours = detail != .full ? [] : (0..<24).map { h -> HourStat in
                let e = acc.hourMap[h]
                return HourStat(hour: h, counts: e?.counts ?? TokenCounts(), cost: e?.cost ?? 0)
            }
            let hoursMode: String = {
                if Fmt.english {
                    return singleDay ? (acc.range == .today ? "Today, hourly" : "Yesterday, hourly")
                                     : "By hour of day (range total)"
                }
                return singleDay ? (acc.range == .today ? "今日逐小时" : "昨日逐小时") : "按钟点分布（范围内汇总）"
            }()
            let hoursByModel = detail != .full ? [] : (0..<24).map { h -> HourStack in
                let parts = (acc.hourModelMap[h] ?? [:])
                    .filter { !ignoredModels.contains($0.key.lowercased()) }
                    .map { StackPart(name: $0.key, counts: $0.value.0, cost: $0.value.1) }
                    .sorted { $0.counts.total > $1.counts.total }
                return HourStack(hour: h, parts: parts)
            }

            var forecastCost: Double? = nil
            var forecastCounts: TokenCounts? = nil
            if acc.range == .thisMonth {
                let dayOfMonth = cal0.component(.day, from: now)
                if let dayRange = cal0.range(of: .day, in: .month, for: now), dayOfMonth > 0 {
                    let totalDays = dayRange.count
                    if totalDays > dayOfMonth {
                        let factor = Double(totalDays) / Double(dayOfMonth)
                        forecastCost = acc.cost * factor
                        var fc = TokenCounts()
                        fc.input = Int64(Double(acc.counts.input) * factor)
                        fc.output = Int64(Double(acc.counts.output) * factor)
                        fc.cacheRead = Int64(Double(acc.counts.cacheRead) * factor)
                        fc.cacheWrite = Int64(Double(acc.counts.cacheWrite) * factor)
                        forecastCounts = fc
                    }
                }
            }

            out[acc.range] = Summary(
                range: acc.range,
                generatedAt: now,
                counts: acc.counts,
                cost: acc.cost,
                requests: acc.requests,
                cacheHitRate: hit,
                tools: tools,
                models: models,
                days: days,
                trendDays: series ? trend : nil,
                projects: projects,
                hours: hours,
                hoursMode: hoursMode,
                unpricedModels: acc.unpriced.sorted(),
                sourceStatuses: statuses,
                previousCounts: acc.prevRange == nil ? nil : acc.prevCounts,
                previousCost: acc.prevRange == nil ? nil : acc.prevCost,
                comparisonMissingPrices: acc.prevRange == nil ? nil : acc.comparisonMissingPrices,
                previousLabel: acc.previousLabel,
                comparableCounts: acc.sameTimeCutoff == nil ? nil : acc.comparableCounts,
                comparableCost: acc.sameTimeCutoff == nil ? nil : acc.comparableCost,
                hoursByModel: hoursByModel,
                trendByTool: series ? trendByTool : nil,
                trendByModel: series ? trendByModel : nil,
                forecastCost: forecastCost,
                forecastCounts: forecastCounts,
                calendarDays: series ? calendarDays : nil,
                calendarByTool: series ? calendarByTool : nil,
                calendarByModel: series ? calendarByModel : nil,
                habitGrid: series ? habitGrid : nil,
                projectModels: projectModels,
                toolModels: toolModels,
                nonProject: nonProject.isEmpty ? nil : nonProject,
                inferredProjects: acc.inferredProjects.isEmpty ? nil : acc.inferredProjects.sorted(),
                ruleProjects: acc.ruleProjects.isEmpty ? nil : acc.ruleProjects.sorted(),
                providers: providers.isEmpty ? nil : providers
            )
        }
        return out
    }

    /// 热扫描：只解析最近活跃的文件，返回今日含缓存总量（用于燃烧速率）
}
