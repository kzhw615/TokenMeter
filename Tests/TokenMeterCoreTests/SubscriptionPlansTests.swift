import XCTest
@testable import TokenMeterCore

final class SubscriptionPlansTests: XCTestCase {
    private let pricing = PricingTable(prices: [
        ModelPrice(pattern: "model-a", input: 1, output: 2, cacheRead: 0.1, cacheWrite: 0.2, note: "test"),
    ])

    private func plan(_ name: String, _ provider: String, _ fee: Double,
                      id: String = UUID().uuidString, cycle: Int = 1,
                      hour: Int = 0, minute: Int = 0) -> SubscriptionPlan {
        SubscriptionPlan(id: id, name: name, provider: provider, monthlyFee: fee,
                         cycleStartDay: cycle, resetHour: hour, resetMinute: minute)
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
        var badCycle = plan("BadCycle", "cycle-provider", 10, id: "p7")
        badCycle.cycleStartDay = 32
        var badTime = plan("BadTime", "time-provider", 10, id: "p8")
        badTime.resetHour = 24
        let allPlans = plans + [badCycle, badTime]
        let issues = SubscriptionPlans.problems(in: allPlans)
        XCTAssertNil(issues[0])
        XCTAssertEqual(issues[1], .emptyName)
        XCTAssertEqual(issues[2], .emptyProvider)
        XCTAssertEqual(issues[3], .invalidProvider)
        XCTAssertEqual(issues[4], .invalidFee)
        XCTAssertEqual(issues[5], .invalidFee)
        XCTAssertEqual(issues[6], .duplicateProvider(0))
        XCTAssertEqual(issues[7], .invalidCycleDay)
        XCTAssertEqual(issues[8], .invalidResetTime)

        let clean = SubscriptionPlans.normalized(plans)
        XCTAssertEqual(clean.count, 1)
        XCTAssertEqual(clean[0].id, "p0")
        XCTAssertEqual(clean[0].name, "OpenCode Go")
        XCTAssertEqual(clean[0].provider, "opencode-go")
        XCTAssertEqual(clean[0].monthlyFee, 10)
        XCTAssertEqual(clean[0].cycleStartDay, 1)
        XCTAssertTrue(SubscriptionPlans.problems(in: []).isEmpty)

        let data = try XCTUnwrap(SubscriptionPlans.encode(plans))
        XCTAssertEqual(SubscriptionPlans.decode(data), clean)
        XCTAssertEqual(SubscriptionPlans.decode(Data("not json".utf8)), [])
        XCTAssertEqual(SubscriptionPlans.decode(Data("[]".utf8)), [])
        XCTAssertEqual(SubscriptionPlans.suggestedName(for: "opencode-go"), "OpenCode Go")
        XCTAssertEqual(SubscriptionPlans.suggestedName(for: "my-provider"), "My Provider")

        // 0.22.39 保存的套餐没有 cycleStartDay，解码时自动迁移为 1 日（自然月）
        let legacy = Data(#"[{"id":"old","name":"Old","provider":"opencode-go","monthlyFee":10}]"#.utf8)
        XCTAssertEqual(SubscriptionPlans.decode(legacy).first?.cycleStartDay, 1)
        XCTAssertEqual(SubscriptionPlans.decode(legacy).first?.resetHour, 0)
        XCTAssertEqual(SubscriptionPlans.decode(legacy).first?.resetMinute, 0)
        let timed = [plan("Timed", "opencode-go", 10, id: "t1", cycle: 15, hour: 10, minute: 30)]
        let timedRound = SubscriptionPlans.decode(try XCTUnwrap(SubscriptionPlans.encode(timed)))
        XCTAssertEqual(timedRound.first?.cycleStartDay, 15)
        XCTAssertEqual(timedRound.first?.resetHour, 10)
        XCTAssertEqual(timedRound.first?.resetMinute, 30)
        XCTAssertEqual(timedRound.first?.resetAnchor, SubscriptionResetAnchor(day: 15, hour: 10, minute: 30))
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
        let report = SubscriptionAccounting.report(buckets: buckets, pricing: pricing, plans: plans,
                                                   subscribedTools: ["DSH"], toolFees: ["DSH": 5], now: now)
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
        XCTAssertEqual(planUsage.cycleStartDay, 1)
        XCTAssertEqual(planUsage.cycle.startDay, "2027-01-01")
        XCTAssertEqual(planUsage.cycle.endDay, "2027-01-31")
        XCTAssertEqual(planUsage.cycle.resetDay, "2027-02-01")
        XCTAssertEqual(planUsage.cycle.resetHour, 0)
        XCTAssertEqual(planUsage.cycle.rangeLabel, "01/01–01/31")
        XCTAssertEqual(report.planCoveredCost(forTool: "DSH"), 3.0, accuracy: 0.0001)
        XCTAssertEqual(report.planNames(coveringTool: "DSH"), ["OpenCode Go"])
        XCTAssertEqual(report.planCoveredCost(forTool: "Codex"), 0)

        let toolUsage = try XCTUnwrap(report.tools.first)
        XCTAssertEqual(toolUsage.tool, "DSH")
        XCTAssertEqual(toolUsage.cycleStartDay, 1)
        XCTAssertEqual(toolUsage.cycle.endDay, "2027-01-31")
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
        let toolOnly = SubscriptionAccounting.report(buckets: buckets, pricing: pricing, plans: [],
                                                     subscribedTools: ["Codex"], toolFees: ["Codex": 20], now: now)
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
        let empty = SubscriptionAccounting.report(buckets: buckets, pricing: pricing, plans: [],
                                                  subscribedTools: [], toolFees: [:], now: now)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(empty.overallROI)
        let miss = SubscriptionAccounting.report(buckets: buckets, pricing: pricing,
                                                 plans: [plan("Other", "other-provider", 10)],
                                                 subscribedTools: [], toolFees: [:], now: now)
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
        defaults.set(try JSONEncoder().encode([
            "Codex": SubscriptionResetAnchor(day: 15, hour: 9, minute: 30),
            "OpenCode": SubscriptionResetAnchor(day: 1, hour: 0, minute: 0),
        ]), forKey: "subscriptionResetTimes")
        defaults.set(try XCTUnwrap(SubscriptionPlans.encode([
            plan("OpenCode Go", " OPENCODE-GO ", 10, id: "plan-1", cycle: 15, hour: 10, minute: 30),
        ])), forKey: "subscriptionPlans")

        let config = SubscriptionPlans.loadConfiguration(from: defaults)
        XCTAssertFalse(config.isEmpty)
        XCTAssertEqual(config.plans.count, 1)
        XCTAssertEqual(config.plans[0].name, "OpenCode Go")
        XCTAssertEqual(config.plans[0].provider, "opencode-go")
        XCTAssertEqual(config.plans[0].monthlyFee, 10)
        XCTAssertEqual(config.plans[0].cycleStartDay, 15)
        XCTAssertEqual(config.plans[0].resetHour, 10)
        XCTAssertEqual(config.plans[0].resetMinute, 30)
        XCTAssertEqual(config.subscribedTools, ["Codex", "OpenCode"])
        XCTAssertEqual(config.toolFees["Codex"], 100)
        XCTAssertEqual(config.toolFees["OpenCode"], 10)
        XCTAssertEqual(config.toolResetAnchors["Codex"], SubscriptionResetAnchor(day: 15, hour: 9, minute: 30))
        XCTAssertEqual(config.toolResetAnchors["OpenCode"], .naturalMonth)
        XCTAssertTrue(SubscriptionPlans.loadConfiguration(from: UserDefaults(suiteName: "tokenmeter.empty.\(UUID().uuidString)")!).isEmpty)

        // 0.22.42 只存日期的订阅周期配置自动迁移为 00:00 重置
        let legacySuite = "tokenmeter.subscription.legacy.\(UUID().uuidString)"
        let legacyDefaults = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(try JSONEncoder().encode(["Codex": 15]), forKey: "subscriptionCycleStartDays")
        let migrated = SubscriptionPlans.loadConfiguration(from: legacyDefaults)
        XCTAssertEqual(migrated.toolResetAnchors["Codex"], SubscriptionResetAnchor(day: 15, hour: 0, minute: 0))
    }

    func testBillingCycleRangesIncludingMidMonthAndShortMonths() {
        let cal = Calendar.current
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
        }
        // 每月 15 日为起始日：2 日仍在上一周期（12/15–01/14），15 日进入新周期
        let before = SubscriptionAccounting.currentCycle(anchorDay: 15, now: day(2027, 1, 2), calendar: cal)
        XCTAssertEqual(before.anchorDay, 15)
        XCTAssertEqual(before.startDay, "2026-12-15")
        XCTAssertEqual(before.endDay, "2027-01-14")
        XCTAssertEqual(before.rangeLabel, "2026/12/15–2027/01/14")
        let onAnchor = SubscriptionAccounting.currentCycle(anchorDay: 15, now: day(2027, 1, 15), calendar: cal)
        XCTAssertEqual(onAnchor.startDay, "2027-01-15")
        XCTAssertEqual(onAnchor.endDay, "2027-02-14")
        XCTAssertEqual(onAnchor.rangeLabel, "01/15–02/14")
        // 31 日在 2 月取月末：2/10 属于 1/31–2/27，2/28 开始新周期（2/28–3/30）
        let feb10 = SubscriptionAccounting.currentCycle(anchorDay: 31, now: day(2027, 2, 10), calendar: cal)
        XCTAssertEqual(feb10.startDay, "2027-01-31")
        XCTAssertEqual(feb10.endDay, "2027-02-27")
        let feb28 = SubscriptionAccounting.currentCycle(anchorDay: 31, now: day(2027, 2, 28), calendar: cal)
        XCTAssertEqual(feb28.startDay, "2027-02-28")
        XCTAssertEqual(feb28.endDay, "2027-03-30")
        // 1 日等价自然月；入参越界按 1...31 夹取
        let natural = SubscriptionAccounting.currentCycle(anchorDay: 1, now: day(2027, 1, 2), calendar: cal)
        XCTAssertEqual(natural.startDay, "2027-01-01")
        XCTAssertEqual(natural.endDay, "2027-01-31")
        XCTAssertEqual(SubscriptionAccounting.currentCycle(anchorDay: 0, now: day(2027, 1, 2), calendar: cal).anchorDay, 1)
        XCTAssertEqual(SubscriptionAccounting.currentCycle(anchorDay: 99, now: day(2027, 1, 2), calendar: cal).anchorDay, 31)
    }

    func testCustomCycleAccountingAcrossPlansAndToolsWithOverlap() throws {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2027, month: 2, day: 20, hour: 12))!
        func b(_ day: String, _ tool: String, _ provider: String?, _ input: Int64) -> UsageBucket {
            UsageBucket(day: day, hour: 10, tool: tool, model: "model-a", project: "P",
                        counts: TokenCounts(input: input), requests: 1, provider: provider)
        }
        let buckets = [
            b("2027-01-10", "DSH", "opencode-go", 10_000_000),      // 不在任何当前周期
            b("2027-02-05", "DSH", "opencode-go", 2_000_000),       // 工具周期内，套餐周期外
            b("2027-02-10", "DSH", "opencode-go", 3_000_000),       // 工具周期内，套餐周期外
            b("2027-02-16", "DSH", "opencode-go", 4_000_000),       // 两者都覆盖
            b("2027-02-18", "Oh My Pi", "opencode-go", 5_000_000),  // 套餐周期内（非 DSH）
            b("2027-02-19", "DSH", "deepseek-official", 6_000_000), // 工具周期内，非套餐
        ]
        let plan = plan("OpenCode Go", "opencode-go", 10, id: "plan-1", cycle: 15)
        let report = SubscriptionAccounting.report(
            buckets: buckets, pricing: pricing, plans: [plan],
            subscribedTools: ["DSH"], toolFees: ["DSH": 5],
            toolResetAnchors: ["DSH": SubscriptionResetAnchor(day: 1)], now: now, calendar: cal)

        let p = try XCTUnwrap(report.plans.first)
        XCTAssertEqual(p.cycle.startDay, "2027-02-15")
        XCTAssertEqual(p.cycle.endDay, "2027-03-14")
        XCTAssertEqual(p.equivalentCost, 9.0, accuracy: 0.0001, "02/16 $4 + 02/18 $5；02/05、02/10、02/19 不在套餐周期")
        XCTAssertEqual(try XCTUnwrap(p.roi), 0.9, accuracy: 0.0001)
        XCTAssertEqual(p.byTool.map(\.tool), ["Oh My Pi", "DSH"])
        XCTAssertEqual(p.byTool.map(\.equivalentCost), [5.0, 4.0])

        let t = try XCTUnwrap(report.tools.first)
        XCTAssertEqual(t.tool, "DSH")
        XCTAssertEqual(t.cycle.startDay, "2027-02-01")
        XCTAssertEqual(t.cycle.endDay, "2027-02-28")
        XCTAssertEqual(t.equivalentCost, 11.0, accuracy: 0.0001, "02/05 $2 + 02/10 $3 + 02/19 $6；02/16 被套餐覆盖、01 月不在工具周期")
        XCTAssertEqual(t.planCoveredCost, 4.0, accuracy: 0.0001)
        XCTAssertEqual(t.requests, 3)
        XCTAssertEqual(t.tokens, 11_000_000)
        XCTAssertEqual(try XCTUnwrap(t.roi), 2.2, accuracy: 0.0001)
        XCTAssertEqual(report.totalMonthlyFee, 15)
        XCTAssertEqual(report.totalEquivalentCost, 20.0, accuracy: 0.0001)
        XCTAssertEqual(report.netSaving, 5.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(report.overallROI), 20.0 / 15.0, accuracy: 0.0001)

        // 费用卡/预算的 coverage 仍按所选自然月 summary，不跟随扣费周期
        let month = try XCTUnwrap(Aggregator.summarizeAll(
            buckets: buckets, ranges: [.thisMonth], pricing: pricing, statuses: [], now: now, series: false)[.thisMonth])
        let cov = SubscriptionAccounting.coverage(for: month, plans: [plan], subscribedTools: ["DSH"])
        XCTAssertEqual(cov.totalCost, 20.0, accuracy: 0.0001)
        XCTAssertEqual(cov.planCoveredCost, 14.0, accuracy: 0.0001)
        XCTAssertEqual(cov.toolCoveredCost, 6.0, accuracy: 0.0001)
        XCTAssertEqual(cov.paygCost, 0)
    }

    func testResetTimeBoundariesAndHourBucketAssignment() throws {
        let cal = Calendar.current
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        // 每月 15 日 10:00 重置：15 日 09:00 仍在上一周期，10:00 整进入新周期
        let before = SubscriptionAccounting.currentCycle(
            anchor: SubscriptionResetAnchor(day: 15, hour: 10, minute: 0), now: at(2027, 1, 15, 9, 0), calendar: cal)
        XCTAssertEqual(before.startDay, "2026-12-15")
        XCTAssertEqual(before.endDay, "2027-01-15")
        XCTAssertEqual(before.resetDay, "2027-01-15")
        XCTAssertEqual(before.resetHour, 10)
        XCTAssertEqual(before.startAt, at(2026, 12, 15, 10, 0))
        XCTAssertEqual(before.endAt, at(2027, 1, 15, 10, 0))
        XCTAssertEqual(before.rangeLabel, "2026/12/15 10:00–2027/01/15 10:00")
        let exact = SubscriptionAccounting.currentCycle(
            anchor: SubscriptionResetAnchor(day: 15, hour: 10, minute: 0), now: at(2027, 1, 15, 10, 0), calendar: cal)
        XCTAssertEqual(exact.startAt, at(2027, 1, 15, 10, 0))
        XCTAssertEqual(exact.endAt, at(2027, 2, 15, 10, 0))
        XCTAssertEqual(exact.rangeLabel, "01/15 10:00–02/15 10:00")
        XCTAssertEqual(exact.endDay, "2027-02-15")

        // 短月 31 日 08:15 重置：2 月取 28 日（非闰年），时间保留
        let shortMonth = SubscriptionAccounting.currentCycle(
            anchor: SubscriptionResetAnchor(day: 31, hour: 8, minute: 15), now: at(2027, 2, 10, 12), calendar: cal)
        XCTAssertEqual(shortMonth.startDay, "2027-01-31")
        XCTAssertEqual(shortMonth.resetDay, "2027-02-28")
        XCTAssertEqual(shortMonth.rangeLabel, "01/31 08:15–02/28 08:15")
        let nextMonth = SubscriptionAccounting.currentCycle(
            anchor: SubscriptionResetAnchor(day: 31, hour: 8, minute: 15), now: at(2027, 2, 28, 8, 15), calendar: cal)
        XCTAssertEqual(nextMonth.startDay, "2027-02-28")
        XCTAssertEqual(nextMonth.endAt, at(2027, 3, 31, 8, 15))
        XCTAssertEqual(nextMonth.rangeLabel, "02/28 08:15–03/31 08:15")

        // 用量按小时桶归属 [startAt, endAt)：10:00 重置时 15 日 09 点属于旧周期、10 点属于新周期
        func b(_ day: String, _ hour: Int, _ input: Int64) -> UsageBucket {
            UsageBucket(day: day, hour: hour, tool: "DSH", model: "model-a", project: "P",
                        counts: TokenCounts(input: input), requests: 1, provider: "opencode-go")
        }
        let buckets = [
            b("2027-01-15", 9, 2_000_000),   // $2：旧周期
            b("2027-01-15", 10, 3_000_000),  // $3：新周期
            b("2027-01-15", 23, 4_000_000),  // $4：新周期
        ]
        let plan15 = plan("OpenCode Go", "opencode-go", 10, id: "p-time", cycle: 15, hour: 10, minute: 0)
        let newCycleReport = SubscriptionAccounting.report(
            buckets: buckets, pricing: pricing, plans: [plan15], subscribedTools: [], toolFees: [:],
            now: at(2027, 1, 16, 12), calendar: cal)
        XCTAssertEqual(newCycleReport.plans.first?.equivalentCost ?? -1, 7.0, accuracy: 0.0001)
        let oldCycleReport = SubscriptionAccounting.report(
            buckets: buckets, pricing: pricing, plans: [plan15], subscribedTools: [], toolFees: [:],
            now: at(2027, 1, 15, 9, 59), calendar: cal)
        XCTAssertEqual(oldCycleReport.plans.first?.equivalentCost ?? -1, 2.0, accuracy: 0.0001)

        // 非整点（10:30）重置：所在 10 点小时桶按起点归属上一周期；新周期从 11 点桶开始
        let minutePlan = plan("OpenCode Go", "opencode-go", 10, id: "p-min", cycle: 15, hour: 10, minute: 30)
        let beforeMinute = SubscriptionAccounting.report(
            buckets: buckets, pricing: pricing, plans: [minutePlan], subscribedTools: [], toolFees: [:],
            now: at(2027, 1, 15, 10, 15), calendar: cal)
        XCTAssertEqual(beforeMinute.plans.first?.cycle.rangeLabel, "2026/12/15 10:30–2027/01/15 10:30")
        XCTAssertEqual(beforeMinute.plans.first?.equivalentCost ?? -1, 5.0, accuracy: 0.0001, "09 点 $2 + 10 点桶 $3（10:00 起点早于 10:30 结束）")
        let afterMinute = SubscriptionAccounting.report(
            buckets: buckets, pricing: pricing, plans: [minutePlan], subscribedTools: [], toolFees: [:],
            now: at(2027, 1, 15, 10, 31), calendar: cal)
        XCTAssertEqual(afterMinute.plans.first?.equivalentCost ?? -1, 4.0, accuracy: 0.0001, "新周期从 11 点桶开始，10 点桶已归上一周期")
    }
}
