import Foundation

/// 跨工具订阅套餐：按 provider（如 opencode-go）归集所有工具的调用，而不是按工具名整体估算。
public struct SubscriptionPlan: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var provider: String
    public var monthlyFee: Double

    public init(id: String = UUID().uuidString, name: String, provider: String, monthlyFee: Double) {
        self.id = id
        self.name = name
        self.provider = provider
        self.monthlyFee = monthlyFee
    }
}

/// 编辑器里单条套餐的问题（与界面文案分离，便于测试与本地化）。
public enum SubscriptionPlanProblem: Equatable, Sendable {
    case emptyName
    case emptyProvider
    case invalidProvider
    case invalidFee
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
                monthlyFee: plan.monthlyFee))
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
        return SubscriptionConfiguration(plans: plans, subscribedTools: tools, toolFees: fees)
    }
}

public struct SubscriptionConfiguration: Equatable, Sendable {
    public var plans: [SubscriptionPlan]
    public var subscribedTools: Set<String>
    public var toolFees: [String: Double]

    public init(plans: [SubscriptionPlan] = [], subscribedTools: Set<String> = [], toolFees: [String: Double] = [:]) {
        self.plans = plans
        self.subscribedTools = subscribedTools
        self.toolFees = toolFees
    }

    public var isEmpty: Bool { plans.isEmpty && subscribedTools.isEmpty }
}

// MARK: - 回本与费用归集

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

/// 一个跨工具套餐的本月等效价值与回本倍率。
public struct SubscriptionPlanUsage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var provider: String
    public var monthlyFee: Double
    public var equivalentCost: Double
    public var roi: Double?
    public var requests: Int
    public var tokens: Int64
    public var byTool: [SubscriptionPlanShare]

    public init(id: String, name: String, provider: String, monthlyFee: Double, equivalentCost: Double,
                roi: Double?, requests: Int, tokens: Int64, byTool: [SubscriptionPlanShare]) {
        self.id = id
        self.name = name
        self.provider = provider
        self.monthlyFee = monthlyFee
        self.equivalentCost = equivalentCost
        self.roi = roi
        self.requests = requests
        self.tokens = tokens
        self.byTool = byTool
    }
}

/// 单工具订阅的本月等效价值（已扣除被跨工具套餐覆盖的部分，避免重复计算）。
public struct SubscriptionToolUsage: Codable, Equatable, Sendable, Identifiable {
    public var id: String { tool }
    public var tool: String
    public var monthlyFee: Double
    public var equivalentCost: Double
    public var planCoveredCost: Double
    public var roi: Double?
    public var requests: Int
    public var tokens: Int64

    public init(tool: String, monthlyFee: Double, equivalentCost: Double, planCoveredCost: Double,
                roi: Double?, requests: Int, tokens: Int64) {
        self.tool = tool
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
    /// 本月回本报表。跨工具套餐按 provider 匹配 summary.providers；单工具订阅按工具匹配，
    /// 并扣除已被套餐覆盖的部分，保证同一笔调用只计入一次等效价值。
    public static func report(month: Summary, plans: [SubscriptionPlan],
                              subscribedTools: Set<String>, toolFees: [String: Double]) -> SubscriptionSummary {
        let cleanPlans = SubscriptionPlans.normalized(plans)

        var byProvider: [String: ProviderStat] = [:]
        for raw in month.providers ?? [] {
            guard let key = UsageProvider.normalize(raw.provider) else { continue }
            if var existing = byProvider[key] {
                existing.counts += raw.counts
                existing.cost += raw.cost
                existing.requests += raw.requests
                existing.tools = mergeProviderTools(existing.tools, raw.tools)
                byProvider[key] = existing
            } else {
                byProvider[key] = raw
            }
        }

        var planUsages: [SubscriptionPlanUsage] = []
        var planCoveredByTool: [String: Double] = [:]
        var planCoveredCountsByTool: [String: Int64] = [:]
        var planCoveredRequestsByTool: [String: Int] = [:]
        for plan in cleanPlans {
            let provider = SubscriptionPlans.normalizeProvider(plan.provider)
            let stat = byProvider[provider]
            let byTool = (stat?.tools ?? []).map {
                SubscriptionPlanShare(tool: $0.tool, equivalentCost: $0.cost,
                                      requests: $0.requests, tokens: $0.counts.total)
            }.sorted { ($0.equivalentCost, $0.tokens) > ($1.equivalentCost, $1.tokens) }
            let equivalent = stat?.cost ?? 0
            planUsages.append(SubscriptionPlanUsage(
                id: plan.id, name: plan.name, provider: provider, monthlyFee: plan.monthlyFee,
                equivalentCost: equivalent, roi: plan.monthlyFee > 0 ? equivalent / plan.monthlyFee : nil,
                requests: stat?.requests ?? 0, tokens: stat?.counts.total ?? 0, byTool: byTool))
            for share in byTool {
                planCoveredByTool[share.tool, default: 0] += share.equivalentCost
                planCoveredCountsByTool[share.tool, default: 0] += share.tokens
                planCoveredRequestsByTool[share.tool, default: 0] += share.requests
            }
        }

        var toolUsages: [SubscriptionToolUsage] = []
        let candidateTools = Set(month.tools.map(\.tool)).union(subscribedTools)
        for tool in candidateTools where subscribedTools.contains(tool) {
            let stat = month.tools.first { $0.tool == tool }
            let fee = toolFees[tool] ?? 0
            guard stat != nil || fee > 0 else { continue }
            let toolCost = stat?.cost ?? 0
            let covered = min(toolCost, planCoveredByTool[tool] ?? 0)
            let equivalent = max(0, toolCost - covered)
            let requests = max(0, (stat?.requests ?? 0) - (planCoveredRequestsByTool[tool] ?? 0))
            let tokens = max(0, (stat?.counts.total ?? 0) - (planCoveredCountsByTool[tool] ?? 0))
            toolUsages.append(SubscriptionToolUsage(
                tool: tool, monthlyFee: fee, equivalentCost: equivalent, planCoveredCost: covered,
                roi: fee > 0 ? equivalent / fee : nil, requests: requests, tokens: tokens))
        }
        toolUsages.sort { ($0.equivalentCost, $0.tool) > ($1.equivalentCost, $1.tool) }

        let totalFee = planUsages.reduce(0) { $0 + $1.monthlyFee } + toolUsages.reduce(0) { $0 + $1.monthlyFee }
        let totalEquivalent = planUsages.reduce(0) { $0 + $1.equivalentCost }
            + toolUsages.reduce(0) { $0 + $1.equivalentCost }
        return SubscriptionSummary(
            generatedAt: month.generatedAt, plans: planUsages, tools: toolUsages,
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

    private static func mergeProviderTools(_ lhs: [ProviderToolStat], _ rhs: [ProviderToolStat]) -> [ProviderToolStat] {
        var map: [String: ProviderToolStat] = [:]
        for item in lhs + rhs {
            if var existing = map[item.tool] {
                existing.counts += item.counts
                existing.cost += item.cost
                existing.requests += item.requests
                map[item.tool] = existing
            } else {
                map[item.tool] = item
            }
        }
        return map.values.sorted { ($0.cost, $0.counts.total) > ($1.cost, $1.counts.total) }
    }
}
