import XCTest
@testable import TokenMeterCore

/// P0/P1/P2：未归属原因分类、隐藏 git 仓库、omp 会话内推断、聚合与迁移
final class UnassignedReasonTests: XCTestCase {
    private let prices = PricingTable(prices: [.init(pattern: "model", input: 1, output: 1)])
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!

    // MARK: ProjectName.resolve

    func testEphemeralHomeToolDirAndUnknownReasons() {
        let eph = ProjectName.resolve("/private/var/folders/gp/x/T/foo/bar")
        XCTAssertEqual(eph.name, "-")
        XCTAssertEqual(eph.unassigned, .ephemeral)
        XCTAssertEqual(ProjectName.resolve("/tmp/foo").unassigned, .ephemeral)
        XCTAssertEqual(ProjectName.resolve("/private/tmp/workbuddy-cli-login.8qNZ3h").unassigned, .ephemeral)

        let home = ProjectName.resolve(NSHomeDirectory())
        XCTAssertEqual(home.name, "-")
        XCTAssertEqual(home.unassigned, .home)
        XCTAssertEqual(ProjectName.resolve("file://~").unassigned, .home)

        // 不用 NSHomeDirectory()：隔离 HOME 测试里它是临时目录，会先被归为 ephemeral
        let hidden = ProjectName.resolve("/Users/x/.omp/agent/sessions/--private-tmp--")
        XCTAssertEqual(hidden.name, "-")
        XCTAssertEqual(hidden.unassigned, .toolDir)

        XCTAssertEqual(ProjectName.resolve("").unassigned, .unknown)

        let real = ProjectName.resolve("/Users/x/Documents/my-project")
        XCTAssertEqual(real.name, "my-project")
        XCTAssertNil(real.unassigned)
    }

    func testOpenMausBotTaskWorkspaceGetsExplicitLabel() {
        XCTAssertEqual(
            ProjectName.resolve("/Users/x/.openmausbot/task-workspaces/edbfa6e3/735964dc/cb93debe99db").name,
            "OpenMausBot 任务")
        XCTAssertEqual(
            ProjectName.fromDshDir("--Users-kzhw-.openmausbot-task-workspaces-edbfa6e3-f341-4538-9b38-e1d68342556d-735964dc-9b52-455b-8f8d-cb93debe99db--"),
            "OpenMausBot 任务")
    }

    func testHiddenGitRepoBecomesProject() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".tm-hidden-test-\(UUID().uuidString.prefix(8))")
        let plain = root.appendingPathComponent("plain-tool-dir")
        let repo = root.appendingPathComponent("omp-hints-repo")
        try FileManager.default.createDirectory(at: plain.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        // 在第一次解析前就建好 .git（ProjectName 会缓存路径是否 git 仓库）
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 没有 .git（且外层 repo 不参与）→ 仍是工具数据目录
        let before = ProjectName.resolve(plain.path + "/src/index.ts")
        XCTAssertEqual(before.name, "-")
        XCTAssertEqual(before.unassigned, .toolDir)

        // 有 .git → 用仓库目录名当项目（如 ~/.omp/local-plugins/omp-shortcut-hints）
        let after = ProjectName.resolve(repo.path + "/src/index.ts")
        XCTAssertEqual(after.name, "omp-hints-repo")
        XCTAssertNil(after.unassigned)
        XCTAssertEqual(ProjectName.resolve(repo.path).name, "omp-hints-repo")
    }

    // MARK: OhMyPi 会话内推断

    func testInferenceThresholds() {
        // 3 vs 2：最高票 ≥ 1.5× 次高票 → 采用
        XCTAssertEqual(
            OhMyPiSource.inferProject(workdirs: ["/Users/x/A", "/Users/x/A", "/Users/x/A", "/Users/x/B", "/Users/x/B"])?.name,
            "A")
        // 3 vs 3 平票 → 不猜
        XCTAssertNil(OhMyPiSource.inferProject(workdirs: ["/Users/x/A", "/Users/x/A", "/Users/x/A",
                                                          "/Users/x/B", "/Users/x/B", "/Users/x/B"]))
        // 票数不足 3 → 不猜
        XCTAssertNil(OhMyPiSource.inferProject(workdirs: ["/Users/x/A", "/Users/x/A"]))
        // 临时目录 / 家目录的 workdir 不算票
        XCTAssertNil(OhMyPiSource.inferProject(workdirs: ["/tmp/x", "/tmp/x", "/tmp/x",
                                                          NSHomeDirectory(), NSHomeDirectory(), NSHomeDirectory()]))
    }

    private func writeOmpSession(_ lines: [String]) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("omp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("session.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return file
    }

    private let ompUsage = #"{"type":"message","timestamp":"2026-12-19T10:00:00.000Z","message":{"role":"assistant","model":"m","usage":{"input":100,"output":10,"cacheRead":0,"cacheWrite":0}}}"#
    private func ompToolCwd(_ cwd: String) -> String {
        #"{"type":"message","message":{"role":"toolResult","details":{"cwd":"\#(cwd)"}}}"#
    }

    func testOhMyPiSessionInfersProjectFromToolCwdsAndMarksInferred() throws {
        var lines = [#"{"type":"session","cwd":"/private/tmp/omp-demo"}"#]
        for _ in 0..<3 { lines.append(ompToolCwd("/Users/x/ProjectA")) }
        lines.append(ompUsage)
        let file = try writeOmpSession(lines)
        let buckets = OhMyPiSource().parseFile(path: file.path)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].project, "ProjectA")
        XCTAssertTrue(buckets[0].projectInferred)
        XCTAssertNil(buckets[0].unassigned)
        XCTAssertEqual(buckets[0].counts.input, 100)
    }

    func testOhMyPiKeepsEphemeralReasonWhenInferenceIsNotConfident() throws {
        var lines = [#"{"type":"session","cwd":"/private/tmp/omp-demo"}"#]
        for _ in 0..<2 { lines.append(ompToolCwd("/Users/x/ProjectA")) }
        lines.append(ompUsage)
        let file = try writeOmpSession(lines)
        let buckets = OhMyPiSource().parseFile(path: file.path)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].project, "-")
        XCTAssertEqual(buckets[0].unassigned, .ephemeral)
        XCTAssertFalse(buckets[0].projectInferred)
    }

    func testOhMyPiRealCwdTakesPrecedenceOverInference() throws {
        var lines = [#"{"type":"session","cwd":"/Users/x/ProjectB"}"#]
        for _ in 0..<5 { lines.append(ompToolCwd("/Users/x/ProjectA")) }
        lines.append(ompUsage)
        let file = try writeOmpSession(lines)
        let buckets = OhMyPiSource().parseFile(path: file.path)
        XCTAssertEqual(buckets[0].project, "ProjectB")
        XCTAssertFalse(buckets[0].projectInferred)
    }

    // MARK: 聚合 / 排行 / 迁移

    func testSummarySplitsNonProjectByReasonAndMarksInferred() throws {
        func b(_ tool: String, _ project: String, _ input: Int64, reason: UnassignedReason? = nil,
               inferred: Bool = false) -> UsageBucket {
            UsageBucket(day: "2026-12-14", hour: 9, tool: tool, model: "model", project: project,
                        counts: TokenCounts(input: input), requests: 1,
                        unassigned: reason, projectInferred: inferred)
        }
        let buckets = [
            b("Oh My Pi", "-", 100, reason: .ephemeral),
            b("CodeBuddy", "-", 20, reason: .ephemeral),
            b("Hermes", "-", 40, reason: .home),
            b("Hermes", "-", 10, reason: .unknown),
            b("Codex", "A", 50),
            b("Oh My Pi", "B", 70, inferred: true),
        ]
        let s = Aggregator.summarize(buckets: buckets, range: .all, pricing: prices, statuses: [], now: now)
        XCTAssertEqual(s.nonProject?.count, 3)
        let byReason = Dictionary(uniqueKeysWithValues: (s.nonProject ?? []).map { ($0.reason, $0) })
        XCTAssertEqual(byReason[.ephemeral]?.counts.input, 120)
        XCTAssertEqual(byReason[.ephemeral]?.toolCounts["Oh My Pi"], 100)
        XCTAssertEqual(byReason[.ephemeral]?.toolCounts["CodeBuddy"], 20)
        XCTAssertEqual(byReason[.home]?.counts.input, 40)
        XCTAssertEqual(byReason[.unknown]?.counts.input, 10)
        XCTAssertEqual(s.inferredProjects, ["B"])
        // 兼容：projects 里仍保留 "-" 汇总行（CLI/旧调用继续可用）
        XCTAssertEqual(s.projects.first { $0.project == "-" }?.counts.input, 170)

        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(Summary.self, from: data)
        XCTAssertEqual(back.nonProject?.count, 3)
        XCTAssertEqual(back.inferredProjects, ["B"])
    }

    func testSessionRankingCarriesReasonAndInferredFlag() {
        var cache = ScanCache()
        let eph = UsageBucket(day: "2026-12-14", hour: 9, tool: "Oh My Pi", model: "model", project: "-",
                              counts: TokenCounts(input: 100), requests: 1, unassigned: .ephemeral)
        let legacy = UsageBucket(day: "2026-12-14", hour: 9, tool: "Oh My Pi", model: "model", project: "-",
                                 counts: TokenCounts(input: 30), requests: 1)
        let inf = UsageBucket(day: "2026-12-14", hour: 9, tool: "Oh My Pi", model: "model", project: "ProjA",
                              counts: TokenCounts(input: 70), requests: 1, projectInferred: true)
        cache.put(.init(size: 1, mtime: 1, buckets: [eph], threadID: nil), for: "/logs/ephemeral.jsonl")
        cache.put(.init(size: 1, mtime: 1, buckets: [legacy], threadID: nil), for: "/logs/legacy.jsonl")
        cache.put(.init(size: 1, mtime: 1, buckets: [inf], threadID: nil), for: "/logs/inferred.jsonl")
        cache.sessionPaths = ["/logs/ephemeral.jsonl", "/logs/legacy.jsonl", "/logs/inferred.jsonl"]
        let buckets = [eph, legacy, inf]
        let rank = SessionRanking(index: SessionIndex(cache: cache), buckets: buckets, pricing: prices,
                                  range: .all, now: now, byCost: false, limit: 10)
        let ephRow = rank.sessions.first { $0.projects == ["-"] && $0.usage.tokens == 100 }
        XCTAssertEqual(ephRow?.unassigned, .ephemeral)
        let legacyRow = rank.sessions.first { $0.projects == ["-"] && $0.usage.tokens == 30 }
        XCTAssertEqual(legacyRow?.unassigned, .unknown, "旧缓存没原因 → 未知项目，不崩")
        let infRow = rank.sessions.first { $0.projects == ["ProjA"] }
        XCTAssertEqual(infRow?.inferred, true)
        XCTAssertNil(infRow?.unassigned)
    }

    func testLegacyUnassignedCacheEntriesAreDroppedOnce() {
        var cache = ScanCache()
        func bucket(_ project: String, reason: UnassignedReason?) -> UsageBucket {
            UsageBucket(day: "2026-12-14", hour: 9, tool: "Oh My Pi", model: "model", project: project,
                        counts: TokenCounts(input: 10), requests: 1, unassigned: reason)
        }
        cache.put(.init(size: 1, mtime: 1, buckets: [bucket("-", reason: nil)], threadID: nil), for: "legacy")
        cache.put(.init(size: 1, mtime: 1, buckets: [bucket("-", reason: .ephemeral)], threadID: nil), for: "classified")
        cache.put(.init(size: 1, mtime: 1, buckets: [bucket("A", reason: nil)], threadID: nil), for: "real")
        cache.dropLegacyUnassignedEntries()
        XCTAssertNil(cache.entries["legacy"])
        XCTAssertNotNil(cache.entries["classified"], "已带原因的未归属桶不再反复重解析")
        XCTAssertNotNil(cache.entries["real"])
    }
}
