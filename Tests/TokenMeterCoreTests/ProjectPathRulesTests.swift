import XCTest
@testable import TokenMeterCore

/// 项目路径归类规则（project-rules.json）与规则归类标记
final class ProjectPathRulesTests: XCTestCase {
    private let ledgerRules = [
        ProjectPathRule(prefix: "/private/tmp/ledger-", project: "记账"),
        ProjectPathRule(prefix: "/tmp/ledger-", project: "记账"),
    ]

    func testPrefixRuleResolvesTempWorkspacesToProject() {
        let r = ProjectName.resolve("/private/tmp/ledger-next.8fndCav7/import", rules: ledgerRules)
        XCTAssertEqual(r.name, "记账")
        XCTAssertTrue(r.viaRule)
        XCTAssertNil(r.unassigned)
        XCTAssertEqual(ProjectName.resolve("/private/tmp/ledger-acceptance-YPQaxi/ui", rules: ledgerRules).name, "记账")
        XCTAssertEqual(ProjectName.resolve("/tmp/ledger-next.x/api", rules: ledgerRules).name, "记账")

        // 无规则时保持临时目录分类
        let e = ProjectName.resolve("/private/tmp/ledger-next.8fndCav7/import", rules: [])
        XCTAssertEqual(e.name, "-")
        XCTAssertEqual(e.unassigned, .ephemeral)
        XCTAssertFalse(e.viaRule)
        // 其它临时目录 / 普通项目不受影响
        XCTAssertEqual(ProjectName.resolve("/private/tmp/other/x", rules: ledgerRules).unassigned, .ephemeral)
        let p = ProjectName.resolve("/Users/x/Documents/proj", rules: ledgerRules)
        XCTAssertEqual(p.name, "proj")
        XCTAssertFalse(p.viaRule)
    }

    func testLongestPrefixWins() {
        let rules = [
            ProjectPathRule(prefix: "/private/tmp/ledger-", project: "记账"),
            ProjectPathRule(prefix: "/private/tmp/ledger-next.", project: "记账-next"),
        ]
        XCTAssertEqual(ProjectName.resolve("/private/tmp/ledger-next.abc/x", rules: rules).name, "记账-next")
        XCTAssertEqual(ProjectName.resolve("/private/tmp/ledger-acceptance-abc/x", rules: rules).name, "记账")
    }

    func testParseAndValidateRules() {
        let data = Data(#"{"version":1,"rules":[{"prefix":"/private/tmp/ledger-","project":"记账"},{"prefix":"relative/x","project":"bad"},{"prefix":"/tmp/x","project":"-"},{"prefix":"/tmp/ok","project":"Good"},{"prefix":"/tmp/ok","project":"Good"}]}"#.utf8)
        let parsed = ProjectPathRules.parse(data)
        XCTAssertEqual(parsed.map(\.prefix), ["/private/tmp/ledger-", "/tmp/ok"])
        XCTAssertEqual(parsed.map(\.project), ["记账", "Good"])
        // 直接数组格式
        let arr = Data(#"[{"prefix":"/a/b","project":"P"}]"#.utf8)
        XCTAssertEqual(ProjectPathRules.parse(arr), [ProjectPathRule(prefix: "/a/b", project: "P")])
        XCTAssertEqual(ProjectPathRules.parse(Data("not json".utf8)), [])
    }

    func testBucketBuilderAndSummaryMarkRuleProjects() {
        let bb = BucketBuilder(tool: "DSH")
        bb.setProject(ProjectName.Resolution(name: "记账", viaRule: true))
        bb.add(day: "2026-12-30", model: "m", counts: TokenCounts(input: 100))
        XCTAssertEqual(bb.buckets.first?.project, "记账")
        XCTAssertEqual(bb.buckets.first?.projectFromRule, true)

        let direct = UsageBucket(day: "2026-12-30", hour: 0, tool: "Codex", model: "m2", project: "记账",
                                 counts: TokenCounts(input: 50), requests: 1)
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23))!
        let s = Aggregator.summarize(buckets: bb.buckets + [direct], range: .all,
                                     pricing: PricingTable(prices: []), statuses: [], now: now)
        XCTAssertEqual(s.ruleProjects, ["记账"])
        XCTAssertEqual(s.projects.first(where: { $0.project == "记账" })?.counts.input, 150)
        XCTAssertNil(s.inferredProjects)
        let data = try! JSONEncoder().encode(s)
        let back = try! JSONDecoder().decode(Summary.self, from: data)
        XCTAssertEqual(back.ruleProjects, ["记账"])
    }

    func testBucketCodableBackwardCompatAndRuleFlag() throws {
        // 旧 JSON 没有 projectFromRule → false
        let old = #"{"day":"2026-12-30","hour":0,"tool":"DSH","model":"m","project":"P","counts":{"input":1,"output":0,"cacheRead":0,"cacheWrite":0},"requests":1,"longContext":false}"#
        let b = try JSONDecoder().decode(UsageBucket.self, from: Data(old.utf8))
        XCTAssertFalse(b.projectFromRule)
        let nb = UsageBucket(day: "2026-12-30", tool: "DSH", model: "m", project: "记账",
                             counts: TokenCounts(input: 1), requests: 1, projectFromRule: true)
        let rt = try JSONDecoder().decode(UsageBucket.self, from: JSONEncoder().encode(nb))
        XCTAssertTrue(rt.projectFromRule)
        XCTAssertEqual(rt.project, "记账")
    }

    func testDroppingRuleAffectedCacheEntries() {
        var cache = ScanCache()
        let ruleBucket = UsageBucket(day: "2026-12-30", tool: "DSH", model: "m", project: "记账",
                                     counts: TokenCounts(input: 1), requests: 1, projectFromRule: true)
        let eph = UsageBucket(day: "2026-12-30", tool: "DSH", model: "m", project: "-",
                              counts: TokenCounts(input: 1), requests: 1, unassigned: .ephemeral)
        let normal = UsageBucket(day: "2026-12-30", tool: "DSH", model: "m", project: "GEO",
                                 counts: TokenCounts(input: 1), requests: 1)
        cache.put(.init(size: 1, mtime: 1, buckets: [ruleBucket]), for: "/a")
        cache.put(.init(size: 1, mtime: 1, buckets: [eph]), for: "/b")
        cache.put(.init(size: 1, mtime: 1, buckets: [normal]), for: "/c")
        cache.dropEntriesAffectedByProjectRules()
        XCTAssertNil(cache.entries["/a"])
        XCTAssertNil(cache.entries["/b"])
        XCTAssertNotNil(cache.entries["/c"])
    }
}
