import XCTest
@testable import TokenMeterCore

final class UsageInsightsTests: XCTestCase {
    func testProjectAndLongContextAreDistinctEvenWithDelimiterInName() {
        let builder = BucketBuilder(tool: "Codex")
        builder.project = "alpha|L"
        builder.add(day: "2026-11-01", model: "gpt-6", counts: TokenCounts(input: 10))
        builder.project = "alpha"
        builder.add(day: "2026-11-01", model: "gpt-6", counts: TokenCounts(input: 20), longContext: true)
        let merged = BucketBuilder(tool: "Codex")
        merged.merge(builder.buckets)
        XCTAssertEqual(merged.buckets.count, 2)
        XCTAssertEqual(UsageScope(project: "alpha").filter(merged.buckets).first?.counts.input, 20)
        XCTAssertEqual(UsageScope(project: "alpha|L").filter(merged.buckets).first?.counts.input, 10)
        let cache = ScanCache()
        XCTAssertEqual(cache.usageSignature(merged.buckets), cache.usageSignature(merged.buckets.reversed()))
    }

    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 11, minute: 15))!
    private let prices = PricingTable(prices: [
        .init(pattern: "model", input: 1, output: 5, cacheRead: 0.1, cacheWrite: 1.25),
        .init(pattern: "model-free", input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
        .init(pattern: "model-pro", input: 2, output: 8),
    ])
    private func bucket(_ input: Int64, tool: String = "Codex", project: String = "A",
                        model: String = "model", day: String = "2026-12-14", hour: Int = 9,
                        read: Int64 = 0, write: Int64 = 0, long: Bool = false) -> UsageBucket {
        UsageBucket(day: day, hour: hour, tool: tool, model: model, project: project,
                    counts: TokenCounts(input: input, cacheRead: read, cacheWrite: write), requests: 1, longContext: long)
    }

    func testFutureBucketsRemainDiagnosableUntilTheirDayArrives() throws {
        let list = [bucket(100), bucket(700, project: "tomorrow", day: "2026-12-15")]
        var cache = ScanCache()
        cache.put(.init(size: 10, mtime: 0, buckets: list), for: "one.jsonl")
        cache.sessionPaths = ["one.jsonl"]
        let all = Aggregator.summarizeAll(buckets: list, pricing: prices, statuses: [], now: now)
        for range in RangeKind.allCases {
            let expected: Int64 = range == .yesterday || range == .lastMonth ? 0 : 100
            XCTAssertEqual(all[range]?.counts.input, expected)
            XCTAssertEqual(all[range]?.habitGrid?.reduce(0, +), 100)
            let csv = UsageCSV.report(buckets: list, range: range, pricing: prices, includeCache: true, now: now)
            XCTAssertEqual(csv.total, expected)
            XCTAssertFalse(csv.csv.contains("tomorrow"))
            XCTAssertEqual(UsageInsights(buckets: list, pricing: prices, range: range, now: now).total.tokens, expected)
            let rank = SessionRanking(index: SessionIndex(cache: cache), buckets: list,
                                      pricing: prices, range: range, now: now)
            XCTAssertEqual(rank.totalTokens, expected)
            XCTAssertEqual(rank.attributedTokens, expected)
        }
        XCTAssertTrue(DataCheck.run(buckets: list, statuses: [], now: now).contains { $0.title.contains("未来日期") })
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        let nextDay = Aggregator.summarizeAll(buckets: list, pricing: prices, statuses: [], now: next)
        XCTAssertEqual(nextDay[.today]?.counts.input, 700)
        XCTAssertEqual(nextDay[.all]?.counts.input, 800)
    }

    func testDeltasCompareCompletedHoursAndExposeOffsets() throws {
        let list = [bucket(8_000_000), bucket(1_000_000, project: "B"), bucket(20_000_000, hour: 11),
                    bucket(2_000_000, project: "C", model: "model-pro"),
                    bucket(10_000_000, day: "2026-12-13"), bucket(500_000, project: "B", day: "2026-12-13"),
                    bucket(20_000_000, day: "2026-12-13", hour: 12)]
        let info = UsageInsights(buckets: list, pricing: prices, range: .today, now: now)
        let summary = Aggregator.summarize(buckets: list, range: .today, pricing: prices, statuses: [], now: now)
        let comparison = try XCTUnwrap(info.comparison)
        XCTAssertEqual(info.total.cost, summary.cost)
        XCTAssertEqual(info.total.cost, 33)
        XCTAssertEqual(comparison.current.cost, summary.comparableCost)
        XCTAssertEqual(comparison.previous.cost, summary.previousCost)
        XCTAssertEqual(comparison.delta, 2.5)
        XCTAssertEqual(info.projects.map(\.name), ["C", "A", "B"])
        XCTAssertEqual(info.projects.map(\.delta), [4, -2, 0.5])
        XCTAssertTrue(info.projects[0].isNew)
        for group in [info.models, info.tools, info.projects, info.combinations] {
            XCTAssertEqual(group.reduce(0) { $0 + $1.delta }, comparison.delta, accuracy: 1e-9)
        }
        let midnight = Calendar.current.startOfDay(for: now).addingTimeInterval(1000)
        XCTAssertNil(UsageInsights(buckets: list, pricing: prices, range: .today, now: midnight).comparison)
        XCTAssertNil(UsageInsights(buckets: list, pricing: prices, range: .all, now: now).comparison)
    }

    func testZeroMissingAndUnpricedModelsByRange() {
        let list = [bucket(100, model: "model-free"), bucket(200, model: "unlisted", read: 50),
                    bucket(100, project: "B", model: "other", day: "2026-12-01")]
        let info = UsageInsights(buckets: list, pricing: prices, range: .today, now: now)
        XCTAssertEqual(info.total.cost, 0)
        XCTAssertEqual(info.total.unpricedRequests, 1)
        XCTAssertEqual(info.unpricedModels, ["unlisted"])
        XCTAssertEqual(info.cache.unpricedTokens, 50)
        XCTAssertEqual(Aggregator.summarize(buckets: list, range: .today, pricing: prices, statuses: [], now: now).unpricedModels,
                       ["unlisted"])
        let filtered = UsageInsights(buckets: list, pricing: prices, range: .all, scope: UsageScope(project: "B"), now: now)
        XCTAssertEqual(filtered.total.tokens, 100)
        XCTAssertEqual(filtered.unpricedModels, ["other"])
    }

    func testSavingsIncludeWritePremiumTimeAndLongContext() {
        let list = [bucket(0, read: 1_000_000, write: 4_000_000)]
        let info = UsageInsights(buckets: list, pricing: prices, range: .all,
                                 scope: UsageScope(includeCache: false), now: now)
        XCTAssertEqual(info.total.tokens, 0)
        XCTAssertEqual(info.cache.readSaving, 0.9, accuracy: 1e-9)
        XCTAssertEqual(info.cache.writeSaving, -1, accuracy: 1e-9)
        XCTAssertEqual(info.cache.netSaving, -0.1, accuracy: 1e-9)
        let table = PricingTable(prices: PricingTable.builtin)
        let sample = [bucket(0, model: "auto-gpt-6-1-sol", read: 1_000_000, long: true),
                      bucket(0, model: "deepseek-v4.1-flash", day: "2026-12-12", read: 1_000_000)]
        let impact = UsageInsights(buckets: sample, pricing: table, range: .all, now: now)
        let baseline = sample.map { b -> UsageBucket in
            var result = b
            result.counts = TokenCounts(input: b.counts.cacheRead)
            return result
        }
        let alternative = Aggregator.summarize(buckets: baseline, range: .all, pricing: table, statuses: [], now: now)
        XCTAssertEqual(impact.cache.netSaving, alternative.cost - impact.total.cost, accuracy: 1e-9)
        XCTAssertEqual(impact.cacheByModel.first?.netSaving ?? 0, 3.8, accuracy: 1e-9)
    }

    func testSpecificRulesOverrideEarlierFamilyWithoutChangingUnrelatedOrdering() {
        let table = PricingTable(prices: [
            .init(pattern: "qwen", input: 0.4, output: 1),
            .init(pattern: "qwen-new", input: 9, output: 9),
            .init(pattern: "new-vendor", input: 99, output: 9)
        ])
        XCTAssertEqual(table.cost(for: .init(input: 100000), model: "QWEN-new"), 0.9, accuracy: 1e-9)
        XCTAssertEqual(table.price(for: "qwen-new-vendor")?.input, 9)
        XCTAssertEqual(table.price(for: "qwen-old")?.input, 0.4)
        for item in PricingTable.builtin {
            XCTAssertEqual(PricingTable(prices: PricingTable.builtin).price(for: item.pattern), item)
        }
    }

    func testSessionCoverageAndPrivacyNoDeletedFilesOrGuessedSessions() throws {
        var cache = ScanCache()
        let items: [(String, UsageBucket, String?)] = [
            ("/private/logs/a.jsonl", bucket(100), "secret-session"),
            ("/private/logs/b.jsonl", bucket(200), "secret-session"),
            ("/private/logs/c.jsonl", bucket(400, project: "B", model: "model-free"), "another-id"),
            ("/private/logs/dsh/one/session.v4.jsonl", bucket(1, tool: "DSH"), nil),
            ("/private/logs/dsh/two/session.v4.jsonl", bucket(2, tool: "DSH"), nil),
            ("/private/logs/trace.jsonl", bucket(5, tool: "WorkBuddy"), nil),
            ("/private/projects/A/w.jsonl", bucket(6, tool: "WorkBuddy"), nil),
            ("/private/store.sqlite", bucket(7, tool: "Hermes"), nil),
            ("/private/logs/removed.jsonl", bucket(99999), "removed"),
        ]
        for (path, b, id) in items {
            cache.put(.init(size: 100, mtime: 123, buckets: [b], threadID: id), for: path)
        }
        cache.sessionPaths = items.dropLast().map { $0.0 }
        let buckets = items.dropLast().map { $0.1 }
        let index = SessionIndex(cache: cache)
        let result = SessionRanking(index: index, buckets: buckets, pricing: prices, range: .all)
        XCTAssertEqual(result.sessionCount, 5)
        XCTAssertEqual(result.totalTokens, 721)
        XCTAssertEqual(result.attributedTokens, 709)
        XCTAssertEqual(result.unattributedTools, ["Hermes", "WorkBuddy"])
        XCTAssertEqual(result.sessions.first?.usage.tokens, 300)
        XCTAssertEqual(result.sessions.first?.usage.requests, 2)
        let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        XCTAssertFalse(json.contains("/private"))
        XCTAssertFalse(json.contains("secret-session"))
        let tokens = SessionRanking(index: index, buckets: buckets, pricing: prices, range: .all, byCost: false, limit: 1)
        XCTAssertEqual(tokens.sessions.count, 1)
        XCTAssertEqual(tokens.sessions.first?.usage.tokens, 400)
        XCTAssertEqual(tokens.attributedTokens, 709, "Coverage includes all identified sessions, not just the top N")
        let single = SessionRanking(index: index, buckets: buckets, pricing: prices, range: .all,
                                    scope: .init(tool: "Codex", project: "A"))
        XCTAssertEqual(single.sessions.first?.id, result.sessions.first?.id)
        XCTAssertEqual(single.attributedTokens, 300)
    }

    func testBurstBaselineWindowCorrectionsDayAndNoHistoricalBackfill() {
        var monitor = UsageBurstMonitor()
        func observe(_ value: Int64, at seconds: TimeInterval, previous: Int64 = 0) -> [UsageBurstMonitor.Alert] {
            let sample = [bucket(value, hour: 11), bucket(previous, hour: 10), bucket(10, tool: "DSH", hour: 11)]
            return monitor.observe(buckets: sample, now: now.addingTimeInterval(seconds), threshold: 500)
        }
        XCTAssertTrue(observe(10000, at: 0).isEmpty)
        XCTAssertTrue(observe(10200, at: 60, previous: 1_000_000).isEmpty)
        XCTAssertEqual(observe(10550, at: 300, previous: 1_000_000), [.init(tool: "Codex", tokens: 550)])
        XCTAssertTrue(observe(10550, at: 601).isEmpty)
        XCTAssertTrue(observe(50, at: 610).isEmpty)
        XCTAssertTrue(observe(301, at: 700).isEmpty)
        XCTAssertTrue(observe(900000, at: 1500).isEmpty)
        XCTAssertTrue(observe(930000, at: 1500 + 86_400).isEmpty)
    }

    func testBurstCrossesHourAndDoesNotMixTools() {
        let start = Calendar.current.date(bySettingHour: 11, minute: 58, second: 0, of: now)!
        var monitor = UsageBurstMonitor()
        let first = [bucket(900, hour: 11)]
        let second = [bucket(1000, hour: 11), bucket(200, hour: 12), bucket(240, tool: "DSH", hour: 12)]
        XCTAssertTrue(monitor.observe(buckets: first, now: start, threshold: 300).isEmpty)
        XCTAssertEqual(monitor.observe(buckets: second, now: start.addingTimeInterval(240), threshold: 300),
                       [.init(tool: "Codex", tokens: 300)])
    }

    func testContinuousWindowAcrossMidnight() {
        let start = Calendar.current.date(bySettingHour: 23, minute: 56, second: 0, of: now)!
        var monitor = UsageBurstMonitor()
        let one = [bucket(9000, hour: 23)]
        let two = [bucket(9400, hour: 23)]
        let three = two + [bucket(400, day: "2026-12-15", hour: 0)]
        XCTAssertTrue(monitor.observe(buckets: one, now: start, threshold: 700).isEmpty)
        XCTAssertTrue(monitor.observe(buckets: two, now: start.addingTimeInterval(180), threshold: 700).isEmpty)
        XCTAssertEqual(monitor.observe(buckets: three, now: start.addingTimeInterval(360), threshold: 700),
                       [.init(tool: "Codex", tokens: 800)])
    }

    func testPreviousUnpricedOrFreeIsNotANewProject() throws {
        for model in ["unlisted", "model-free"] {
            let list = [bucket(1_000_000, model: model, day: "2026-12-13"), bucket(1_000_000)]
            let summary = Aggregator.summarize(buckets: list, range: .today, pricing: prices, statuses: [], now: now)
            XCTAssertTrue(summary.unpricedModels.isEmpty)
            XCTAssertEqual(summary.comparisonMissingPrices, model == "unlisted")
            let info = UsageInsights(buckets: list, pricing: prices, range: .today, now: now)
            XCTAssertFalse(try XCTUnwrap(info.projects.first).isNew)
            XCTAssertTrue(try XCTUnwrap(info.models.first).isNew)
        }
    }

    func testDecember2026ModelPricesAndFallbackInfoNotice() {
        let table = PricingTable(prices: PricingTable.builtin)
        XCTAssertEqual(table.price(for: "minimax-m4")?.input, 0.8)
        XCTAssertEqual(table.price(for: "minimax-m4")?.output, 3.1)
        XCTAssertEqual(table.price(for: "qwen4-max")?.input, 1.5)
        XCTAssertEqual(table.price(for: "qwen4-max")?.output, 4.5)
        XCTAssertEqual(table.price(for: "gemini-4-argon")?.input, 4.0)
        XCTAssertEqual(table.price(for: "gemini-4-neon")?.input, 3.0)
        XCTAssertEqual(table.price(for: "gemini-4-hydrogen")?.input, 1.5)
        XCTAssertEqual(table.price(for: "gemini-4-hydrogen")?.output, 7.5)
        // 2026-12-18 新发布 Gemini Helium：官方标准价 1.5 / 7.5，隐式缓存读 0.075
        let helium = table.price(for: "gemini-helium")
        XCTAssertEqual(helium?.input, 1.5)
        XCTAssertEqual(helium?.output, 7.5)
        XCTAssertEqual(helium?.cacheRead, 0.075)
        XCTAssertEqual(helium?.cacheWrite, 1.5)
        XCTAssertEqual(table.price(for: "gemini-helium-high")?.input, 1.5, "带思考档位后缀也要命中 Helium")
        XCTAssertEqual(table.price(for: "gemini-4-helium")?.input, 1.5, "别名 gemini-4-helium 同样命中")
        XCTAssertEqual(table.price(for: "gemini-4-helium-xhigh")?.output, 7.5)
        XCTAssertEqual(table.price(for: "gemini-4-carbon")?.input, 4.0, "Carbon 自 12-01 起为 4/20")
        XCTAssertEqual(table.price(for: "gemini-4-carbon")?.output, 20.0)
        // 1M 输入 + 1M 输出 + 1M 缓存读 = 1.5 + 7.5 + 0.075
        let heliumCost = table.cost(for: TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000),
                                    model: "gemini-helium")
        XCTAssertEqual(heliumCost, 9.075, accuracy: 0.001)
        XCTAssertFalse(helium?.isFallbackEstimate ?? true, "Helium 是官方价而非家族估算")

        let smallFallback = bucket(500_000, model: "minimax-m99-unknown")
        XCTAssertTrue(DataCheck.pricingIssues(buckets: [smallFallback], pricing: table).isEmpty,
                      "低于 10M 用量的家族兜底模型不应刷屏提示")

        let heavyFallback = bucket(15_000_000, model: "minimax-m99-unknown")
        let issues = DataCheck.pricingIssues(buckets: [heavyFallback], pricing: table)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.level, .info)
        XCTAssertTrue(issues.first?.detail.contains("minimax-m99-unknown") == true)
    }

    func testPricingCatalogMergeAndFileSyncWithBuiltin() throws {
        let base = PricingTable(
            prices: [
                .init(pattern: "gpt-6.2-sol", input: 9.9, output: 10),
                .init(pattern: "custom-local-x", input: 1, output: 2),
            ],
            templateVersion: 12,
            customizedPatterns: ["gpt-6.2-sol"]
        )
        let catalog = PricingCatalog(
            schemaVersion: 1,
            catalogVersion: 14,
            updatedAt: "2026-12-17",
            prices: [
                .init(pattern: "gpt-6.2-sol", input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5),
                .init(pattern: "brand-new-model", input: 3, output: 12, cacheRead: 0.3, cacheWrite: 3.75),
                .init(pattern: "invalid-neg", input: -1, output: 1),
            ]
        )
        let merged = base.applyingCatalog(catalog)
        XCTAssertEqual(merged.added, 1)
        XCTAssertEqual(merged.updated, 0)
        XCTAssertEqual(merged.table.templateVersion, 14)
        XCTAssertEqual(merged.table.price(for: "gpt-6.2-sol")?.input, 9.9, "用户显式定制的内置型号不能被覆盖")
        XCTAssertEqual(merged.table.price(for: "brand-new-model")?.input, 3)
        XCTAssertEqual(merged.table.price(for: "custom-local-x")?.input, 1)
        XCTAssertNil(merged.table.price(for: "invalid-neg"))

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalogURL = repoRoot.appendingPathComponent("pricing-catalog.json")
        let data = try Data(contentsOf: catalogURL)
        let decoded = try JSONDecoder().decode(PricingCatalog.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.catalogVersion, PricingTable.builtinVersion)
        XCTAssertEqual(decoded.prices, PricingTable.builtin)
    }

    func testBurstMonitorCostThresholdAlongsideTokens() {
        var monitor = UsageBurstMonitor()
        // model-pro: $2/1M input
        let first = [bucket(1_000_000, model: "model-pro", hour: 11)]
        let second = [bucket(4_000_000, model: "model-pro", hour: 11)] // +3M tokens = +$6
        XCTAssertTrue(monitor.observe(buckets: first, pricing: prices, now: now,
                                      tokenThreshold: 10_000_000, costThreshold: 5.0).isEmpty)
        let alerts = monitor.observe(buckets: second, pricing: prices, now: now.addingTimeInterval(120),
                                     tokenThreshold: 10_000_000, costThreshold: 5.0)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.kind, .cost)
        XCTAssertEqual(alerts.first?.tokens, 3_000_000)
        XCTAssertEqual(alerts.first?.cost ?? 0, 6.0, accuracy: 1e-9)
    }

    func testSessionRankingOpenMausBotDaySpanAndLocalPaths() throws {
        var cache = ScanCache()
        let p = "/private/openmausbot/2026-12.jsonl"
        let b1 = bucket(1_000_000, tool: "OpenMausBot", project: "BotAlpha", day: "2026-12-10")
        let b2 = bucket(2_000_000, tool: "OpenMausBot", project: "BotAlpha", day: "2026-12-14")
        let b3 = bucket(500_000, tool: "OpenMausBot", project: "BotBeta", day: "2026-12-12")
        cache.put(.init(size: 100, mtime: 10, buckets: [b1, b2, b3]), for: p)
        cache.sessionPaths = [p]
        let index = SessionIndex(cache: cache)
        let ranking = SessionRanking(index: index, buckets: [b1, b2, b3], pricing: prices, range: .all, now: now)
        XCTAssertEqual(ranking.sessionCount, 2)
        XCTAssertTrue(ranking.unattributedTools.isEmpty)
        let top = try XCTUnwrap(ranking.sessions.first)
        XCTAssertEqual(top.projects, ["BotAlpha"])
        XCTAssertEqual(top.firstDay, "2026-12-10")
        XCTAssertEqual(top.lastDay, "2026-12-14")
        XCTAssertEqual(index.localPaths(forShortID: top.id, tool: "OpenMausBot"), [p])
        let json = String(decoding: try JSONEncoder().encode(ranking), as: UTF8.self)
        XCTAssertFalse(json.contains("/private"))
    }
}
