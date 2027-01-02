import Foundation

/// 每月重置锚点：重置日（1...31，短月取月末）+ 时:分（本地时区）。
public struct SubscriptionResetAnchor: Codable, Equatable, Hashable, Sendable {
    public var day: Int
    public var hour: Int
    public var minute: Int

    public init(day: Int = 1, hour: Int = 0, minute: Int = 0) {
        self.day = min(31, max(1, day))
        self.hour = min(23, max(0, hour))
        self.minute = min(59, max(0, minute))
    }

    public static let naturalMonth = SubscriptionResetAnchor(day: 1, hour: 0, minute: 0)

    public var timeText: String { String(format: "%02d:%02d", hour, minute) }

    /// 把 DatePicker 选中的日期转换为按月的重置锚点（只保留日/时/分）。
    public static func from(_ date: Date, calendar: Calendar = .current) -> SubscriptionResetAnchor {
        let c = calendar.dateComponents([.day, .hour, .minute], from: date)
        return SubscriptionResetAnchor(day: c.day ?? 1, hour: c.hour ?? 0, minute: c.minute ?? 0)
    }
}

/// 跨工具订阅套餐：按 provider（如 opencode-go）归集所有工具的调用，而不是按工具名整体估算。
public struct SubscriptionPlan: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var provider: String
    /// 每月重置日（1...31，默认 1 = 自然月；当月没有该日期时取月末）。
    public var cycleStartDay: Int
    /// 每月重置时刻（本地时区，默认 00:00）。
    public var resetHour: Int
    public var resetMinute: Int
    public var monthlyFee: Double

    public init(id: String = UUID().uuidString, name: String, provider: String,
                monthlyFee: Double, cycleStartDay: Int = 1,
                resetHour: Int = 0, resetMinute: Int = 0) {
        self.id = id
        self.name = name
        self.provider = provider
        self.cycleStartDay = min(31, max(1, cycleStartDay))
        self.resetHour = min(23, max(0, resetHour))
        self.resetMinute = min(59, max(0, resetMinute))
        self.monthlyFee = monthlyFee
    }

    public var resetAnchor: SubscriptionResetAnchor {
        SubscriptionResetAnchor(day: cycleStartDay, hour: resetHour, minute: resetMinute)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, provider, monthlyFee, cycleStartDay, resetHour, resetMinute
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        provider = try c.decode(String.self, forKey: .provider)
        monthlyFee = try c.decode(Double.self, forKey: .monthlyFee)
        // 0.22.39 及更早保存的套餐没有 cycleStartDay，按自然月 1 日迁移。
        cycleStartDay = min(31, max(1, try c.decodeIfPresent(Int.self, forKey: .cycleStartDay) ?? 1))
        resetHour = min(23, max(0, try c.decodeIfPresent(Int.self, forKey: .resetHour) ?? 0))
        resetMinute = min(59, max(0, try c.decodeIfPresent(Int.self, forKey: .resetMinute) ?? 0))
    }
}

/// 编辑器里单条套餐的问题（与界面文案分离，便于测试与本地化）。
public enum SubscriptionPlanProblem: Equatable, Sendable {
    case emptyName
    case emptyProvider
    case invalidProvider
    case invalidFee
    case invalidCycleDay
    case invalidResetTime
    /// 与前面第 N 条（0 起）套餐的 provider 重复。
    case duplicateProvider(Int)
}

public enum SubscriptionPlans {
    private static let allowedProviderCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
    /// App 的 UserDefaults 套件（CLI 独立进程读取同一份设置时使用）。
    public static let defaultsSuiteName = "local.tokenmeter.menubar"

    public static func normalizeProvider(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 逐条校验：返回「下标 → 问题」。空数组表示全部可保存。
    public static func problems(in plans: [SubscriptionPlan]) -> [Int: SubscriptionPlanProblem] {
        var issues: [Int: SubscriptionPlanProblem] = [:]
        var firstProvider: [String: Int] = [:]
        for (index, plan) in plans.enumerated() {
            let name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                issues[index] = .emptyName
                continue
            }
            let provider = normalizeProvider(plan.provider)
            if provider.isEmpty {
                issues[index] = .emptyProvider
                continue
            }
            if provider.unicodeScalars.contains(where: { !allowedProviderCharacters.contains($0) }) {
                issues[index] = .invalidProvider
                continue
            }
            if let first = firstProvider[provider] {
                issues[index] = .duplicateProvider(first)
                continue
            }
            firstProvider[provider] = index
            if !plan.monthlyFee.isFinite || plan.monthlyFee <= 0 {
                issues[index] = .invalidFee
            } else if !(1...31).contains(plan.cycleStartDay) {
                issues[index] = .invalidCycleDay
            } else if !(0...23).contains(plan.resetHour) || !(0...59).contains(plan.resetMinute) {
                issues[index] = .invalidResetTime
            }
        }
        return issues
    }

    /// 去掉非法、空白和重复 provider 的套餐，并规范化名称/provider。保留数组顺序。
    public static func normalized(_ plans: [SubscriptionPlan]) -> [SubscriptionPlan] {
        let bad = problems(in: plans)
        var out: [SubscriptionPlan] = []
        var seen = Set<String>()
        for (index, plan) in plans.enumerated() where bad[index] == nil {
            let provider = normalizeProvider(plan.provider)
            guard seen.insert(provider).inserted else { continue }
            out.append(SubscriptionPlan(
                id: plan.id,
                name: plan.name.trimmingCharacters(in: .whitespacesAndNewlines),
                provider: provider,
                monthlyFee: plan.monthlyFee,
                cycleStartDay: plan.cycleStartDay,
                resetHour: plan.resetHour,
                resetMinute: plan.resetMinute))
        }
        return out
    }

    public static func encode(_ plans: [SubscriptionPlan]) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? enc.encode(normalized(plans))
    }

    public static func decode(_ data: Data) -> [SubscriptionPlan] {
        guard let plans = try? JSONDecoder().decode([SubscriptionPlan].self, from: data) else { return [] }
        return normalized(plans)
    }

    /// 给「日志中检测到的 provider」按钮用的默认套餐名；用户可在保存前自行修改。
    public static func suggestedName(for provider: String) -> String {
        switch normalizeProvider(provider) {
        case "opencode-go": return "OpenCode Go"
        case "opencode": return "OpenCode"
        case "openai": return "OpenAI"
        case "anthropic": return "Anthropic"
        case "deepseek", "deepseek-official": return "DeepSeek"
        case "google", "gemini": return "Gemini"
        case "workbuddy-2": return "WorkBuddy 2"
        case "cjj-jksb": return "千问工作区"
        default:
            let p = normalizeProvider(provider)
            return p.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." })
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        }
    }

    /// 从指定 UserDefaults 读取工具级订阅与跨工具套餐配置（App 与 CLI/API 共用同一份存储结构）。
    public static func loadConfiguration(from defaults: UserDefaults) -> SubscriptionConfiguration {
        let plans = defaults.data(forKey: "subscriptionPlans").flatMap(decode) ?? []
        let tools = Set(defaults.stringArray(forKey: "subscriptionTools") ?? [])
        var fees: [String: Double] = [:]
        if let data = defaults.data(forKey: "subscriptionFees"),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            fees = decoded
        }
        // 0.22.43 起使用 subscriptionResetTimes（日/时/分）；向后兼容 0.22.42 的 subscriptionCycleStartDays。
        var anchors: [String: SubscriptionResetAnchor] = [:]
        if let data = defaults.data(forKey: "subscriptionResetTimes"),
           let decoded = try? JSONDecoder().decode([String: SubscriptionResetAnchor].self, from: data) {
            anchors = decoded
        } else if let data = defaults.data(forKey: "subscriptionCycleStartDays"),
                  let decoded = try? JSONDecoder().decode([String: Int].self, from: data) {
            anchors = decoded.mapValues { SubscriptionResetAnchor(day: $0) }
        }
        return SubscriptionConfiguration(plans: plans, subscribedTools: tools,
                                         toolFees: fees, toolResetAnchors: anchors)
    }
}

public struct SubscriptionConfiguration: Equatable, Sendable {
    public var plans: [SubscriptionPlan]
    public var subscribedTools: Set<String>
    public var toolFees: [String: Double]
    public var toolResetAnchors: [String: SubscriptionResetAnchor]

    public init(plans: [SubscriptionPlan] = [], subscribedTools: Set<String> = [],
                toolFees: [String: Double] = [:],
                toolResetAnchors: [String: SubscriptionResetAnchor] = [:]) {
        self.plans = plans
        self.subscribedTools = subscribedTools
        self.toolFees = toolFees
        self.toolResetAnchors = toolResetAnchors
    }

    public var isEmpty: Bool { plans.isEmpty && subscribedTools.isEmpty }
}

// MARK: - 回本与费用归集

/// 当前扣费周期 `[startAt, endAt)`：每月按 `anchorDay` + `resetHour:resetMinute` 重置；
/// 当月没有该日期时取月末（例如 31 日 → 2 月 28/29 日）。
public struct SubscriptionCycle: Codable, Equatable, Sendable {
    public var anchorDay: Int
    public var resetHour: Int
    public var resetMinute: Int
    /// 周期开始（上次重置时刻）所在的本地日期。
    public var startDay: String
    /// 本周期包含的最后一个本地日期（按小时桶归属；重置当天若不到整点仍包含当天）。
    public var endDay: String
    /// 下次重置时刻（`endAt`）所在的本地日期。
    public var resetDay: String
    public var startAt: Date
    public var endAt: Date

    public init(anchorDay: Int, resetHour: Int = 0, resetMinute: Int = 0,
                startDay: String, endDay: String, resetDay: String,
                startAt: Date, endAt: Date) {
        self.anchorDay = min(31, max(1, anchorDay))
        self.resetHour = min(23, max(0, resetHour))
        self.resetMinute = min(59, max(0, resetMinute))
        self.startDay = startDay
        self.endDay = endDay
        self.resetDay = resetDay
        self.startAt = startAt
        self.endAt = endAt
    }

    public var hasTimeOfDay: Bool { resetHour != 0 || resetMinute != 0 }
    public var timeText: String { String(format: "%02d:%02d", resetHour, resetMinute) }

    /// 展示用短范围：
    /// - 00:00 重置按自然日：同年 `12/15–01/14`，跨年 `2026/12/15–2027/01/14`；
    /// - 非整点重置显示重置时刻：`12/15 10:00–01/15 10:00`（跨年带年份）。
    public var rangeLabel: String {
        let s = startDay.split(separator: "-")
        let e = (hasTimeOfDay ? resetDay : endDay).split(separator: "-")
        guard s.count == 3, e.count == 3 else { return "\(startDay) ~ \(endDay)" }
        let startText = hasTimeOfDay ? "\(s[1])/\(s[2]) \(timeText)" : "\(s[1])/\(s[2])"
        let endText = hasTimeOfDay ? "\(e[1])/\(e[2]) \(timeText)" : "\(e[1])/\(e[2])"
        if s[0] == e[0] { return "\(startText)–\(endText)" }
        let startYear = hasTimeOfDay ? "\(s[0])/\(s[1])/\(s[2]) \(timeText)" : "\(s[0])/\(s[1])/\(s[2])"
        let endYear = hasTimeOfDay ? "\(e[0])/\(e[1])/\(e[2]) \(timeText)" : "\(e[0])/\(e[1])/\(e[2])"
        return "\(startYear)–\(endYear)"
    }
}

public struct SubscriptionPlanShare: Codable, Equatable, Sendable, Identifiable {
    public var id: String { tool }
    public var tool: String
    public var equivalentCost: Double
    public var requests: Int
    public var tokens: Int64

    public init(tool: String, equivalentCost: Double, requests: Int, tokens: Int64) {
        self.tool = tool
        self.equivalentCost = equivalentCost
        self.requests = requests
        self.tokens = tokens
    }
}

/// 一个跨工具套餐在当前扣费周期的等效价值与回本倍率。
public struct SubscriptionPlanUsage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var provider: String
    public var cycleStartDay: Int
    public var cycle: SubscriptionCycle
    public var monthlyFee: Double
    public var equivalentCost: Double
    public var roi: Double?
    public var requests: Int
    public var tokens: Int64
    public var byTool: [SubscriptionPlanShare]

    public init(id: String, name: String, provider: String, cycleStartDay: Int = 1,
                cycle: SubscriptionCycle, monthlyFee: Double, equivalentCost: Double,
                roi: Double?, requests: Int, tokens: Int64, byTool: [SubscriptionPlanShare]) {
        self.id = id
        self.name = name
        self.provider = provider
        self.cycleStartDay = cycleStartDay
        self.cycle = cycle
        self.monthlyFee = monthlyFee
        self.equivalentCost = equivalentCost
        self.roi = roi
        self.requests = requests
        self.tokens = tokens
        self.byTool = byTool
    }
}

/// 单工具订阅在当前扣费周期的等效价值（已扣除被跨工具套餐覆盖的部分，避免重复计算）。
public struct SubscriptionToolUsage: Codable, Equatable, Sendable, Identifiable {
    public var id: String { tool }
    public var tool: String
    public var cycleStartDay: Int
    public var cycle: SubscriptionCycle
    public var monthlyFee: Double
    public var equivalentCost: Double
    public var planCoveredCost: Double
    public var roi: Double?
    public var requests: Int
    public var tokens: Int64

    public init(tool: String, cycleStartDay: Int = 1, cycle: SubscriptionCycle,
                monthlyFee: Double, equivalentCost: Double, planCoveredCost: Double,
                roi: Double?, requests: Int, tokens: Int64) {
        self.tool = tool
        self.cycleStartDay = cycleStartDay
        self.cycle = cycle
        self.monthlyFee = monthlyFee
        self.equivalentCost = equivalentCost
        self.planCoveredCost = planCoveredCost
        self.roi = roi
        self.requests = requests
        self.tokens = tokens
    }
}

public struct SubscriptionSummary: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var plans: [SubscriptionPlanUsage]
    public var tools: [SubscriptionToolUsage]
    public var totalMonthlyFee: Double
    public var totalEquivalentCost: Double
    public var netSaving: Double
    public var overallROI: Double?

    public init(generatedAt: Date, plans: [SubscriptionPlanUsage], tools: [SubscriptionToolUsage],
                totalMonthlyFee: Double, totalEquivalentCost: Double, netSaving: Double, overallROI: Double?) {
        self.generatedAt = generatedAt
        self.plans = plans
        self.tools = tools
        self.totalMonthlyFee = totalMonthlyFee
        self.totalEquivalentCost = totalEquivalentCost
        self.netSaving = netSaving
        self.overallROI = overallROI
    }

    public var isEmpty: Bool { plans.isEmpty && tools.isEmpty }

    /// 某个工具本月被跨工具套餐覆盖的等效费用。
    public func planCoveredCost(forTool tool: String) -> Double {
        plans.reduce(0) { total, plan in
            total + plan.byTool.reduce(0) { $0 + ($1.tool == tool ? $1.equivalentCost : 0) }
        }
    }

    /// 覆盖了某个工具用量的套餐名称。
    public func planNames(coveringTool tool: String) -> [String] {
        plans.filter { plan in plan.byTool.contains { $0.tool == tool && $0.equivalentCost > 0 } }
            .map(\.name)
    }
}

/// 某个统计范围/筛选下的费用拆分：按量与订阅（跨工具套餐 + 单工具订阅，不重复计）。
public struct SubscriptionCoverage: Codable, Equatable, Sendable {
    public var totalCost: Double
    public var planCoveredCost: Double
    public var toolCoveredCost: Double
    public var coveredCost: Double
    public var paygCost: Double

    public init(totalCost: Double, planCoveredCost: Double, toolCoveredCost: Double,
                coveredCost: Double, paygCost: Double) {
        self.totalCost = totalCost
        self.planCoveredCost = planCoveredCost
        self.toolCoveredCost = toolCoveredCost
        self.coveredCost = coveredCost
        self.paygCost = paygCost
    }
}

public enum SubscriptionAccounting {
    /// 当前扣费周期 `[startAt, endAt)`：每月按重置日（1...31，短月取月末）与重置时刻（时:分）
    /// 计算。今天在本次重置时刻之前时归入上个月开始（结束于本次重置）的周期；到达重置时刻即进入新周期。
    public static func currentCycle(anchor: SubscriptionResetAnchor, now: Date = Date(),
                                    calendar: Calendar = .current) -> SubscriptionCycle {
        let anchor = SubscriptionResetAnchor(day: anchor.day, hour: anchor.hour, minute: anchor.minute)
        func anchorDate(year: Int, month: Int) -> Date {
            let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
            let days = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
            let day = min(anchor.day, days)
            let dayStart = calendar.startOfDay(for: calendar.date(byAdding: .day, value: day - 1, to: first) ?? first)
            let minuteOffset = anchor.hour * 60 + anchor.minute
            return calendar.date(byAdding: .minute, value: minuteOffset, to: dayStart) ?? dayStart
        }
        func monthFirst(offset: Int) -> Date {
            let comps = calendar.dateComponents([.year, .month], from: now)
            let first = calendar.date(from: comps) ?? now
            return calendar.startOfDay(for: calendar.date(byAdding: .month, value: offset, to: first) ?? first)
        }
        let y = calendar.component(.year, from: now)
        let m = calendar.component(.month, from: now)
        let thisStart = anchorDate(year: y, month: m)
        let start: Date
        let end: Date
        if thisStart > now {
            let prev = monthFirst(offset: -1)
            start = anchorDate(year: calendar.component(.year, from: prev),
                               month: calendar.component(.month, from: prev))
            end = thisStart
        } else {
            start = thisStart
            let next = monthFirst(offset: 1)
            end = anchorDate(year: calendar.component(.year, from: next),
                             month: calendar.component(.month, from: next))
        }
        let startDay = DayKey.key(for: start, calendar: calendar)
        let resetDay = DayKey.key(for: end, calendar: calendar)
        // 最后包含的本地日期：重置时刻前 1 秒所在日期（00:00 重置 → 前一天；10:00 重置 → 当天）。
        let lastIncluded = max(start, end.addingTimeInterval(-1))
        let endDay = DayKey.key(for: lastIncluded, calendar: calendar)
        return SubscriptionCycle(anchorDay: anchor.day, resetHour: anchor.hour, resetMinute: anchor.minute,
                                 startDay: startDay, endDay: endDay, resetDay: resetDay,
                                 startAt: start, endAt: end)
    }

    public static func currentCycle(anchorDay rawAnchor: Int, resetHour: Int = 0, resetMinute: Int = 0,
                                    now: Date = Date(), calendar: Calendar = .current) -> SubscriptionCycle {
        currentCycle(anchor: SubscriptionResetAnchor(day: rawAnchor, hour: resetHour, minute: resetMinute),
                     now: now, calendar: calendar)
    }

    /// 当前扣费周期的回本报表。每个套餐/单工具订阅按自己的重置日与重置时刻汇总对应 provider/工具的
    /// 等效价值；单工具订阅会扣除已被跨工具套餐覆盖的调用，即使两者周期不同也不重复计等效价值。
    /// 分桶是小时粒度：按分桶小时起点归属 `[startAt, endAt)`；重置分钟非 0 时，重置所在小时整桶
    /// 仍归入上一周期，整点重置最精确。费用始终按月费计算，`roi = 等效 / 月费`。
    public static func report(buckets: [UsageBucket], pricing: PricingTable,
                              plans: [SubscriptionPlan], subscribedTools: Set<String>,
                              toolFees: [String: Double],
                              toolResetAnchors: [String: SubscriptionResetAnchor] = [:],
                              now: Date = Date(), calendar: Calendar = .current) -> SubscriptionSummary {
        let cleanPlans = SubscriptionPlans.normalized(plans)
        let todayKey = DayKey.key(for: calendar.startOfDay(for: now), calendar: calendar)

        // 一次计算每条分桶的等效费用，保证与费用页/预算使用同一价格与闲时规则。
        var quotePricing = BucketPricing(pricing)
        var costs = [Double](repeating: 0, count: buckets.count)
        for (i, b) in buckets.enumerated() { costs[i] = quotePricing.quote(b).cost }

        // 每条分桶的小时起点（本地时区），用于按重置时刻精确切分周期。
        var dayCache: [String: Date] = [:]
        var bucketTimes = [Date](repeating: .distantPast, count: buckets.count)
        for (i, b) in buckets.enumerated() {
            let dayStart: Date
            if let cached = dayCache[b.day] {
                dayStart = cached
            } else {
                let value = DayKey.date(from: b.day, calendar: calendar) ?? .distantPast
                dayCache[b.day] = value
                dayStart = value
            }
            guard dayStart != .distantPast else { continue }
            let hour = min(23, max(0, b.hour))
            bucketTimes[i] = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: dayStart) ?? dayStart
        }

        struct PlanAccumulator {
            var cost = 0.0
            var requests = 0
            var tokens: Int64 = 0
            var tools: [String: (cost: Double, requests: Int, tokens: Int64)] = [:]
        }
        var planAccs = [PlanAccumulator](repeating: PlanAccumulator(), count: cleanPlans.count)
        let planCycles = cleanPlans.map {
            currentCycle(anchor: $0.resetAnchor, now: now, calendar: calendar)
        }
        let planProviders = cleanPlans.map { SubscriptionPlans.normalizeProvider($0.provider) }
        // 记录哪些调用已被自己的跨工具套餐周期覆盖；单工具订阅据此避免重复计等效。
        var planCovered = [Bool](repeating: false, count: buckets.count)
        for (i, b) in buckets.enumerated() where b.day <= todayKey {
            let provider = UsageProvider.normalize(b.provider)
            for pi in cleanPlans.indices {
                guard provider == planProviders[pi],
                      bucketTimes[i] >= planCycles[pi].startAt,
                      bucketTimes[i] < planCycles[pi].endAt else { continue }
                planCovered[i] = true
                planAccs[pi].cost += costs[i]
                planAccs[pi].requests += b.requests
                planAccs[pi].tokens += b.counts.total
                var t = planAccs[pi].tools[b.tool] ?? (0, 0, 0)
                t.cost += costs[i]
                t.requests += b.requests
                t.tokens += b.counts.total
                planAccs[pi].tools[b.tool] = t
            }
        }

        var planUsages: [SubscriptionPlanUsage] = []
        for pi in cleanPlans.indices {
            let plan = cleanPlans[pi]
            let acc = planAccs[pi]
            let provider = planProviders[pi]
            let byTool = acc.tools.map {
                SubscriptionPlanShare(tool: $0.key, equivalentCost: $0.value.cost,
                                      requests: $0.value.requests, tokens: $0.value.tokens)
            }.sorted { ($0.equivalentCost, $0.tokens) > ($1.equivalentCost, $1.tokens) }
            planUsages.append(SubscriptionPlanUsage(
                id: plan.id, name: plan.name, provider: provider,
                cycleStartDay: plan.cycleStartDay, cycle: planCycles[pi],
                monthlyFee: plan.monthlyFee, equivalentCost: acc.cost,
                roi: plan.monthlyFee > 0 ? acc.cost / plan.monthlyFee : nil,
                requests: acc.requests, tokens: acc.tokens, byTool: byTool))
        }

        var toolUsages: [SubscriptionToolUsage] = []
        let usedTools = Set(buckets.filter { $0.day <= todayKey }.map(\.tool))
        for tool in usedTools.union(subscribedTools) where subscribedTools.contains(tool) {
            let anchor = toolResetAnchors[tool] ?? .naturalMonth
            let fee = toolFees[tool] ?? 0
            let cycle = currentCycle(anchor: anchor, now: now, calendar: calendar)
            var equivalent = 0.0
            var coveredCost = 0.0
            var requests = 0
            var tokens: Int64 = 0
            var hasBucket = false
            for (i, b) in buckets.enumerated()
            where b.tool == tool && b.day <= todayKey
                && bucketTimes[i] >= cycle.startAt && bucketTimes[i] < cycle.endAt {
                hasBucket = true
                if planCovered[i] {
                    coveredCost += costs[i]
                } else {
                    equivalent += costs[i]
                    requests += b.requests
                    tokens += b.counts.total
                }
            }
            guard hasBucket || fee > 0 else { continue }
            toolUsages.append(SubscriptionToolUsage(
                tool: tool, cycleStartDay: anchor.day, cycle: cycle,
                monthlyFee: fee, equivalentCost: equivalent, planCoveredCost: coveredCost,
                roi: fee > 0 ? equivalent / fee : nil, requests: requests, tokens: tokens))
        }
        toolUsages.sort { ($0.equivalentCost, $0.tool) > ($1.equivalentCost, $1.tool) }

        let totalFee = planUsages.reduce(0) { $0 + $1.monthlyFee } + toolUsages.reduce(0) { $0 + $1.monthlyFee }
        let totalEquivalent = planUsages.reduce(0) { $0 + $1.equivalentCost }
            + toolUsages.reduce(0) { $0 + $1.equivalentCost }
        return SubscriptionSummary(
            generatedAt: now, plans: planUsages, tools: toolUsages,
            totalMonthlyFee: totalFee, totalEquivalentCost: totalEquivalent,
            netSaving: totalEquivalent - totalFee,
            overallROI: totalFee > 0 ? totalEquivalent / totalFee : nil)
    }

    /// 任意 Summary（已按范围/工具/项目筛选）的费用拆分。跨工具套餐只扣匹配 provider 的费用，
    /// 单工具订阅扣该工具剩余部分；两者重叠不重复扣。
    public static func coverage(for summary: Summary, plans: [SubscriptionPlan],
                                subscribedTools: Set<String>) -> SubscriptionCoverage {
        let cleanPlans = SubscriptionPlans.normalized(plans)
        let planProviders = Set(cleanPlans.map { SubscriptionPlans.normalizeProvider($0.provider) })
        var planCovered = 0.0
        var planCoveredByTool: [String: Double] = [:]
        if !planProviders.isEmpty {
            for provider in summary.providers ?? [] {
                let key = UsageProvider.normalize(provider.provider) ?? ""
                guard planProviders.contains(key) else { continue }
                planCovered += provider.cost
                for pt in provider.tools {
                    planCoveredByTool[pt.tool, default: 0] += pt.cost
                }
            }
        }
        var toolCovered = 0.0
        if !subscribedTools.isEmpty {
            for tool in summary.tools where subscribedTools.contains(tool.tool) {
                toolCovered += max(0, tool.cost - (planCoveredByTool[tool.tool] ?? 0))
            }
        }
        let total = max(0, summary.cost)
        let planClamped = min(max(0, planCovered), total)
        let toolClamped = min(max(0, toolCovered), max(0, total - planClamped))
        let covered = planClamped + toolClamped
        return SubscriptionCoverage(
            totalCost: total, planCoveredCost: planClamped, toolCoveredCost: toolClamped,
            coveredCost: covered, paygCost: max(0, total - covered))
    }
}
