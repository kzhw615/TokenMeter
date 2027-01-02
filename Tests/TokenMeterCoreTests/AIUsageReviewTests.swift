#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class AIUsageReviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func summary() -> Summary {
        let buckets = [
            UsageBucket(day: "2026-12-31", hour: 10, tool: "DSH", model: "deepseek-v4.1-flash",
                        project: "记账", counts: TokenCounts(input: 1_000_000, output: 100_000, cacheRead: 4_000_000),
                        requests: 12),
            UsageBucket(day: "2026-12-30", hour: 11, tool: "Codex", model: "gpt-6.2-sol",
                        project: "GEO", counts: TokenCounts(input: 300_000, output: 20_000, cacheRead: 100_000),
                        requests: 3),
        ]
        let prices = PricingTable(prices: [
            ModelPrice(pattern: "deepseek-v4.1-flash", input: 0.14, output: 0.28, cacheRead: 0.014, note: "test"),
            ModelPrice(pattern: "gpt-6.2-sol", input: 1.25, output: 10, cacheRead: 0.125, note: "test"),
        ])
        return Aggregator.summarize(buckets: buckets, range: .all, pricing: prices, statuses: [], now: now)
    }

    func testDigestContainsAggregatesSessionsNotesAndStaysBounded() {
        let s = summary()
        let prices = PricingTable(prices: [
            ModelPrice(pattern: "deepseek-v4.1-flash", input: 0.14, output: 0.28, cacheRead: 0.014, note: "test"),
            ModelPrice(pattern: "gpt-6.2-sol", input: 1.25, output: 10, cacheRead: 0.125, note: "test"),
        ])
        let buckets = [
            UsageBucket(day: DayKey.key(for: now), hour: 10, tool: "DSH", model: "deepseek-v4.1-flash",
                        project: "记账", counts: TokenCounts(input: 1_000_000, output: 100_000, cacheRead: 4_000_000), requests: 12),
        ]
        let insights = UsageInsights(buckets: buckets, pricing: prices, range: .all, now: now)
        let digest = AIUsageDigestBuilder.build(
            summary: s, includeCache: true, insights: insights,
            scopeNote: "筛选：无",
            sessions: [
                AISessionBrief(tool: "DSH", project: "记账", models: ["deepseek-v4.1-flash"],
                               tokens: 5_100_000, cost: 0.2, requests: 12, title: "修复月度对账"),
                AISessionBrief(tool: "Codex", project: "GEO", models: ["gpt-6.2-sol"],
                               tokens: 420_000, cost: 0.7, requests: 3, title: nil),
            ],
            notes: ["额度：Antigravity 周额度剩余 100%，1 天后重置，可能用不完"],
            english: false, now: now)
        let text = digest.render(english: false)
        XCTAssertTrue(text.contains("总用量"))
        XCTAssertTrue(text.contains("DSH"))
        XCTAssertTrue(text.contains("deepseek-v4.1-flash"))
        XCTAssertTrue(text.contains("记账"))
        XCTAssertTrue(text.contains("GEO"))
        XCTAssertTrue(text.contains("修复月度对账"))
        XCTAssertTrue(text.contains("额度：Antigravity"))
        XCTAssertTrue(text.contains("缓存净节省"))
        XCTAssertLessThanOrEqual(text.count, 12_100)

        let ask = AIUsagePrompts.askPrompt(question: "哪个项目最费？", digest: text, english: false)
        XCTAssertTrue(ask.contains("哪个项目最费？"))
        XCTAssertTrue(ask.contains("记账"))
        XCTAssertTrue(ask.contains("不要编造"))
        let review = AIUsagePrompts.reviewPrompt(digest: text, english: false)
        XCTAssertTrue(review.contains("只根据"))
        XCTAssertTrue(review.contains("<usage_data>"))
    }

    func testCommandLinesAndOutputCleaning() {
        let codex = AIClient.command(for: .codex, prompt: "hi", outputFile: "/tmp/a.txt")
        XCTAssertTrue(codex.arguments.contains("exec"))
        XCTAssertTrue(codex.arguments.contains("--ephemeral"))
        XCTAssertTrue(codex.arguments.contains("-o"))
        XCTAssertEqual(codex.arguments.last, "-")
        XCTAssertTrue(codex.expectsOutputFile)

        let claude = AIClient.command(for: .claude, prompt: "hi", outputFile: "/tmp/a.txt")
        XCTAssertTrue(claude.arguments.contains("-p"))
        XCTAssertTrue(claude.arguments.contains("--no-session-persistence"))
        XCTAssertTrue(claude.arguments.contains("--output-format"))
        XCTAssertFalse(claude.expectsOutputFile)

        let opencode = AIClient.command(for: .opencode, prompt: "hi", outputFile: "/tmp/a.txt")
        XCTAssertEqual(opencode.arguments, ["run", "--archived", "hi"])
        XCTAssertFalse(opencode.expectsOutputFile)

        XCTAssertEqual(AIClient.cleanOutput("\u{001B}[0m\u{001B}[1mOK\u{001B}[0m\r\n"), "OK")
        XCTAssertEqual(AIClient.cleanOutput("[claude-code:unrecognized_model] {}\n\nAnswer"), "Answer")
        XCTAssertEqual(AIClient.cleanOutput("> build · model\nOK\n"), "> build · model\nOK")
    }

    func testExecutableLookupAndRunThroughFakeCLIs() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ai-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let bin = dir.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let env = ["HOME": dir.path, "PATH": bin.path + ":/usr/bin:/bin"]

        let claude = bin.appendingPathComponent("claude")
        try "#!/bin/sh\ncat >/dev/null\nprintf 'fake claude answer\\n'\n".write(to: claude, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

        let codex = bin.appendingPathComponent("codex")
        try """
        #!/bin/sh
        out=""
        while [ $# -gt 0 ]; do
          if [ "$1" = "-o" ]; then shift; out="$1"; fi
          shift
        done
        cat >/dev/null
        printf 'fake codex answer\\n' > "$out"
        """.write(to: codex, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)

        let opencode = bin.appendingPathComponent("opencode")
        try "#!/bin/sh\nprintf '\\033[0m> build · model\\nOK\\n'\n".write(to: opencode, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opencode.path)

        XCTAssertEqual(AIClient.availableProviders(environment: env), [.codex, .claude, .opencode])
        XCTAssertEqual(try AIClient.resolveProvider(preference: nil, environment: env), .codex)
        XCTAssertEqual(try AIClient.resolveProvider(preference: "claude", environment: env), .claude)
        XCTAssertThrowsError(try AIClient.resolveProvider(preference: "opencode", environment: [
            "HOME": dir.appendingPathComponent("empty").path, "PATH": "/nonexistent"
        ]))

        XCTAssertEqual(try AIClient.run(provider: .claude, prompt: "hello", timeout: 5, environment: env),
                       "fake claude answer")
        XCTAssertEqual(try AIClient.run(provider: .codex, prompt: "hello", timeout: 5, environment: env),
                       "fake codex answer")
        XCTAssertEqual(try AIClient.run(provider: .opencode, prompt: "hello", timeout: 5, environment: env),
                       "> build · model\nOK")

        // 清理输出时只去掉 ANSI 控制序列；CLI 自身的开头标识由调用方按实际输出保留/处理
        XCTAssertEqual(AIClient.cleanOutput("\u{001B}[0m> build · model\nOK"),
                       "> build · model\nOK")

        let failing = bin.appendingPathComponent("bad")
        try "#!/bin/sh\necho boom >&2\nexit 3\n".write(to: failing, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
        XCTAssertThrowsError(try AIClient.run(provider: .claude, prompt: "hi", timeout: 2,
                                              executable: failing.path, environment: env)) { error in
            guard case AIError.failed(let code, let message) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertEqual(code, 3)
            XCTAssertTrue(message.contains("boom"))
        }

        let slow = bin.appendingPathComponent("slow")
        try "#!/bin/sh\nsleep 3\n".write(to: slow, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        XCTAssertThrowsError(try AIClient.run(provider: .claude, prompt: "hi", timeout: 0.3,
                                              executable: slow.path, environment: env)) { error in
            guard case AIError.timedOut = error else { return XCTFail("unexpected error \(error)") }
        }
    }
}
#endif
