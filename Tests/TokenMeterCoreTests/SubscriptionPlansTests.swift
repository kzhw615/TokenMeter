import XCTest
@testable import TokenMeterCore

final class SubscriptionPlansTests: XCTestCase {
    private let pricing = PricingTable(prices: [
        ModelPrice(pattern: "model-a", input: 1, output: 2, cacheRead: 0.1, cacheWrite: 0.2, note: "test"),
    ])

    private func plan(_ name: String, _ provider: String, _ fee: Double, id: String = UUID().uuidString) -> SubscriptionPlan {
        SubscriptionPlan(id: id, name: name, provider: provider, monthlyFee: fee)
    }

    func testEditorProblemsNormalizationEncodeDecode() throws {
        let plans = [
            plan(" OpenCode Go ", " OPENCODE-GO ", 10, id: "p0"),
            plan("  ", "x", 10, id: "p1"),
            plan("P", "   ", 10, id: "p2"),
            plan("P", "open code", 10, id: "p3"),
            plan("P", "foo", 0, id: "p4"),
            plan("P", "bar", .nan, id: "p5"),
            plan("重复", "opencode-go", 5, id: "p6"),
        ]
        let issues = SubscriptionPlans.problems(in: plans)
        XCTAssertNil(issues[0])
        XCTAssertEqual(issues[1], .emptyName)
        XCTAssertEqual(issues[2], .emptyProvider)
        XCTAssertEqual(issues[3], .invalidProvider)
        XCTAssertEqual(issues[4], .invalidFee)
        XCTAssertEqual(issues[5], .invalidFee)
        XCTAssertEqual(issues[6], .duplicateProvider(0))

        let clean = SubscriptionPlans.normalized(plans)
        XCTAssertEqual(clean.count, 1)
        XCTAssertEqual(clean[0].id, "p0")
        XCTAssertEqual(clean[0].name, "OpenCode Go")
        XCTAssertEqual(clean[0].provider, "opencode-go")
        XCTAssertEqual(clean[0].monthlyFee, 10)
        XCTAssertTrue(SubscriptionPlans.problems(in: []).isEmpty)

        let data = try XCTUnwrap(SubscriptionPlans.encode(plans))
        XCTAssertEqual(SubscriptionPlans.decode(data), clean)
        XCTAssertEqual(SubscriptionPlans.decode(Data("not json".utf8)), [])
        XCTAssertEqual(SubscriptionPlans.decode(Data("[]".utf8)), [])
        XCTAssertEqual(SubscriptionPlans.suggestedName(for: "opencode-go"), "OpenCode Go")
        XCTAssertEqual(SubscriptionPlans.suggestedName(for: "my-provider"), "My Provider")
    }

    func testProviderFamiliesAndAccountingAcrossTools() throws {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 12))!
        let today = DayKey.key(for: now, calendar: cal)
        let yesterday = DayKey.key(for: cal.date(byAdding: .day, value: -1, to: now)!, calendar: cal)
        func b(_ day: String, _ tool: String, _ provider: String?, _ input: Int64) -> UsageBucket {
            UsageBucket(day: day, hour: 10, tool: tool, model: "model-a", project: "P",
                        counts: TokenCounts(input: input), requests: 1, provider: provider)
        }
        let buckets = [
            b(today, "OpenCode", "opencode-go", 1_000_000),
            b(today, "DSH", "opencode-go", 2_000_000),
            b(today, "DSH", "deepseek-official", 3_000_000),
            b(today, "Oh My Pi", "opencode-go", 4_000_000),
            b(today, "OpenMausBot", "opencode-go", 5_000_000),
            b(today, "Codex", nil, 6_000_000),
            b(yesterday, "DSH", "opencode-go", 1_000_000),
        ]
        let summaries = Aggregator.summarizeAll(buckets: buckets, ranges: [.today, .thisMonth],
                                                pricing: pricing, statuses: [], now: now, series: false)
        let day = try XCTUnwrap(summaries[.today])
        let month = try XCTUnwrap(summaries[.thisMonth])
        XCTAssertEqual(month.cost, 22.0, accuracy: 0.0001)
        let providers = try XCTUnwrap(month.providers)
        XCTAssertEqual(providers.map(\.provider), ["opencode-go", "deepseek-official"])
        XCTAssertEqual(providers[0].cost, 13.0, accuracy: 0.0001)
        XCTAssertEqual(providers[0].requests, 5)
        XCTAssertEqual(providers[0].tools.map(\.tool), ["OpenMausBot", "Oh My Pi", "DSH", "OpenCode"])
        XCTAssertEqual(providers[0].tools.map(\.cost), [5, 4, 3, 1])

        let plans = [plan(" OpenCode Go ", " OPENCODE-GO ", 10, id: "plan-1")]
        let report = SubscriptionAccounting.report(month: month, plans: plans,
                                                   subscribedTools: ["DSH"], toolFees: ["DSH": 5])
        XCTAssertEqual(report.plans.count, 1)
        let planUsage = try XCTUnwrap(report.plans.first)
        XCTAssertEqual(planUsage.id, "plan-1")
        XCTAssertEqual(planUsage.name, "OpenCode Go")
        XCTAssertEqual(planUsage.provider, "opencode-go")
        XCTAssertEqual(planUsage.equivalentCost, 13.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(planUsage.roi), 1.3, accuracy: 0.0001)
        XCTAssertEqual(planUsage.requests, 5)
        XCTAssertEqual(planUsage.tokens, 13_000_000)
        XCTAssertEqual(planUsage.byTool.map(\.tool), ["OpenMausBot", "Oh My Pi", "DSH", "OpenCode"])
        XCTAssertEqual(report.planCoveredCost(forTool: "DSH"), 3.0, accuracy: 0.0001)
        XCTAssertEqual(report.planNames(coveringTool: "DSH"), ["OpenCode Go"])
        XCTAssertEqual(report.planCoveredCost(forTool: "Codex"), 0)

        let toolUsage = try XCTUnwrap(report.tools.first)
        XCTAssertEqual(toolUsage.tool, "DSH")
        XCTAssertEqual(toolUsage.monthlyFee, 5)
        XCTAssertEqual(toolUsage.planCoveredCost, 3.0, accuracy: 0.0001)
        XCTAssertEqual(toolUsage.equivalentCost, 3.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(toolUsage.roi), 0.6, accuracy: 0.0001)
        XCTAssertEqual(report.totalMonthlyFee, 15)
        XCTAssertEqual(report.totalEquivalentCost, 16.0, accuracy: 0.0001)
        XCTAssertEqual(report.netSaving, 1.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(report.overallROI), 16.0 / 15.0, accuracy: 0.0001)

        // 预算/费用卡片口径：只扣除匹配 provider 的套餐费用，不把 DSH 的其他 API 费用一起扣掉
        let todayCoverage = SubscriptionAccounting.coverage(for: day, plans: plans, subscribedTools: ["DSH"])
        XCTAssertEqual(todayCoverage.totalCost, 21.0, accuracy: 0.0001)
        XCTAssertEqual(todayCoverage.planCoveredCost, 12.0, accuracy: 0.0001)
        XCTAssertEqual(todayCoverage.toolCoveredCost, 3.0, accuracy: 0.0001)
        XCTAssertEqual(todayCoverage.coveredCost, 15.0, accuracy: 0.0001)
        XCTAssertEqual(todayCoverage.paygCost, 6.0, accuracy: 0.0001)

        let monthCoverage = SubscriptionAccounting.coverage(for: month, plans: plans, subscribedTools: ["DSH"])
        XCTAssertEqual(monthCoverage.planCoveredCost, 13.0, accuracy: 0.0001)
        XCTAssertEqual(monthCoverage.toolCoveredCost, 3.0, accuracy: 0.0001)
        XCTAssertEqual(monthCoverage.paygCost, 6.0, accuracy: 0.0001)

        // 只有单工具订阅时保持旧口径
        let toolOnly = SubscriptionAccounting.report(month: month, plans: [], subscribedTools: ["Codex"], toolFees: ["Codex": 20])
        XCTAssertEqual(toolOnly.plans.count, 0)
        XCTAssertEqual(toolOnly.tools.first?.equivalentCost ?? -1, 6.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(toolOnly.overallROI), 0.3, accuracy: 0.0001)
        let toolOnlyCoverage = SubscriptionAccounting.coverage(for: day, plans: [], subscribedTools: ["Codex"])
        XCTAssertEqual(toolOnlyCoverage.planCoveredCost, 0)
        XCTAssertEqual(toolOnlyCoverage.coveredCost, 6.0, accuracy: 0.0001)
        XCTAssertEqual(toolOnlyCoverage.paygCost, 15.0, accuracy: 0.0001)

        // 无配置 / 套餐未命中任何 provider
        let none = SubscriptionAccounting.coverage(for: day, plans: [], subscribedTools: [])
        XCTAssertEqual(none.coveredCost, 0)
        XCTAssertEqual(none.paygCost, 21.0, accuracy: 0.0001)
        let empty = SubscriptionAccounting.report(month: month, plans: [], subscribedTools: [], toolFees: [:])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(empty.overallROI)
        let miss = SubscriptionAccounting.report(month: month, plans: [plan("Other", "other-provider", 10)],
                                                 subscribedTools: [], toolFees: [:])
        XCTAssertEqual(miss.plans.first?.equivalentCost, 0)
        XCTAssertEqual(miss.plans.first?.roi, 0)
        XCTAssertEqual(miss.totalMonthlyFee, 10)
        XCTAssertEqual(miss.netSaving, -10)
    }

    func testCoverageUsesRangeAndFilteredSummaryProviders() throws {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 12))!
        let today = DayKey.key(for: now, calendar: cal)
        let yesterday = DayKey.key(for: cal.date(byAdding: .day, value: -1, to: now)!, calendar: cal)
        let buckets = [
            UsageBucket(day: today, hour: 10, tool: "DSH", model: "model-a", project: "A",
                        counts: TokenCounts(input: 5_000_000), requests: 1, provider: "opencode-go"),
            UsageBucket(day: yesterday, hour: 10, tool: "DSH", model: "model-a", project: "A",
                        counts: TokenCounts(input: 2_000_000), requests: 1, provider: "opencode-go"),
        ]
        let summaries = Aggregator.summarizeAll(buckets: buckets, ranges: [.today, .thisMonth],
                                                pricing: pricing, statuses: [], now: now, series: false)
        let plans = [plan("OpenCode Go", "opencode-go", 10)]
        let todayCov = SubscriptionAccounting.coverage(for: try XCTUnwrap(summaries[.today]), plans: plans, subscribedTools: [])
        XCTAssertEqual(todayCov.totalCost, 5.0, accuracy: 0.0001)
        XCTAssertEqual(todayCov.coveredCost, 5.0, accuracy: 0.0001)
        XCTAssertEqual(todayCov.paygCost, 0)
        let monthCov = SubscriptionAccounting.coverage(for: try XCTUnwrap(summaries[.thisMonth]), plans: plans, subscribedTools: [])
        XCTAssertEqual(monthCov.totalCost, 7.0, accuracy: 0.0001)
        XCTAssertEqual(monthCov.coveredCost, 7.0, accuracy: 0.0001)
        // 筛选项目 B 后没有 provider 用量，不应扣订阅费用
        let bBuckets = [UsageBucket(day: today, hour: 10, tool: "Codex", model: "model-a", project: "B",
                                    counts: TokenCounts(input: 3_000_000), requests: 1)]
        let bOnly = Aggregator.summarizeAll(buckets: bBuckets, ranges: [.thisMonth], pricing: pricing,
                                            statuses: [], now: now, series: false)[.thisMonth]!
        XCTAssertNil(bOnly.providers)
        XCTAssertEqual(SubscriptionAccounting.coverage(for: bOnly, plans: plans, subscribedTools: []).coveredCost, 0)
    }

    func testLoadConfigurationFromUserDefaults() throws {
        let suite = "tokenmeter.subscription.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["Codex", "OpenCode"], forKey: "subscriptionTools")
        defaults.set(try JSONEncoder().encode(["Codex": 100.0, "OpenCode": 10.0]), forKey: "subscriptionFees")
        defaults.set(try XCTUnwrap(SubscriptionPlans.encode([
            plan("OpenCode Go", " OPENCODE-GO ", 10, id: "plan-1"),
        ])), forKey: "subscriptionPlans")

        let config = SubscriptionPlans.loadConfiguration(from: defaults)
        XCTAssertFalse(config.isEmpty)
        XCTAssertEqual(config.plans.count, 1)
        XCTAssertEqual(config.plans[0].name, "OpenCode Go")
        XCTAssertEqual(config.plans[0].provider, "opencode-go")
        XCTAssertEqual(config.plans[0].monthlyFee, 10)
        XCTAssertEqual(config.subscribedTools, ["Codex", "OpenCode"])
        XCTAssertEqual(config.toolFees["Codex"], 100)
        XCTAssertEqual(config.toolFees["OpenCode"], 10)
        XCTAssertTrue(SubscriptionPlans.loadConfiguration(from: UserDefaults(suiteName: "tokenmeter.empty.\(UUID().uuidString)")!).isEmpty)
    }
}
