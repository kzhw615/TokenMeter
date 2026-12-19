#if os(macOS)
import Foundation
import TokenMeterCore

/// 小票内容：从当前 Summary 整理出一张热敏机打账单需要的全部数字。
struct ReceiptData {
    enum BreakdownMode: String, CaseIterable {
        case tool, project
    }

    struct ToolLine {
        let tool: String
        let cost: Double
        /// 该分组下按费用降序的模型，以及省略个数
        let models: [(model: String, cost: Double)]
        let moreCount: Int
    }

    var title: String
    var rangeLabel: String
    var startDate: String
    var endDate: String
    var issuedAt: String
    var receiptNo: String
    var totalCost: Double
    var requests: Int
    var unpricedCount: Int
    var input: Int64
    var output: Int64
    var cacheRead: Int64
    var total: Int64
    var includeCache: Bool
    var filtered: Bool
    var cacheHitRate: Double
    var streakDays: Int
    var activeDays: Int
    var avgPerActiveDay: Double
    var breakdown: BreakdownMode
    var tools: [ToolLine]

    /// 自定义区间的标题（中文/英文）
    static var customTitle: String { L10n.isEnglish ? "AI BILL" : "AI 账 单" }

    /// yyyy-MM-dd → 2026年11月1日
    static func prettyDay(_ key: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: key) else { return key }
        let out = DateFormatter()
        out.dateFormat = L10n.isEnglish ? "MMM d, yyyy" : "yyyy年M月d日"
        return out.string(from: d)
    }

    static func billTitle(for range: RangeKind) -> String {
        switch range {
        case .today:     return L10n.t("今 日 AI 账 单")
        case .yesterday: return L10n.t("昨 日 AI 账 单")
        case .d7:        return L10n.t("近 7 天 AI 账 单")
        case .d30:       return L10n.t("近 30 天 AI 账 单")
        case .thisMonth: return L10n.t("本 月 AI 账 单")
        case .lastMonth: return L10n.t("上 月 AI 账 单")
        case .all:       return L10n.t("累 计 AI 账 单")
        }
    }

    /// 区间起止（按 range 与「现在」推算；all 使用历史最早有记录日期）
    static func dateRangeLabel(_ range: RangeKind, now: Date = Date(),
                               calendar: Calendar = .current,
                               earliestDayKey: String? = nil) -> (start: String, end: String) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: L10n.isEnglish ? "en_US_POSIX" : "zh_CN")
        fmt.dateFormat = L10n.isEnglish ? "MMM d, yyyy" : "yyyy年M月d日"
        let todayStart = calendar.startOfDay(for: now)
        let start: Date
        let end: Date
        switch range {
        case .today:
            start = todayStart
            end = now
        case .yesterday:
            let y = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? now
            start = y
            end = y
        case .d7:
            start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? now
            end = now
        case .d30:
            start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? now
            end = now
        case .thisMonth:
            start = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            end = now
        case .lastMonth:
            let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            start = calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? now
            end = calendar.date(byAdding: .day, value: -1, to: thisMonth) ?? now
        case .all:
            if let key = earliestDayKey, let d = DayKey.date(from: key, calendar: calendar) {
                start = d
            } else {
                start = todayStart
            }
            end = now
        }
        return (fmt.string(from: start), fmt.string(from: end))
    }

    /// 计算截止今天（或昨天）的连续使用天数
    static func computeStreak(days: [DayStat], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let activeSet = Set(days.filter { $0.counts.total > 0 }.map(\.day))
        guard !activeSet.isEmpty else { return 0 }
        let today = calendar.startOfDay(for: now)
        let todayKey = DayKey.key(for: today, calendar: calendar)
        var cursor: Date
        if activeSet.contains(todayKey) {
            cursor = today
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  activeSet.contains(DayKey.key(for: yesterday, calendar: calendar)) {
            cursor = yesterday
        } else {
            return 0
        }
        var streak = 0
        while activeSet.contains(DayKey.key(for: cursor, calendar: calendar)) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    /// 组装小票。默认按工具分组列出全部模型；可传 `topModelsPerTool: 5` 精简展示或切 `breakdown: .project` 按项目汇总。
    init(summary s: Summary, now: Date = Date(), calendar: Calendar = .current,
         startOverride: String? = nil, topModelsPerTool: Int = .max,
         customStart: String? = nil, customEnd: String? = nil,
         presetRange: RangeKind? = nil, scope: UsageScope = UsageScope(),
         breakdown: BreakdownMode = .tool) {
        let historyDays = s.calendarDays ?? s.days
        let earliestKey = historyDays.first(where: { $0.counts.total > 0 })?.day
        let (start, end) = Self.dateRangeLabel(s.range, now: now, calendar: calendar, earliestDayKey: earliestKey)
        let isCustom = customStart != nil || customEnd != nil
        if let presetRange {
            title = Self.billTitle(for: presetRange)
            rangeLabel = presetRange.label
        } else {
            title = isCustom ? Self.customTitle : Self.billTitle(for: s.range)
            rangeLabel = isCustom ? L10n.t("自定义区间") : s.range.label
        }
        startDate = customStart.map(Self.prettyDay) ?? startOverride ?? start
        endDate = customEnd.map(Self.prettyDay) ?? end

        let df = DateFormatter()
        df.locale = Locale(identifier: L10n.isEnglish ? "en_US_POSIX" : "zh_CN")
        df.dateFormat = L10n.isEnglish ? "yyyy-MM-dd HH:mm" : "yyyy年M月d日 HH:mm"
        issuedAt = df.string(from: now)

        let noFmt = DateFormatter()
        noFmt.locale = Locale(identifier: "en_US_POSIX")
        noFmt.dateFormat = "yyyyMMdd"
        receiptNo = "\(noFmt.string(from: now))-\(String(format: "%04d", s.requests % 10000))"

        totalCost = s.cost
        requests = s.requests
        unpricedCount = s.unpricedModels.count
        input = s.counts.input
        output = s.counts.output
        cacheRead = s.counts.cacheRead
        total = scope.total(s.counts)
        includeCache = scope.includeCache
        filtered = scope.tool != nil || scope.project != nil
        cacheHitRate = s.cacheHitRate
        let streakEnd = customEnd.flatMap { DayKey.date(from: $0, calendar: calendar) } ?? now
        streakDays = Self.computeStreak(days: s.days, now: streakEnd, calendar: calendar)
        activeDays = s.days.filter { $0.counts.total > 0 }.count
        avgPerActiveDay = activeDays > 0 ? s.cost / Double(activeDays) : 0
        self.breakdown = breakdown

        tools = Self.buildLines(from: s, breakdown: breakdown, limit: topModelsPerTool)
    }

    private static func buildLines(from s: Summary, breakdown: BreakdownMode, limit: Int) -> [ToolLine] {
        func sliceModels(_ parts: [StackPart]?) -> ([(model: String, cost: Double)], Int) {
            guard let parts, !parts.isEmpty else { return ([], 0) }
            let sorted = parts.filter { $0.cost > 0 || $0.counts.total > 0 }
                .sorted { ($0.cost, $0.counts.total) > ($1.cost, $1.counts.total) }
            let shown = sorted.prefix(limit).map { (model: $0.name, cost: $0.cost) }
            return (Array(shown), max(0, sorted.count - limit))
        }

        switch breakdown {
        case .tool:
            let byTool: [String: [StackPart]] = Dictionary(
                uniqueKeysWithValues: (s.toolModels ?? []).map { ($0.tool, $0.parts) })
            return s.tools.map { t in
                if let parts = byTool[t.tool], !parts.isEmpty {
                    let (shown, more) = sliceModels(parts)
                    return ToolLine(tool: t.tool, cost: t.cost, models: shown, moreCount: more)
                }
                let names = s.models.filter { $0.tools.contains(t.tool) }
                    .sorted { $0.counts.total > $1.counts.total }
                let shown = names.prefix(limit).map { (model: $0.model, cost: 0.0) }
                return ToolLine(tool: t.tool, cost: t.cost, models: Array(shown),
                                moreCount: max(0, names.count - limit))
            }
            .sorted { ($0.cost, $0.tool) > ($1.cost, $1.tool) }

        case .project:
            let byProject: [String: [StackPart]] = Dictionary(
                uniqueKeysWithValues: (s.projectModels ?? []).map { ($0.project, $0.parts) })
            return s.projects.filter { $0.cost > 0 || $0.counts.total > 0 }.map { p in
                let label: String
                if p.project == "-" {
                    // 非项目会话：按原因拆分后只有一类就用原因名，否则用总称
                    if let np = s.nonProject, np.count == 1 {
                        label = UnassignedReasonLabel.title(np[0].reason)
                    } else {
                        label = L10n.t("非项目会话")
                    }
                } else {
                    label = p.project + (s.inferredProjects?.contains(p.project) == true ? " ≈" : "")
                }
                let (shown, more) = sliceModels(byProject[p.project])
                return ToolLine(tool: label, cost: p.cost, models: shown, moreCount: more)
            }
            .sorted { ($0.cost, $0.tool) > ($1.cost, $1.tool) }
        }
    }
}
#endif
