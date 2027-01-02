import Foundation

/// 四个口径的 token 计数（与各家 harness 日志对齐）
public struct TokenCounts: Codable, Hashable, Sendable {
    public var input: Int64       // 未命中缓存的输入
    public var output: Int64      // 输出（含 reasoning）
    public var cacheRead: Int64   // 缓存读取
    public var cacheWrite: Int64  // 缓存写入

    public init(input: Int64 = 0, output: Int64 = 0, cacheRead: Int64 = 0, cacheWrite: Int64 = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    /// 含缓存口径总量
    public var total: Int64 { input + output + cacheRead + cacheWrite }

    public static func + (l: TokenCounts, r: TokenCounts) -> TokenCounts {
        TokenCounts(input: l.input + r.input,
                    output: l.output + r.output,
                    cacheRead: l.cacheRead + r.cacheRead,
                    cacheWrite: l.cacheWrite + r.cacheWrite)
    }

    public static func += (l: inout TokenCounts, r: TokenCounts) { l = l + r }
}

/// 一个文件解析/缓存复用后的聚合桶：某天 + 某小时 + 某工具 + 某模型 + 某项目
public struct UsageBucket: Codable, Hashable, Sendable {
    public var day: String        // yyyy-MM-dd（本地时区）
    public var hour: Int          // 0...23
    public var tool: String
    public var model: String
    /// 日志中记录的模型供应商 ID（如 opencode-go），用于跨工具套餐归集；旧缓存或无法识别时为 nil。
    public var provider: String?
    public var project: String    // 项目/仓库名；未知为 "-"
    public var counts: TokenCounts
    public var requests: Int      // 模型调用次数
    /// 是否属于 >272K 长上下文调用（决定 OpenAI 等厂商的长上下文阶梯单价）
    public var longContext: Bool
    /// project == "-" 时的原因分类（临时目录/家目录/工具目录/未知）；旧缓存为 nil，按 .unknown 处理
    public var unassigned: UnassignedReason?
    /// 项目名是否由会话内工具调用推断得出（UI 标「推断」，不当精确归属）
    public var projectInferred: Bool
    /// 项目名是否由 project-rules.json 的路径前缀规则归类（UI 标「规则」）
    public var projectFromRule: Bool

    public init(day: String, hour: Int = 0, tool: String, model: String, project: String = "-",
                counts: TokenCounts, requests: Int, longContext: Bool = false,
                unassigned: UnassignedReason? = nil, projectInferred: Bool = false,
                projectFromRule: Bool = false, provider: String? = nil) {
        self.day = day
        self.hour = hour
        self.tool = tool
        self.model = model
        self.provider = provider
        self.project = project
        self.counts = counts
        self.requests = requests
        self.longContext = longContext
        self.unassigned = unassigned
        self.projectInferred = projectInferred
        self.projectFromRule = projectFromRule
    }

    private enum CodingKeys: String, CodingKey {
        case day, hour, tool, model, provider, project, counts, requests, longContext, unassigned, projectInferred, projectFromRule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 0
        tool = try c.decode(String.self, forKey: .tool)
        model = try c.decode(String.self, forKey: .model)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        project = try c.decodeIfPresent(String.self, forKey: .project) ?? "-"
        counts = try c.decode(TokenCounts.self, forKey: .counts)
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        longContext = try c.decodeIfPresent(Bool.self, forKey: .longContext) ?? false
        unassigned = try c.decodeIfPresent(UnassignedReason.self, forKey: .unassigned)
        projectInferred = try c.decodeIfPresent(Bool.self, forKey: .projectInferred) ?? false
        projectFromRule = try c.decodeIfPresent(Bool.self, forKey: .projectFromRule) ?? false
    }
}

public enum RangeKind: String, CaseIterable, Codable, Sendable {
    case today, yesterday, d7, d30, thisMonth, lastMonth, all
    /// 用于面板上的一排切换标签：英文要短，否则 7 个标签会换行
    public var tabLabel: String {
        guard Fmt.english else { return label }
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yest."
        case .d7: return "7d"
        case .d30: return "30d"
        case .thisMonth: return "This mo."
        case .lastMonth: return "Last mo."
        case .all: return "All"
        }
    }

    public var label: String {
        if Fmt.english {
            switch self {
            case .today: return "Today"
            case .yesterday: return "Yesterday"
            case .d7: return "7 days"
            case .d30: return "30 days"
            case .thisMonth: return "This month"
            case .lastMonth: return "Last month"
            case .all: return "All"
            }
        }
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .d7: return "近 7 天"
        case .d30: return "近 30 天"
        case .thisMonth: return "本月"
        case .lastMonth: return "上月"
        case .all: return "全部"
        }
    }
    /// 范围起始日（本地当天 0 点）的 day key；all 返回 nil
    public func startDayKey(now: Date = Date(), calendar: Calendar = .current) -> String? {
        let startOfDay = calendar.startOfDay(for: now)
        switch self {
        case .today: return DayKey.key(for: startOfDay, calendar: calendar)
        case .yesterday:
            let d = calendar.date(byAdding: .day, value: -1, to: startOfDay)!
            return DayKey.key(for: d, calendar: calendar)
        case .d7:
            let d = calendar.date(byAdding: .day, value: -6, to: startOfDay)!
            return DayKey.key(for: d, calendar: calendar)
        case .d30:
            let d = calendar.date(byAdding: .day, value: -29, to: startOfDay)!
            return DayKey.key(for: d, calendar: calendar)
        case .thisMonth:
            let comps = calendar.dateComponents([.year, .month], from: now)
            return DayKey.key(for: calendar.date(from: comps)!, calendar: calendar)
        case .lastMonth:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let thisMonthStart = calendar.date(from: comps)!
            let d = calendar.date(byAdding: .month, value: -1, to: thisMonthStart)!
            return DayKey.key(for: d, calendar: calendar)
        case .all: return nil
        }
    }
    /// 环比对象的自然语言说明（配合 previousDayRange 的起止日给出具体日期）
    public func previousPeriodName(now: Date = Date(), calendar: Calendar = .current) -> String? {
        if Fmt.english {
            switch self {
            case .today: return "yesterday"
            case .yesterday: return "the day before"
            case .d7: return "previous 7 days"
            case .d30: return "previous 30 days"
            case .thisMonth: return "same time last month"
            case .lastMonth:
                guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
                      let target = calendar.date(byAdding: .month, value: -2, to: monthStart) else { return nil }
                let c = calendar.dateComponents([.year, .month], from: target)
                guard let y = c.year, let m = c.month else { return nil }
                return String(format: "%d/%02d", y, m)
            case .all: return nil
            }
        }
        switch self {
        case .today: return "昨天"
        case .yesterday: return "前天"
        case .d7: return "前 7 天"
        case .d30: return "前 30 天"
        case .thisMonth: return "上月同期"
        case .lastMonth:
            // 「上月」的上一个月：从本月 1 号往前推 2 个月
            guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
                  let target = calendar.date(byAdding: .month, value: -2, to: monthStart) else { return nil }
            let c = calendar.dateComponents([.year, .month], from: target)
            guard let y = c.year, let m = c.month else { return nil }
            return "\(y) 年 \(m) 月"
        case .all: return nil
        }
    }

    /// 上一个等长周期的起止日（用于环比）；`.all` 无环比
    public func previousDayRange(now: Date = Date(), calendar: Calendar = .current) -> (start: String, end: String)? {
        guard let startKey = startDayKey(now: now, calendar: calendar),
              let start = DayKey.date(from: startKey, calendar: calendar) else { return nil }
        // 本月：与上月同期（上月 1 号到同一天）对比，而不是「上月最后 N 天」
        if self == .thisMonth {
            let comps = calendar.dateComponents([.year, .month, .day], from: now)
            guard let day = comps.day, comps.year != nil, comps.month != nil else { return nil }
            var prevComps = DateComponents()
            prevComps.year = comps.year
            prevComps.month = (comps.month ?? 1) - 1
            prevComps.day = 1
            guard let prevFirst = calendar.date(from: prevComps) else { return nil }
            let prevMonthDays = calendar.range(of: .day, in: .month, for: prevFirst)?.count ?? day
            let clampedDay = min(day, prevMonthDays)
            guard let prevSameDay = calendar.date(byAdding: .day, value: clampedDay - 1, to: prevFirst) else { return nil }
            return (DayKey.key(for: prevFirst, calendar: calendar),
                    DayKey.key(for: prevSameDay, calendar: calendar))
        }
        // 上月：与「上上月」整月对比（自然月，长度可以不同，语义才对得上标签）
        if self == .lastMonth {
            guard let ek = endDayKey(now: now, calendar: calendar),
                  let lastMonthStart = DayKey.date(from: ek, calendar: calendar) else { return nil }
            // lastMonthStart 是「昨天」；上月起点 = 上月 1 号
            guard let monthStart = calendar.dateInterval(of: .month, for: lastMonthStart)?.start,
                  let prevMonthStart = calendar.date(byAdding: .month, value: -1, to: monthStart),
                  let prevMonthEnd = calendar.date(byAdding: .day, value: -1, to: monthStart) else { return nil }
            return (DayKey.key(for: prevMonthStart, calendar: calendar),
                    DayKey.key(for: prevMonthEnd, calendar: calendar))
        }
        // 其余：昨天=与起始同一天；其他=今天
        let end: Date
        switch self {
        case .yesterday:
            end = start
        case .lastMonth:
            guard let ek = endDayKey(now: now, calendar: calendar),
                  let d = DayKey.date(from: ek, calendar: calendar) else { return nil }
            end = d
        default:
            end = calendar.startOfDay(for: now)
        }
        let days = (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1
        guard days > 0,
              let prevEnd = calendar.date(byAdding: .day, value: -1, to: start),
              let prevStart = calendar.date(byAdding: .day, value: -(days - 1), to: prevEnd) else { return nil }
        return (DayKey.key(for: prevStart, calendar: calendar), DayKey.key(for: prevEnd, calendar: calendar))
    }

    /// 预设本身的结束日。开放式范围返回 nil。
    public func endDayKey(now: Date = Date(), calendar: Calendar = .current) -> String? {
        switch self {
        case .yesterday: return startDayKey(now: now, calendar: calendar)
        case .lastMonth:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let thisMonthStart = calendar.date(from: comps)!
            let d = calendar.date(byAdding: .day, value: -1, to: thisMonthStart)!
            return DayKey.key(for: d, calendar: calendar)
        default: return nil
        }
    }

    /// 报表只覆盖统计时点所在日及以前。未来时间戳仍留给数据体检，跨日后自然计入。
    func reportEndDay(now: Date, calendar: Calendar = .current) -> String {
        endDayKey(now: now, calendar: calendar) ?? DayKey.key(for: now, calendar: calendar)
    }
}

public enum DayKey {
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let lock = NSLock()
    private static var zone = TimeZone.current
    /// 日期和小时必须使用同一个时区。系统切换时区后，初始化过的 DateFormatter 不会自行切换。
    private static func configure(_ calendar: Calendar) {
        let requested = calendar.timeZone
        if requested != zone {
            fmt.timeZone = requested
            zone = requested
        }
    }
    public static func date(from key: String, calendar: Calendar = .current) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        configure(calendar)
        return fmt.date(from: key)
    }

    public static func key(for date: Date, calendar: Calendar = .current) -> String {
        lock.lock()
        defer { lock.unlock() }
        configure(calendar)
        return fmt.string(from: date)
    }
    public static func date(for key: String) -> Date? {
        date(from: key)
    }
}

public struct ToolStat: Codable, Sendable {
    public var tool: String
    public var counts: TokenCounts
    public var cost: Double
    public var requests: Int
    public var share: Double   // 0...1，按含缓存总量
}

public struct ModelStat: Codable, Sendable {
    public var model: String
    public var counts: TokenCounts
    public var cost: Double
    public var requests: Int
    public var share: Double
    public var tools: [String]
}

public struct DayStat: Codable, Sendable, Equatable {
    public var day: String
    public var counts: TokenCounts
    public var cost: Double
}

/// 堆叠柱的一段：某天某个工具（或模型）的用量
public struct StackPart: Codable, Sendable, Equatable {
    public var name: String
    public var counts: TokenCounts
    public var cost: Double
    public init(name: String, counts: TokenCounts, cost: Double) {
        self.name = name
        self.counts = counts
        self.cost = cost
    }
}

/// 一天的堆叠构成（parts 已按用量降序）
public struct DayStack: Codable, Sendable, Equatable {
    public var day: String
    public var parts: [StackPart]
    public init(day: String, parts: [StackPart]) {
        self.day = day
        self.parts = parts
    }
}

public struct ProjectStat: Codable, Sendable {
    public var project: String
    public var counts: TokenCounts
    public var cost: Double
    public var share: Double
    public var tools: [String]
}

/// 非项目会话（project == "-"）按原因分类的汇总，用于「按项目」下方分组展示。
public struct NonProjectStat: Codable, Sendable {
    public var reason: UnassignedReason
    public var counts: TokenCounts
    public var cost: Double
    public var share: Double
    /// 各工具用量（tokens），按用量降序的数组由使用处排序
    public var toolCounts: [String: Int64]

    public init(reason: UnassignedReason, counts: TokenCounts, cost: Double, share: Double,
                toolCounts: [String: Int64]) {
        self.reason = reason
        self.counts = counts
        self.cost = cost
        self.share = share
        self.toolCounts = toolCounts
    }
}

public struct HourStat: Codable, Sendable {
    public var hour: Int
    public var counts: TokenCounts
    public var cost: Double
}

/// 某个钟点的堆叠构成（parts 已按用量降序）
public struct HourStack: Codable, Sendable {
    public var hour: Int
    public var parts: [StackPart]
    public init(hour: Int, parts: [StackPart]) {
        self.hour = hour
        self.parts = parts
    }
}

public struct Summary: Codable, Sendable {
    public var range: RangeKind
    public var generatedAt: Date
    public var counts: TokenCounts
    public var cost: Double
    public var requests: Int
    public var cacheHitRate: Double        // cacheRead / (input + cacheRead)
    public var tools: [ToolStat]
    public var models: [ModelStat]
    public var days: [DayStat]             // 升序（按所选范围）
    public var trendDays: [DayStat]?       // 近 30 天（含补零），与范围无关；series=false 时为 nil
    public var projects: [ProjectStat]     // 按项目降序
    public var hours: [HourStat]           // 逐小时（单日为当日 24 桶；多日为范围内按钟点汇总）
    public var hoursMode: String           // 逐小时图的标题说明
    public var unpricedModels: [String]    // 没有价格表条目的模型
    public var sourceStatuses: [SourceStatus]
    /// 环比：上一个等长周期的总量（用于「本周 vs 上周」）
    public var previousCounts: TokenCounts?
    public var previousCost: Double?
    /// 任一可比时段中存在缺价时，不以零元作为费用涨幅的分母。
    public var comparisonMissingPrices: Bool?
    /// 环比对象说明，如「昨天同期（0:00–10:00）」「前 7 天（11/04–11/10）」
    public var previousLabel: String?
    /// 与 previousCounts 同口径的「本期」值（今天只算已过完整点），保证百分比公平
    public var comparableCounts: TokenCounts?
    public var comparableCost: Double?
    /// 逐小时按模型拆分（堆叠柱状图）
    public var hoursByModel: [HourStack]?
    /// 近 30 天按工具拆分的每日用量（堆叠柱状图）
    public var trendByTool: [DayStack]?
    /// 近 30 天按模型拆分的每日用量（堆叠柱状图）
    public var trendByModel: [DayStack]?
    /// 本月预测（仅在 range == .month 时有效）
    public var forecastCost: Double?
    public var forecastCounts: TokenCounts?
    /// 日历热力图用：全部历史（柱状趋势固定最近 30 天）
    public var calendarDays: [DayStat]?
    public var calendarByTool: [DayStack]?
    public var calendarByModel: [DayStack]?
    /// 使用习惯：7×24 的用量矩阵（下标 = 周几*24 + 小时，周几 0=周日）
    public var habitGrid: [Int64]?
    /// 每个项目用了哪些模型（面板里点开项目看明细）
    public var projectModels: [ProjectModels]?
    /// 每个工具用了哪些模型（面板里点开工具看明细）
    public var toolModels: [ToolModels]?
    /// 非项目会话（project == "-"）按原因拆分：临时目录 / 家目录 / 工具任务目录 / 未知项目
    public var nonProject: [NonProjectStat]?
    /// 项目名由会话内工具调用推断得出的项目（UI 加「推断」标记）
    public var inferredProjects: [String]?
    /// 含「按路径规则归类」用量的项目（UI 加「规则」标记）
    public var ruleProjects: [String]?
    /// 按 provider 汇总的费用与工具拆分（仅含日志能识别 provider 的调用；旧缓存或无法识别的不在其中）
    public var providers: [ProviderStat]?
}

/// 某个 provider 的用量汇总，以及对所用工具的拆分
public struct ProviderStat: Codable, Sendable, Equatable {
    public var provider: String
    public var counts: TokenCounts
    public var cost: Double
    public var requests: Int
    public var tools: [ProviderToolStat]

    public init(provider: String, counts: TokenCounts, cost: Double, requests: Int, tools: [ProviderToolStat]) {
        self.provider = provider
        self.counts = counts
        self.cost = cost
        self.requests = requests
        self.tools = tools
    }
}

public struct ProviderToolStat: Codable, Sendable, Equatable {
    public var tool: String
    public var counts: TokenCounts
    public var cost: Double
    public var requests: Int

    public init(tool: String, counts: TokenCounts, cost: Double, requests: Int) {
        self.tool = tool
        self.counts = counts
        self.cost = cost
        self.requests = requests
    }
}

/// 某个工具的模型构成（parts 已按用量降序）
public struct ToolModels: Codable, Sendable {
    public var tool: String
    public var parts: [StackPart]
    public init(tool: String, parts: [StackPart]) {
        self.tool = tool
        self.parts = parts
    }
}

/// 某个项目的模型构成（parts 已按用量降序）
public struct ProjectModels: Codable, Sendable {
    public var project: String
    public var parts: [StackPart]
    public init(project: String, parts: [StackPart]) {
        self.project = project
        self.parts = parts
    }
}

public struct SourceStatus: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var files: Int
    public var note: String?
    /// 可恢复的读取错误。来源本身不记录用量时只带说明，不影响其他来源的报表。
    public var failedFiles: Int? = nil
    public var hasReadFailure: Bool { enabled && (failedFiles ?? 0) > 0 }
}
