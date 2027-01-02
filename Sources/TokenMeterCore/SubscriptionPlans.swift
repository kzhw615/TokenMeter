import Foundation

/// 跨工具订阅套餐：按 provider（如 opencode-go）归集所有工具的调用，而不是按工具名整体估算。
public struct SubscriptionPlan: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var provider: String
    /// 每月扣费周期起始日（1...31，默认 1 = 自然月；当月没有该日期时取月末）。
    public var cycleStartDay: Int
    public var monthlyFee: Double

    public init(id: String = UUID().uuidString, name: String, provider: String,
                monthlyFee: Double, cycleStartDay: Int = 1) {
        self.id = id
        self.name = name
        self.provider = provider
        self.cycleStartDay = min(31, max(1, cycleStartDay))
        self.monthlyFee = monthlyFee
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, provider, monthlyFee, cycleStartDay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        provider = try c.decode(String.self, forKey: .provider)
        monthlyFee = try c.decode(Double.self, forKey: .monthlyFee)
        // 0.22.39 及更早保存的套餐没有 cycleStartDay，按自然月 1 日迁移。
        cycleStartDay = min(31, max(1, try c.decodeIfPresent(Int.self, forKey: .cycleStartDay) ?? 1))
    }
}

/// 编辑器里单条套餐的问题（与界面文案分离，便于测试与本地化）。
public enum SubscriptionPlanProblem: Equatable, Sendable {
    case emptyName
    case emptyProvider
    case invalidProvider
    case invalidFee
    case invalidCycleDay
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
                cycleStartDay: plan.cycleStartDay))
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
        var cycles: [String: Int] = [:]
        if let data = defaults.data(forKey: "subscriptionCycleStartDays"),
           let decoded = try? JSONDecoder().decode([String: Int].self, from: data) {
            cycles = decoded.mapValues { min(31, max(1, $0)) }
        }
        return SubscriptionConfiguration(plans: plans, subscribedTools: tools,
                                         toolFees: fees, toolCycleStartDays: cycles)
    }
}

public struct SubscriptionConfiguration: Equatable, Sendable {
    public var plans: [SubscriptionPlan]
    public var subscribedTools: Set<String>
    public var toolFees: [String: Double]
    public var toolCycleStartDays: [String: Int]

    public init(plans: [SubscriptionPlan] = [], subscribedTools: Set<String> = [],
                toolFees: [String: Double] = [:], toolCycleStartDays: [String: Int] = [:]) {
        self.plans = plans
        self.subscribedTools = subscribedTools
        self.toolFees = toolFees
        self.toolCycleStartDays = toolCycleStartDays
    }

    public var isEmpty: Bool { plans.isEmpty && subscribedTools.isEmpty }
}

// MARK: - 回本与费用归集

/// 当前扣费周期：每月 `anchorDay` 日开始新周期，到下次起始日前一天结束；
/// 当月没有该日期时取月末（例如 31 日 → 2 月 28/29 日）。
public struct SubscriptionCycle: Codable, Equatable, Sendable {
    public var anchorDay: Int
    public var startDay: String
    public var endDay: String

    public init(anchorDay: Int, startDay: String, endDay: String) {
        self.anchorDay = min(31, max(1, anchorDay))
        self.startDay = startDay
        self.endDay = endDay
    }

    /// 展示用短范围：同年 `12/15–01/14`；跨年 `2026/12/15–2027/01/14`。
    public var rangeLabel: String {
        let s = startDay.split(separator: "-")
        let e = endDay.split(separator: "-")
        guard s.count == 3, e.count == 3 else { return "\(startDay) ~ \(endDay)" }
        if s[0] == e[0] { return "\(s[1])/\(s[2])–\(e[1])/\(e[2])" }
        return "\(s[0])/\(s[1])/\(s[2])–\(e[0])/\(e[1])/\(e[2])"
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
    /// 当前扣费周期。`anchorDay` 1...31；当月没有该日期时取月末。
    /// 今天在起始日之前时归入上个月开始的周期（如 2 日 + 起始日 15 日 → 上月 15 日至本月 14 日）。
    public static func currentCycle(anchorDay rawAnchor: Int, now: Date = Date(),
                                    calendar: Calendar = .current) -> SubscriptionCycle {
        let anchor = min(31, max(1, rawAnchor))
        let today = calendar.startOfDay(for: now)
        func anchorDate(year: Int, month: Int) -> Date {
            let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? today
            let monthStart = calendar.startOfDay(for: first)
            let days = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 28
            let day = min(anchor, days)
            return calendar.date(byAdding: .day, value: day - 1, to: monthStart) ?? monthStart
        }
        func monthStart(offset: Int) -> Date {
            let comps = calendar.dateComponents([.year, .month], from: today)
            let first = calendar.date(from: comps) ?? today
            let shifted = calendar.date(byAdding: .month, value: offset, to: first) ?? first
            return calendar.startOfDay(for: shifted)
        }
        let y = calendar.component(.year, from: today)
        let m = calendar.component(.month, from: today)
        let thisStart = anchorDate(year: y, month: m)
        let start: Date
        let nextStart: Date
        if thisStart <= today {
            start = thisStart
            let nextMonth = monthStart(offset: 1)
            nextStart = anchorDate(year: calendar.component(.year, from: nextMonth),
                                   month: calendar.component(.month, from: nextMonth))
        } else {
            let prevMonth = monthStart(offset: -1)
            start = anchorDate(year: calendar.component(.year, from: prevMonth),
                               month: calendar.component(.month, from: prevMonth))
            nextStart = thisStart
        }
        let end = calendar.date(byAdding: .day, value: -1, to: nextStart) ?? start
        return SubscriptionCycle(anchorDay: anchor,
                                 startDay: DayKey.key(for: start, calendar: calendar),
                                 endDay: DayKey.key(for: end, calendar: calendar))
    }

    /// 当前扣费周期的回本报表。每个套餐/单工具订阅按自己的 `cycleStartDay`（缺省 1 = 自然月）
    /// 汇总对应 provider/工具的等效价值；单工具订阅会扣除已被跨工具套餐覆盖的调用，
    /// 即使两者周期不同也不会重复计等效价值。费用始终按月费计算，`roi = 等效 / 月费`。
    public static func report(buckets: [UsageBucket], pricing: PricingTable,
                              plans: [SubscriptionPlan], subscribedTools: Set<String>,
                              toolFees: [String: Double], toolCycleStartDays: [String: Int] = [:],
                              now: Date = Date(), calendar: Calendar = .current) -> SubscriptionSummary {
        let cleanPlans = SubscriptionPlans.normalized(plans)
        let todayKey = DayKey.key(for: calendar.startOfDay(for: now), calendar: calendar)

        // 一次计算每条分桶的等效费用，保证与费用页/预算使用同一价格与闲时规则。
        var quotePricing = BucketPricing(pricing)
        var costs = [Double](repeating: 0, count: buckets.count)
        for (i, b) in buckets.enumerated() { costs[i] = quotePricing.quote(b).cost }

        struct PlanAccumulator {
            var cost = 0.0
            var requests = 0
            var tokens: Int64 = 0
            var tools: [String: (cost: Double, requests: Int, tokens: Int64)] = [:]
        }
        var planAccs = [PlanAccumulator](repeating: PlanAccumulator(), count: cleanPlans.count)
        let planCycles = cleanPlans.map {
            currentCycle(anchorDay: $0.cycleStartDay, now: now, calendar: calendar)
        }
        let planProviders = cleanPlans.map { SubscriptionPlans.normalizeProvider($0.provider) }
        // 记录哪些调用已被自己的跨工具套餐周期覆盖；单工具订阅据此避免重复计等效。
        var planCovered = [Bool](repeating: false, count: buckets.count)
        for (i, b) in buckets.enumerated() where b.day <= todayKey {
            let provider = UsageProvider.normalize(b.provider)
            for pi in cleanPlans.indices {
                guard provider == planProviders[pi],
                      b.day >= planCycles[pi].startDay, b.day <= planCycles[pi].endDay else { continue }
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
            let anchor = min(31, max(1, toolCycleStartDays[tool] ?? 1))
            let fee = toolFees[tool] ?? 0
            let cycle = currentCycle(anchorDay: anchor, now: now, calendar: calendar)
            var equivalent = 0.0
            var coveredCost = 0.0
            var requests = 0
            var tokens: Int64 = 0
            var hasBucket = false
            for (i, b) in buckets.enumerated()
            where b.tool == tool && b.day <= todayKey && b.day >= cycle.startDay && b.day <= cycle.endDay {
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
                tool: tool, cycleStartDay: anchor, cycle: cycle,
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
