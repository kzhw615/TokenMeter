import XCTest
@testable import TokenMeterCore

final class ProviderAttributionTests: XCTestCase {
    private var tmp = ""
    private let fm = FileManager.default

    override func setUp() {
        super.setUp()
        tmp = NSTemporaryDirectory() + "tm-provider-" + UUID().uuidString
        try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(atPath: tmp)
        super.tearDown()
    }

    func testProviderExtractionRules() {
        XCTAssertEqual(UsageProvider.normalize(" OpenCode-Go "), "opencode-go")
        XCTAssertNil(UsageProvider.normalize("   "))
        XCTAssertEqual(UsageProvider.fromModel("opencode-go/deepseek-v4.1-flash"), "opencode-go")
        XCTAssertEqual(UsageProvider.fromModel("cjj-jksb/qwenwork/qwen3.8-max"), "cjj-jksb")
        XCTAssertNil(UsageProvider.fromModel("auto/qwen4-max[1m]"))
        XCTAssertNil(UsageProvider.fromModel("gpt-6.2-sol"))
        XCTAssertNil(UsageProvider.fromModel("chatgpt-http::gpt-6.1-sol"))
        XCTAssertEqual(UsageProvider.preferModel("opencode-go/deepseek-v4.1-flash", fallback: "magpie"), "opencode-go")
        XCTAssertEqual(UsageProvider.preferModel("deepseek-flash", fallback: "deepseek-official"), "deepseek-official")
        XCTAssertNil(UsageProvider.preferModel("deepseek-flash", fallback: nil))
        XCTAssertEqual(UsageProvider.preferExplicit("opencode-go", model: "deepseek-v4.1-flash"), "opencode-go")
        XCTAssertEqual(UsageProvider.preferExplicit(nil, model: "opencode-go/deepseek-v4.1-flash"), "opencode-go")
    }

    func testUsageBucketProviderCodableAndBucketBuilderGrouping() throws {
        let old = #"{"day":"2026-12-30","hour":0,"tool":"DSH","model":"m","project":"P","counts":{"input":1,"output":0,"cacheRead":0,"cacheWrite":0},"requests":1,"longContext":false}"#
        let decodedOld = try JSONDecoder().decode(UsageBucket.self, from: Data(old.utf8))
        XCTAssertNil(decodedOld.provider)
        let tagged = UsageBucket(day: "2026-12-30", tool: "DSH", model: "m", counts: TokenCounts(input: 1),
                                 requests: 1, provider: "opencode-go")
        let round = try JSONDecoder().decode(UsageBucket.self, from: JSONEncoder().encode(tagged))
        XCTAssertEqual(round.provider, "opencode-go")
        XCTAssertEqual(round, tagged)

        let builder = BucketBuilder(tool: "DSH")
        builder.setProject(name: "P")
        builder.add(day: "2027-01-02", hour: 9, model: "deepseek-v4.1-flash", counts: TokenCounts(input: 100))
        builder.add(day: "2027-01-02", hour: 9, model: "deepseek-v4.1-flash", counts: TokenCounts(input: 200), provider: "opencode-go")
        builder.add(day: "2027-01-02", hour: 9, model: "deepseek-v4.1-flash", counts: TokenCounts(input: 300), provider: " Opencode-GO ")
        let buckets = builder.buckets
        XCTAssertEqual(buckets.count, 2)
        let untagged = try XCTUnwrap(buckets.first { $0.provider == nil })
        XCTAssertEqual(untagged.requests, 1)
        XCTAssertEqual(untagged.counts.input, 100)
        let taggedBucket = try XCTUnwrap(buckets.first { $0.provider == "opencode-go" })
        XCTAssertEqual(taggedBucket.requests, 2)
        XCTAssertEqual(taggedBucket.counts.input, 500)
    }

    func testDshProviderPrefersModelNamespaceOverRoutingProvider() throws {
        let url = URL(fileURLWithPath: tmp).appendingPathComponent("session.v4.jsonl")
        let lines = [
            #"{"type":"session","cwd":"/Users/x/Projects/demo"}"#,
            #"{"type":"model/selection","time":1794156000000,"data":{"model":"opencode-go/deepseek-v4.1-flash","provider":"magpie"}}"#,
            #"{"type":"assistant/message","time":1794156046001,"data":{"turn":1,"step":1,"usage":{"inputTokens":100,"outputTokens":10,"cacheReadTokens":20,"cacheWriteTokens":0},"stream":[{"type":"chunk","chunk":{"type":"finish","replayState":{"response":{"model":"opencode-go/deepseek-v4.1-flash","provider":"magpie"}}}}]}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        let buckets = DshSource().parseFile(path: url.path)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].model, "deepseek-v4.1-flash")
        XCTAssertEqual(buckets[0].provider, "opencode-go")
        XCTAssertEqual(buckets[0].counts, TokenCounts(input: 100, output: 10, cacheRead: 20, cacheWrite: 0))
        XCTAssertEqual(buckets[0].project, "demo")

        // 没有 provider 命名空间时退回 selection/response 的 provider 字段
        let plainURL = URL(fileURLWithPath: tmp).appendingPathComponent("plain.v4.jsonl")
        let plain = [
            #"{"type":"model/selection","time":1794156000000,"data":{"model":"deepseek-flash","provider":"deepseek-official"}}"#,
            #"{"type":"assistant/message","time":1794156046001,"data":{"turn":1,"step":1,"usage":{"inputTokens":5,"outputTokens":5,"cacheReadTokens":0,"cacheWriteTokens":0},"stream":[{"type":"chunk","chunk":{"type":"finish","replayState":{"response":{"model":"deepseek-flash","provider":"deepseek-official"}}}}]}}"#,
        ]
        try (plain.joined(separator: "\n") + "\n").write(to: plainURL, atomically: true, encoding: .utf8)
        let plainBuckets = DshSource().parseFile(path: plainURL.path)
        XCTAssertEqual(plainBuckets.first?.provider, "deepseek-official")
        XCTAssertEqual(plainBuckets.first?.model, "deepseek-flash")
    }

    func testOhMyPiReadsProviderFromMessageAndModelUsage() throws {
        let url = URL(fileURLWithPath: tmp).appendingPathComponent("omp.jsonl")
        let lines = [
            #"{"type":"session","cwd":"/Users/x/Projects/demo"}"#,
            #"{"type":"message","timestamp":"2027-01-02T10:00:00.000Z","message":{"role":"assistant","provider":"opencode-go","model":"deepseek-v4.1-flash","usage":{"input":100,"output":10,"cacheRead":20,"cacheWrite":0}}}"#,
            #"{"type":"model_usage","purpose":"title","timestamp":"2027-01-02T10:01:00.000Z","provider":"opencode-go","model":"deepseek-v4.1-flash","usage":{"input":30,"output":5,"cacheRead":0,"cacheWrite":0}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        let buckets = OhMyPiSource().parseFile(path: url.path)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].provider, "opencode-go")
        XCTAssertEqual(buckets[0].model, "deepseek-v4.1-flash")
        XCTAssertEqual(buckets[0].requests, 2)
        XCTAssertEqual(buckets[0].counts, TokenCounts(input: 130, output: 15, cacheRead: 20, cacheWrite: 0))
    }

    func testSummaryProviderBreakdownSplitsByToolAndIgnoresUntagged() throws {
        let pricing = PricingTable(prices: [ModelPrice(pattern: "model-a", input: 1, output: 2, note: "test")])
        let now = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 12))!
        let day = DayKey.key(for: now)
        let buckets = [
            UsageBucket(day: day, hour: 9, tool: "OpenCode", model: "model-a", project: "P",
                        counts: TokenCounts(input: 1_000_000), requests: 1, provider: "opencode-go"),
            UsageBucket(day: day, hour: 9, tool: "DSH", model: "model-a", project: "P",
                        counts: TokenCounts(input: 2_000_000), requests: 1, provider: "opencode-go"),
            UsageBucket(day: day, hour: 9, tool: "Codex", model: "model-a", project: "P",
                        counts: TokenCounts(input: 3_000_000), requests: 1),
        ]
        let summary = try XCTUnwrap(Aggregator.summarizeAll(buckets: buckets, ranges: [.today], pricing: pricing,
                                                            statuses: [], now: now, series: false)[.today])
        let providers = try XCTUnwrap(summary.providers)
        XCTAssertEqual(providers.count, 1)
        XCTAssertEqual(providers[0].provider, "opencode-go")
        XCTAssertEqual(providers[0].cost, 3.0, accuracy: 0.0001)
        XCTAssertEqual(providers[0].requests, 2)
        XCTAssertEqual(providers[0].tools.map(\.tool), ["DSH", "OpenCode"])
        XCTAssertEqual(providers[0].tools.map(\.cost), [2.0, 1.0])
        XCTAssertEqual(summary.cost, 6.0, accuracy: 0.0001)
    }
}
