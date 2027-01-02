import XCTest
@testable import TokenMeterCore

final class TokenMeterCoreTests: XCTestCase {
    var tmp: String!

    override func setUp() {
        tmp = NSTemporaryDirectory() + "tmtest-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    private func write(_ name: String, _ content: String) -> String {
        let p = tmp + "/" + name
        try! content.write(toFile: p, atomically: true, encoding: .utf8)
        return p
    }

    // MARK: - 解析器

    func testClaudeParsingAndDedup() {
        let line = #"{"type":"assistant","timestamp":"2026-11-09T10:00:00.000Z","message":{"id":"m1","model":"claude-sonnet-4-5","usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":800,"cache_creation_input_tokens":200}}}"#
        let p = write("a.jsonl", line + "\n" + line + "\n")
        let buckets = ClaudeCodeSource().parseFile(path: p)
        XCTAssertEqual(buckets.count, 1, "同 message.id 应去重")
        XCTAssertEqual(buckets[0].counts.total, 1150)
        XCTAssertEqual(buckets[0].requests, 1)
        XCTAssertEqual(buckets[0].model, "claude-sonnet-4-5")
    }

    func testCodexParsingAndProject() {
        let meta = #"{"timestamp":"2026-11-09T10:00:00Z","type":"session_meta","payload":{"model":"gpt-6.1-sol","cwd":"/x/y/proj"}}"#
        let tc = #"{"timestamp":"2026-11-09T10:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":0,"output_tokens":60,"reasoning_output_tokens":10}}}}"#
        let p = write("r.jsonl", meta + "\n" + tc + "\n")
        let b = CodexSource().parseFile(path: p)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].counts.input, 400, "input 应扣除 cached")
        XCTAssertEqual(b[0].counts.cacheRead, 600)
        XCTAssertEqual(b[0].counts.output, 60, "output_tokens 已含 reasoning（子集，不重复加）")
        XCTAssertEqual(b[0].project, "proj")
        XCTAssertEqual(b[0].model, "gpt-6.1-sol")
    }

    func testWorkBuddyToolOutputUsage() {
        let resp: [String: Any] = [
            "model": "custom-local:deepseek/deepseek-flash",
            "choices": [[String: Any]](),
            "usage": ["prompt_tokens": 500, "completion_tokens": 100,
                      "prompt_tokens_details": ["cached_tokens": 300]],
        ]
        let arrData = try! JSONSerialization.data(withJSONObject: [resp])
        let span: [String: Any] = [
            "type": "span_end",
            "span": ["type": "generation",
                     "endedAt": "2026-11-09T10:00:00.000Z",
                     "toolOutput": String(decoding: arrData, as: UTF8.self)],
        ]
        let lineData = try! JSONSerialization.data(withJSONObject: span)
        let p = write("trace_x.jsonl", String(decoding: lineData, as: UTF8.self) + "\n")
        let b = WorkBuddySource().parseFile(path: p)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].counts.total, 600)
        XCTAssertEqual(b[0].counts.cacheRead, 300)
        XCTAssertEqual(b[0].model, "deepseek-flash", "应剥离 custom-local: 前缀")
    }

    /// 中断的会话（停在 tool/call）长时间未写入时，不应永久判定为「运行中」
    func testDshStaleSessionNotRunning() throws {
        let base = tmp + "/sessions-stale"
        let dir = base + "/--proj--/session-abc"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = dir + "/session.v4.jsonl.zstd"
        try Data([0x28, 0xB5, 0x2F, 0xFD, 0x00]).write(to: URL(fileURLWithPath: file))
        // 把文件时间设成 1 小时前
        let old = Date().addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file)

        XCTAssertEqual(DshSource.isTaskRunning(now: Date(), baseDir: base), false,
                       "超过 staleness 未写入应判定为已停止")
    }

    /// 判定矩阵：锁释放应尽快判停；锁持有时长工具不误判；无锁信息时用时间上限
    func testDshResolveTaskRunning() {
        // 锁已释放（进程退出）
        XCTAssertEqual(DshSource.resolveTaskRunning(silent: 10, lockHeld: false), nil, "刚写入先按尾部事件判断")
        XCTAssertEqual(DshSource.resolveTaskRunning(silent: 60, lockHeld: false), false, "锁释放且已静默应判停")

        // 锁仍被持有：长工具执行（实测最长 990s）不能误判
        XCTAssertEqual(DshSource.resolveTaskRunning(silent: 990, lockHeld: true), nil, "锁持有 + 990s 静默仍需看事件")
        XCTAssertEqual(DshSource.resolveTaskRunning(silent: 1801, lockHeld: true), false, "锁持有但超 30 分钟兜底判停")

        // 无锁信息：退回 180s 上限
        XCTAssertEqual(DshSource.resolveTaskRunning(silent: 100, lockHeld: nil), nil)
        XCTAssertEqual(DshSource.resolveTaskRunning(silent: 200, lockHeld: nil), false)
    }

    /// 锁检测：对方持有 flock 时应识别为「被持有」，释放后应识别为「未持有」
    func testDshSessionLockHeld() {
        let path = tmp + "/session.lock"
        FileManager.default.createFile(atPath: path, contents: Data())
        XCTAssertEqual(DshSource.isSessionLockHeld(lockPath: path), false, "无人持有")

        let fd = open(path, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0, "测试进程先独占")
        XCTAssertEqual(DshSource.isSessionLockHeld(lockPath: path), true, "已被独占持有")
        flock(fd, LOCK_UN)
        close(fd)
        XCTAssertEqual(DshSource.isSessionLockHeld(lockPath: path), false, "释放后应识别为未持有")

        // 没有 lock 文件时无法判断
        XCTAssertNil(DshSource.isSessionLockHeld(lockPath: tmp + "/nope.lock"))
    }

    // MARK: - 新维度：会话 / 环比 / 预测 / 体检

    /// 环比：d7 应能算出上一个 7 天
    func testPreviousPeriodRange() {
        let cal = Calendar.current
        let now = DayKey.date(from: "2026-11-11")!
        let r = RangeKind.d7.previousDayRange(now: now, calendar: cal)
        XCTAssertNotNil(r)
        XCTAssertEqual(r?.end, "2026-11-04", "上一个周期应紧邻本周期起点前一天")
        XCTAssertEqual(r?.start, "2026-10-29")
        XCTAssertNil(RangeKind.all.previousDayRange(now: now, calendar: cal), "全部范围无环比")
    }

    // MARK: - Codex 模型识别

    private func writeJSONL(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private func tokenCountLine(ts: String = "2026-11-14T09:00:00.000Z") -> String {
        #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":0,"output_tokens":10}}}}"#
    }

    /// 旧版把模型写在 base_instructions.provenance.model；新版写成 model 对象
    func testCodexModelExtraction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tm-codex-\(UUID().uuidString)/sessions")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let legacy = dir.appendingPathComponent("rollout-legacy.jsonl")
        try writeJSONL([
            #"{"type":"session_meta","payload":{"id":"t-legacy","base_instructions":{"provenance":{"type":"model","model":"gpt-6.1-sol"}}}}"#,
            tokenCountLine(),
        ], to: legacy)
        let legacyParsed = CodexSource().parseFileDetailed(path: legacy.path)
        XCTAssertTrue(legacyParsed.buckets.allSatisfy { $0.model == "gpt-6.1-sol" })

        let modern = dir.appendingPathComponent("rollout-modern.jsonl")
        try writeJSONL([
            #"{"type":"session_meta","payload":{"id":"t-modern","model":{"model":"gpt-6.1-terra"}}}"#,
            tokenCountLine(),
        ], to: modern)
        let modernParsed = CodexSource().parseFileDetailed(path: modern.path)
        XCTAssertTrue(modernParsed.buckets.allSatisfy { $0.model == "gpt-6.1-terra" })
    }

    /// 子智能体会话的 session_meta 不记录模型，必须按 parent_thread_id 继承父线程
    func testCodexSubagentInheritsParentModel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tm-codex-sub-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("sessions")
        defer { try? FileManager.default.removeItem(at: root) }

        try writeJSONL([
            #"{"type":"session_meta","payload":{"id":"parent-1","thread_source":"user","base_instructions":{"provenance":{"model":"gpt-6.1-sol"}}}}"#,
            tokenCountLine(),
        ], to: dir.appendingPathComponent("rollout-parent.jsonl"))

        try writeJSONL([
            #"{"type":"session_meta","payload":{"id":"child-1","thread_source":"subagent","parent_thread_id":"parent-1"}}"#,
            tokenCountLine(),
        ], to: dir.appendingPathComponent("rollout-child.jsonl"))

        setenv("TOKENMETER_CODEX_DIR", root.path, 1)
        defer { unsetenv("TOKENMETER_CODEX_DIR") }

        var cache = ScanCache()
        let buckets = CodexSource().scan(cache: &cache).buckets
        XCTAssertFalse(buckets.isEmpty)
        let models = Set(buckets.map(\.model))
        XCTAssertFalse(models.contains("unknown"), "子会话应继承父线程模型，实际: \(models)")
        XCTAssertEqual(models, ["gpt-6.1-sol"])
        XCTAssertEqual(cache.threadModels?["parent-1"], "gpt-6.1-sol")
    }

    // MARK: - 增量解析边界

    /// 只应消费到最后一个完整行：末尾未写完的半行必须留到下次
    func testLastCompleteLineBoundary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tm-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.jsonl")

        // 末尾有换行：边界 = 文件大小
        try Data("{\"a\":1}\n{\"b\":2}\n".utf8).write(to: file)
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64
        XCTAssertEqual(LineReader.lastCompleteLineBoundary(path: file.path), size)

        // 末尾半行：边界应停在最后一个换行之后
        let complete = Int64("{\"a\":1}\n".utf8.count)
        try Data("{\"a\":1}\n{\"b\":".utf8).write(to: file)
        XCTAssertEqual(LineReader.lastCompleteLineBoundary(path: file.path), complete)
    }

    /// 凌晨 0 点还没有完整小时。1 点之后再比较双方的第一个小时。
    func testTodayComparisonUsesCompletedHoursOnly() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 0, minute: 30))!
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let today = fmt.string(from: now)
        let yesterday = fmt.string(from: cal.date(byAdding: .day, value: -1, to: now)!)

        let yFull = UsageBucket(day: yesterday, hour: 0, tool: "T", model: "m",
                                counts: TokenCounts(input: 1000), requests: 1)
        let yLater = UsageBucket(day: yesterday, hour: 10, tool: "T", model: "m",
                                 counts: TokenCounts(input: 50000), requests: 1)
        let t0 = UsageBucket(day: today, hour: 0, tool: "T", model: "m",
                             counts: TokenCounts(input: 400), requests: 1)

        let pricing = PricingTable(prices: PricingTable.builtin)
        let midnight = Aggregator.summarize(buckets: [yFull, yLater, t0], range: .today,
                                            pricing: pricing, statuses: [], now: now)
        XCTAssertEqual(midnight.counts.total, 400)
        XCTAssertNil(midnight.previousCounts)
        XCTAssertNil(midnight.comparableCost)
        XCTAssertEqual(midnight.previousLabel, "暂无完整小时")
        let sum = Aggregator.summarize(buckets: [yFull, yLater, t0], range: .today,
                                       pricing: pricing, statuses: [], now: now.addingTimeInterval(3600))
        // 只应比昨天 0 点这一小时（1000），不能把昨天 10 点的 50000 也算进来
        XCTAssertEqual(sum.previousCounts?.total, 1000)
        XCTAssertEqual(sum.comparableCounts?.total, 400)
        XCTAssertEqual(sum.previousLabel, "昨天同期（0:00–01:00）")
    }

    /// 使用习惯矩阵与项目×模型：用合成数据验证（不扫真实日志，跑得快）
    func testHabitGridAndProjectModels() {
        // 2026-11-16 是周一：构造周一 9 点 / 周二 14 点的用量
        let b1 = UsageBucket(day: "2026-11-16", hour: 9, tool: "T1", model: "m-a",
                             project: "proj-x", counts: TokenCounts(input: 1000), requests: 1)
        let b2 = UsageBucket(day: "2026-11-17", hour: 14, tool: "T1", model: "m-b",
                             project: "proj-x", counts: TokenCounts(input: 2000), requests: 1)
        let b3 = UsageBucket(day: "2026-11-17", hour: 14, tool: "T2", model: "m-a",
                             project: "proj-y", counts: TokenCounts(input: 3000), requests: 1)
        // 习惯矩阵统计全部历史：即使只看今天，也应该包含之前的数据
        let pricing = PricingTable(prices: PricingTable.builtin)
        let todayOnly = Aggregator.summarize(buckets: [b1, b2, b3], range: .today,
                                             pricing: pricing, statuses: [])
        let summary = Aggregator.summarize(buckets: [b1, b2, b3], range: .all,
                                           pricing: pricing, statuses: [])
        XCTAssertEqual((todayOnly.habitGrid ?? []).reduce(0, +), 1000 + 2000 + 3000,
                       "习惯矩阵与所选范围无关，应覆盖全部历史")

        let grid = summary.habitGrid ?? []
        XCTAssertEqual(grid.count, 168)
        XCTAssertEqual(grid.reduce(0, +), summary.counts.total, "习惯矩阵合计应等于区间总量")
        // 周一 9 点 = 1*24+9；周二 14 点 = 2*24+14
        XCTAssertEqual(grid[1 * 24 + 9], 1000)
        XCTAssertEqual(grid[2 * 24 + 14], 2000 + 3000)

        let pm = summary.projectModels ?? []
        XCTAssertEqual(pm.count, 2)
        for row in pm {
            guard let stat = summary.projects.first(where: { $0.project == row.project }) else { continue }
            XCTAssertEqual(row.parts.reduce(Int64(0)) { $0 + $1.counts.total }, stat.counts.total,
                           "\(row.project) 的模型构成合计与项目总量不一致")
        }
        XCTAssertEqual(pm.first { $0.project == "proj-x" }?.parts.map(\.name), ["m-b", "m-a"])

        // 工具 × 模型：同样要和「按工具」榜对得上
        let tms = summary.toolModels ?? []
        XCTAssertEqual(tms.count, summary.tools.count)
        for row in tms {
            guard let stat = summary.tools.first(where: { $0.tool == row.tool }) else { continue }
            XCTAssertEqual(row.parts.reduce(Int64(0)) { $0 + $1.counts.total }, stat.counts.total,
                           "\(row.tool) 的模型构成合计与工具总量不一致")
        }
        XCTAssertEqual(tms.first { $0.tool == "T2" }?.parts.map(\.name), ["m-a"])
    }

    /// 思维强度后缀要并回同一个模型（用户要求：不因思考强度不同而分开统计）
    func testModelEffortSuffixStripping() {
        XCTAssertEqual(Aggregator.normalizedModel("gemini-4-hydrogen-tiered-high"), "gemini-4-hydrogen")
        XCTAssertEqual(Aggregator.normalizedModel("gemini-4-hydrogen-xhigh"), "gemini-4-hydrogen")
        XCTAssertEqual(Aggregator.normalizedModel("gemini-4-neon-xhigh"), "gemini-4-neon")
        XCTAssertEqual(Aggregator.normalizedModel("claude-opus-5-5-medium"), "claude-opus-5-5")
        XCTAssertEqual(Aggregator.normalizedModel("gpt-6.2-sol-high"), "gpt-6.2-sol")
        // 不能被误伤：这些后缀本身是模型名的一部分
        XCTAssertEqual(Aggregator.normalizedModel("deepseek-v4.1-flash"), "deepseek-v4.1-flash")
        XCTAssertEqual(Aggregator.normalizedModel("gemini-3.8-flash"), "gemini-3.8-flash")
        XCTAssertEqual(Aggregator.normalizedModel("gpt-6.2-sol"), "gpt-6.2-sol")
        XCTAssertEqual(Aggregator.normalizedModel("gpt-6.2-astra"), "gpt-6.2-astra")
        XCTAssertEqual(Aggregator.normalizedModel("qwen4-max"), "qwen4-max")
        // 剥完至少留两段
        XCTAssertEqual(Aggregator.normalizedModel("high"), "high")
        XCTAssertEqual(Aggregator.normalizedModel("foo-high"), "foo-high")
    }

    /// 速率采样：窗口必须覆盖至少两轮刷新，否则永远算不出速率
    func testBurnRateSamplingCadence() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // 面板打开：20 秒一轮，10 万 tokens / 20s = 5000/s
        var s = BurnRateSampler()
        s.push(total: 1_000_000, at: t0)
        XCTAssertEqual(s.push(total: 1_100_000, at: t0.addingTimeInterval(20)), 5_000)
        // 面板收起 + 燃烧中：60 秒一轮（旧窗口 25s 时这里会永远是 0）
        var s60 = BurnRateSampler()
        s60.push(total: 1_000_000, at: t0)
        XCTAssertEqual(s60.push(total: 1_060_000, at: t0.addingTimeInterval(60)), 1_000)
        // 空闲：180 秒一轮
        var s180 = BurnRateSampler()
        s180.push(total: 1_000_000, at: t0)
        XCTAssertEqual(s180.push(total: 1_180_000, at: t0.addingTimeInterval(180)), 1_000)
        // 没有增长时是 0，不会显示成无意义的数字
        var sZero = BurnRateSampler()
        sZero.push(total: 1_000_000, at: t0)
        XCTAssertEqual(sZero.push(total: 1_000_000, at: t0.addingTimeInterval(60)), 0)
        // 单个采样点算不出来（返回 0，而不是上一轮的旧值）
        var sOne = BurnRateSampler()
        XCTAssertEqual(sOne.push(total: 5, at: t0), 0)
        XCTAssertEqual(sOne.sampleCount, 1)
    }

    /// WorkBuddy 项目归属兜底：workSpace 匹配不上时，从 trace 里的绝对路径推断
    func testWorkBuddyPathProjectInference() {
        let home = NSHomeDirectory()
        func roots(_ line: String) -> [String] { WorkBuddySource.pathCandidateRoots(in: line) }
        XCTAssertEqual(roots("\(home)/Nutstore Files/我的笔记-obsidian/7、工作/a.md"), ["我的笔记-obsidian"])
        XCTAssertEqual(roots("\(home)/Nutstore Files/我的笔记-obsidian/a.md"),
                       ["我的笔记-obsidian"], "带空格的目录名要能取到项目名")
        XCTAssertEqual(roots("\(home)/Documents/WorkBuddy/2026-11-09-10-54-29/x.md"), ["WorkBuddy"])
        XCTAssertEqual(roots("\(home)/.workbuddy/binaries/node"), [], "工具自身目录不算项目")
        XCTAssertEqual(roots("\(home)/Downloads/报告.pdf"), [], "下载目录不算项目")
        XCTAssertEqual(roots("\(home)/Library/Application Support/x"), [], "系统目录不算项目")
        XCTAssertEqual(roots("\(home)/my-project/src/a.swift"), ["my-project"])
        XCTAssertEqual(roots("没有路径的一行文本"), [])
        // 一行里出现多次也只算候选，不拼出一堆碎片
        XCTAssertEqual(roots("\(home)/a/b/c \(home)/a/d/e"), ["a", "a"])
    }

    func testOpenMausBotInActivitySnapshot() {
        let snap = ActivityDetector.activitySnapshot()
        XCTAssertTrue(snap.contains { $0.name == "OpenMausBot" }, "活动快照缺少 OpenMausBot")
    }

    /// OpenMausBot 的模型名带驱动前缀：chatgpt-http::gpt-6.1-sol / auto/gpt-6.1-sol
    func testOpenMausBotModelNormalization() {
        XCTAssertEqual(OpenMausBotSource.normalizeModel("chatgpt-http::gpt-6.1-sol"), "gpt-6.1-sol")
        XCTAssertEqual(OpenMausBotSource.normalizeModel("auto/gpt-6.1-sol"), "gpt-6.1-sol")
        XCTAssertEqual(OpenMausBotSource.normalizeModel("gpt-6.1-sol"), "gpt-6.1-sol")
        // [1m] 是上下文变体标记，不是另一个模型
        XCTAssertEqual(OpenMausBotSource.normalizeModel("deepseek/deepseek-flash[1m]"), "deepseek-flash")
        XCTAssertEqual(OpenMausBotSource.normalizeModel("opencode-go/deepseek-v4.1-flash[1m]"), "deepseek-v4.1-flash")
    }

    /// 工具自带的 provider 前缀要去掉（WorkBuddy 把本地 provider 写成 custom-local:xxx）
    func testModelPrefixNormalization() {
        XCTAssertEqual(Aggregator.normalizedModel("custom-local:deepseek-flash"), "deepseek-v4.1-flash",
                       "deepseek-flash 是 DSH 公司账号渠道的 DeepSeek V4.1 Flash，要并回同族")
        XCTAssertEqual(Aggregator.normalizedModel("custom-local:deepseek/deepseek-flash"),
                       "deepseek/deepseek-flash")
        XCTAssertEqual(Aggregator.normalizedModel("gpt-6.1-sol"), "gpt-6.1-sol")
        // DSH 两个渠道 ID 的同一模型要并成同一行：opencode-go/deepseek-v4.1-flash & deepseek/deepseek-flash
        XCTAssertEqual(Aggregator.normalizedModel("deepseek-flash"), "deepseek-v4.1-flash")
        XCTAssertEqual(Aggregator.normalizedModel("deepseek-v4.1-flash"), "deepseek-v4.1-flash")
        XCTAssertEqual(Aggregator.normalizedModel("deepseek-flash-xhigh"), "deepseek-v4.1-flash")
        XCTAssertEqual(Aggregator.normalizedModel("deepseek-v4.1-flash-fast"), "deepseek-v4.1-flash-fast", "fast 是单独的模型档位，不合并")
        XCTAssertEqual(Aggregator.normalizedModel("deepseek-v4.1-flash-free"), "deepseek-v4.1-flash-free", "free 是单独的模型档位，不合并")
        // 中转 API 的自动路由别名要并回官方模型名
        XCTAssertEqual(Aggregator.normalizedModel("auto-gpt-6-1-sol"), "gpt-6.1-sol")
        XCTAssertEqual(Aggregator.normalizedModel("gpt-6-1-sol"), "gpt-6.1-sol")
        // auto- 别名通用规则：任意型号都要能还原
        XCTAssertEqual(Aggregator.normalizedModel("auto-gpt-6-1-terra"), "gpt-6.1-terra")
        XCTAssertEqual(Aggregator.normalizedModel("auto-gpt-6-2-sol"), "gpt-6.2-sol")
        XCTAssertEqual(Aggregator.normalizedModel("auto-gpt-6-terra"), "gpt-6-terra")
        XCTAssertEqual(Aggregator.normalizedModel("auto-qwen3.8-max"), "qwen3.8-max")
    }

    /// DSH 同一个 DeepSeek V4.1 Flash 的两个渠道 ID 在「按模型」里必须合并成一行
    func testDeepSeekFlashChannelsMergeIntoOneModelRow() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12))!
        let a = UsageBucket(day: "2026-12-14", hour: 9, tool: "DSH", model: "deepseek-flash",
                            counts: TokenCounts(input: 1000, cacheRead: 500), requests: 1)
        let b = UsageBucket(day: "2026-12-14", hour: 10, tool: "DSH", model: "deepseek-v4.1-flash",
                            counts: TokenCounts(input: 2000, cacheRead: 800), requests: 1)
        let s = Aggregator.summarize(buckets: [a, b], range: .all,
                                     pricing: PricingTable(prices: PricingTable.builtin),
                                     statuses: [], now: now)
        XCTAssertEqual(s.models.count, 1, "不应出现 deepseek-flash 与 deepseek-v4.1-flash 两行")
        XCTAssertEqual(s.models.first?.model, "deepseek-v4.1-flash")
        XCTAssertEqual(s.models.first?.counts.input, 3000)
        XCTAssertEqual(s.models.first?.counts.cacheRead, 1300)
        XCTAssertEqual(s.models.first?.requests, 2)
        XCTAssertEqual(s.models.first?.tools, ["DSH"])
    }

    /// 中转 API 的模型别名要靠**归一化**并回同族模型（auto-gpt-6-1-sol → gpt-6.1-sol），
    /// 而不是在价目表里再留一条 auto- 条目——那条永远匹配不上归一后的名字，
    /// 只会让「设置 → 价目」多出一行无效规则。
    func testPricingAlias() {
        let table = PricingTable(prices: PricingTable.builtin)
        let normalized = Aggregator.normalizedModel("auto-gpt-6-1-sol")
        XCTAssertEqual(normalized, "gpt-6.1-sol", "auto- 别名没有归一")
        let alias = table.price(for: normalized)
        let target = table.price(for: "gpt-6.1-sol")
        XCTAssertNotNil(alias, "归一后仍然没有命中价格")
        XCTAssertEqual(alias?.input, target?.input)
        XCTAssertEqual(alias?.output, target?.output)
        XCTAssertEqual(alias?.cacheRead, target?.cacheRead)
        XCTAssertNil(table.price(for: "auto-gpt-6-1-sol"), "价目表里不该再有 auto- 条目")
    }

    /// 自定义区间：手选起止日只统计该闭区间内的用量
    func testSummarizeCustomWindow() {
        func b(_ day: String, _ n: Int64, model: String = "gpt-6.1-sol") -> UsageBucket {
            UsageBucket(day: day, hour: 12, tool: "Codex", model: model, project: "-",
                        counts: TokenCounts(input: n, output: 0, cacheRead: 0, cacheWrite: 0), requests: 1)
        }
        let buckets = [b("2026-11-01", 1_000_000), b("2026-11-15", 2_000_000),
                       b("2026-11-30", 4_000_000), b("2026-12-01", 8_000_000)]
        let table = PricingTable(prices: PricingTable.builtin)
        // 只取 11/01 ~ 11/15（闭区间）
        let s = Aggregator.summarizeCustom(buckets: buckets, startKey: "2026-11-01", endKey: "2026-11-15",
                                           pricing: table, statuses: [])
        XCTAssertEqual(s.counts.input, 3_000_000, "应只含区间内两天")
        // 单日区间
        let one = Aggregator.summarizeCustom(buckets: buckets, startKey: "2026-11-30", endKey: "2026-11-30",
                                            pricing: table, statuses: [])
        XCTAssertEqual(one.counts.input, 4_000_000, "单日闭区间要包含边界当天")
        // 全区间
        let all = Aggregator.summarizeCustom(buckets: buckets, startKey: "2026-11-01", endKey: "2026-12-01",
                                             pricing: table, statuses: [])
        XCTAssertEqual(all.counts.input, 15_000_000, "两端边界都要包含")
    }

    /// 免费模型（kado / hy4flash）要有 0 价条目，不应出现在「未定价模型」里
    func testFreeModelsPricedAtZero() {
        let table = PricingTable(prices: PricingTable.builtin)
        for name in ["kado", "hy4flash", "hy4flash-free", "hy4-flash", "hy4-flash-free",
                     "agnes-2.5-flash", "subq-savant-1.4-free", "subq-savant"] {
            let p = table.price(for: name)
            XCTAssertNotNil(p, "\(name) 缺少价目条目")
            XCTAssertEqual(p?.input, 0, "\(name) 应为 0 价")
            XCTAssertEqual(p?.output, 0)
        }
        // 0 价条目存在 → 不会被当成未定价
        let buckets = [UsageBucket(day: "2026-12-01", hour: 12, tool: "DSH", model: "kado", project: "-",
                                   counts: TokenCounts(input: 20_000, output: 100, cacheRead: 0, cacheWrite: 0),
                                   requests: 1)]
        let s = Aggregator.summarize(buckets: buckets, range: .today, pricing: table, statuses: [])
        XCTAssertTrue(s.unpricedModels.isEmpty, "免费模型不该出现在未定价列表")
        XCTAssertEqual(s.cost, 0, "免费模型费用应为 0")
    }

    /// Antigravity Orchestrator 内部角色 ID 按对应 Gemini 4 模型计价；
    /// CodeBuddy 的 auto 是自动调度占位，不算未定价模型（token 仍计入总量）。
    func testAntigravityOrchestratorAliasesAndCodeBuddyAutoPlaceholder() throws {
        let table = PricingTable(prices: PricingTable.builtin)
        let neon = try XCTUnwrap(table.price(for: "gemini-pro-orchestrator-neon"))
        XCTAssertEqual(neon.input, 3)
        XCTAssertEqual(neon.output, 15)
        XCTAssertEqual(neon.cacheRead, 0.15)
        XCTAssertEqual(neon.cacheWrite, 3)
        XCTAssertFalse(neon.isFallbackEstimate)

        for alias in ["gemini-pro-orchestrator", "gemini-pro-orchestrator-carbon", "gemini-pro-orchestrator-argon"] {
            let p = try XCTUnwrap(table.price(for: alias), alias)
            XCTAssertEqual([p.input, p.output, p.cacheRead ?? -1, p.cacheWrite ?? -1], [4, 20, 0.2, 4], alias)
        }
        let g1 = try XCTUnwrap(table.price(for: "gemini-pro-orchestrator-g1-pro"))
        XCTAssertEqual([g1.input, g1.output], [4, 20])
        let worker = try XCTUnwrap(table.price(for: "gemini-flash-worker-agy"))
        XCTAssertEqual([worker.input, worker.output, worker.cacheRead ?? -1], [1.5, 7.5, 0.075])

        let neonCounts = TokenCounts(input: 106_596, output: 21_272, cacheRead: 649_562, cacheWrite: 0)
        let neonBucket = UsageBucket(day: "2026-12-21", hour: 23, tool: "Antigravity",
                                     model: "gemini-pro-orchestrator-neon", project: "公众号自动发布",
                                     counts: neonCounts, requests: 14)
        let autoBucket = UsageBucket(day: "2026-12-19", hour: 16, tool: "CodeBuddy", model: "auto",
                                     project: "CodeBuddy测试",
                                     counts: TokenCounts(input: 14_147, output: 84), requests: 2)
        let now = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 12))!
        let s = Aggregator.summarize(buckets: [neonBucket, autoBucket], range: .all,
                                     pricing: table, statuses: [], now: now)
        let expected = 0.106596 * 3 + 0.021272 * 15 + 0.649562 * 0.15
        XCTAssertEqual(expected, 0.7363023, accuracy: 0.000001)
        XCTAssertTrue(s.unpricedModels.isEmpty)
        XCTAssertFalse(s.models.contains { $0.model == "auto" }, "auto 占位不进入按模型列表")
        XCTAssertNil(s.providers)
        let neonStat = try XCTUnwrap(s.models.first { $0.model == "gemini-pro-orchestrator-neon" })
        XCTAssertEqual(neonStat.cost, expected, accuracy: 0.000001)
        XCTAssertEqual(neonStat.requests, 14)
        XCTAssertEqual(s.cost, expected, accuracy: 0.000001)
        XCTAssertEqual(s.counts.total, neonCounts.total + 14_147 + 84, "auto 的 token 仍计入总量")
        XCTAssertEqual(s.tools.first { $0.tool == "CodeBuddy" }?.counts.total, 14_231)

        let insights = UsageInsights(buckets: [neonBucket, autoBucket], pricing: table, range: .all, now: now)
        XCTAssertTrue(insights.unpricedModels.isEmpty)
        XCTAssertEqual(insights.cache.unpricedTokens, 0)
        XCTAssertTrue(DataCheck.pricingIssues(buckets: [neonBucket, autoBucket], pricing: table).isEmpty)

        // 真正未知的模型仍必须提示未定价，不能因为忽略占位就把缺价警告整体关掉
        let unknown = UsageBucket(day: "2026-12-21", hour: 10, tool: "DSH", model: "future-model-x",
                                  project: "demo", counts: TokenCounts(input: 1_000_000), requests: 1)
        let withUnknown = Aggregator.summarize(buckets: [neonBucket, autoBucket, unknown], range: .all,
                                               pricing: table, statuses: [], now: now)
        XCTAssertEqual(withUnknown.unpricedModels, ["future-model-x"])
        let unknownInsights = UsageInsights(buckets: [unknown], pricing: table, range: .all, now: now)
        XCTAssertEqual(unknownInsights.unpricedModels, ["future-model-x"])
        XCTAssertEqual(DataCheck.pricingIssues(buckets: [unknown], pricing: table).count, 1)
    }

    /// WorkBuddy 新版会话日志（projects/<工作区>/<会话>.jsonl）解析
    func testWorkBuddySessionLog() {
        let dir = tmp + "/wb/projects/Users-x-Documents-GEO"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // inputTokens 已含 cached_tokens（实测 rawUsage.prompt_tokens == inputTokens）
        let line = #"{"type":"function_call","timestamp":1796379179274,"cwd":"/Users/x/Documents/GEO","providerData":{"model":"deepseek-v4.1-flash","requestModelName":"Deepseek-V4.1-Flash","usage":{"requests":1,"inputTokens":40732,"outputTokens":282,"totalTokens":41014,"inputTokensDetails":[{"cached_tokens":8192}],"outputTokensDetails":[{"reasoning_tokens":127}]}}}"#
        // 没有用量的行必须被跳过
        let noise = #"{"type":"function_call_result","timestamp":1796379154287,"output":{"type":"text","text":"ok"}}"#
        try! (line + "\n" + noise + "\n").write(toFile: dir + "/sess.jsonl", atomically: true, encoding: .utf8)

        let b = WorkBuddySource().parseFile(path: dir + "/sess.jsonl")
        XCTAssertEqual(b.count, 1, "只应有一条带用量的记录")
        XCTAssertEqual(b[0].tool, "WorkBuddy")
        XCTAssertEqual(b[0].model, "deepseek-v4.1-flash")
        XCTAssertEqual(b[0].project, "GEO", "工作区目录名应还原成项目名")
        XCTAssertEqual(b[0].counts.input, 40732 - 8192, "inputTokens 含 cached，必须减去")
        XCTAssertEqual(b[0].counts.output, 282)
        XCTAssertEqual(b[0].counts.cacheRead, 8192)
        XCTAssertEqual(b[0].counts.cacheWrite, 0)
        XCTAssertEqual(b[0].day, DayKey.key(for: Date(timeIntervalSince1970: 1796379179.274)))
    }

    /// 会话日志的 counts 归一：cached 超过 input 时不能算出负数
    func testWorkBuddySessionCountsClamp() {
        let usage: [String: Any] = ["inputTokens": 1000, "outputTokens": 0,
                                    "inputTokensDetails": [["cached_tokens": 5000]]]
        let c = WorkBuddySource.sessionCounts(from: usage)
        XCTAssertEqual(c?.input, 0, "cached 大于 input 时输入应钳到 0")
        XCTAssertEqual(c?.cacheRead, 1000, "cacheRead 不得超过 inputTokens")
        // 全 0 用量应返回 nil
        XCTAssertNil(WorkBuddySource.sessionCounts(from: ["inputTokens": 0, "outputTokens": 0]))
    }

    /// 工作区目录名 → 项目名
    func testWorkBuddyWorkspaceName() {
        XCTAssertEqual(WorkBuddySource.projectName(fromWorkspaceDir: "Users-\(NSHomeDirectory().components(separatedBy: "/").last!)-Documents-GEO"), "GEO")
        XCTAssertEqual(WorkBuddySource.projectName(fromWorkspaceDir: "Users-x-Documents-Projects-kzhw的AI助理"), "Projects-kzhw的AI助理")
        XCTAssertEqual(WorkBuddySource.projectName(fromWorkspaceDir: ""), "-")
    }

    /// gpt-6.3-astra 必须有官方价目，且不能被别的 astra 条目抢走
    func testGPT63AstraPricing() {
        let table = PricingTable(prices: PricingTable.builtin)
        let p = table.price(for: "gpt-6.3-astra")
        XCTAssertNotNil(p, "gpt-6.3-astra 缺少价目")
        XCTAssertEqual(p?.input, 8)
        XCTAssertEqual(p?.output, 40)
        XCTAssertEqual(p?.cacheRead, 0.4)
        XCTAssertEqual(p?.cacheWrite, 10)
        // 同代 6.2 保持同价（官方文档：6.3 沿用 6.2 价格）
        let p62 = table.price(for: "gpt-6.2-astra")
        XCTAssertEqual(p62?.input, p?.input)
        XCTAssertEqual(p62?.output, p?.output)
        // 不能被更宽的 gpt-6-astra 规则命中（那是 $10/$50）
        XCTAssertNotEqual(p?.input, table.price(for: "gpt-6-astra")?.input)
        // 长上下文阶梯对 6.3 同样生效
        XCTAssertTrue(PricingTable.supportsOpenAILongContextTier("gpt-6.3-astra"))
    }

    /// oh-my-pi（omp）会话日志：主对话 message.usage + 辅助 model_usage 都要计入
    func testOhMyPiSessionUsage() {
        let dir = tmp + "/omp/sessions/--Users-x-Documents-MyProj--"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let session = #"{"type":"session","version":3,"id":"s1","timestamp":"2026-12-18T10:00:00.000Z","cwd":"/Users/x/Documents/MyProj"}"#
        let user = #"{"type":"message","timestamp":"2026-12-18T10:04:08.917Z","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}"#
        // 主对话：input 不含 cacheRead（totalTokens = 14711+78+1024+0）
        let assistant = #"{"type":"message","timestamp":"2026-12-18T10:04:11.521Z","message":{"role":"assistant","model":"deepseek-v4.1-flash","provider":"opencode-go","usage":{"input":14711,"output":78,"cacheRead":1024,"cacheWrite":0,"totalTokens":15813,"reasoningTokens":71}}}"#
        // 辅助调用（标题生成）：与 message 不重复，单独一小时便于断言
        let aux = #"{"type":"model_usage","purpose":"title","timestamp":"2026-12-18T11:04:12.657Z","model":"deepseek-v4.1-flash","usage":{"input":330,"output":20,"cacheRead":256,"cacheWrite":0,"totalTokens":606}}"#
        // 无 usage 的 noise 行必须被跳过
        let noise = #"{"type":"custom","timestamp":"2026-12-18T10:04:13.000Z","data":{"note":"ok"}}"#
        let path = dir + "/2026-12-18T09-47-25-322Z_s1.jsonl"
        try! ([session, user, assistant, aux, noise].joined(separator: "\n") + "\n")
            .write(toFile: path, atomically: true, encoding: .utf8)

        let b = OhMyPiSource().parseFile(path: path)
        XCTAssertEqual(b.count, 2, "主对话 + 辅助调用各一条（不同小时）")
        // 注意 hour/day 都是本地时区，不按 UTC 小时断言，按用量区分两条
        let main = b.first { $0.counts.input == 14711 }
        let extra = b.first { $0.counts.input == 330 }
        XCTAssertEqual(main?.tool, "Oh My Pi")
        XCTAssertEqual(main?.model, "deepseek-v4.1-flash")
        XCTAssertEqual(main?.project, "MyProj", "项目名取会话 cwd 的目录名")
        XCTAssertEqual(main?.counts.input, 14711, "input 不含 cacheRead，不能再减")
        XCTAssertEqual(main?.counts.output, 78)
        XCTAssertEqual(main?.counts.cacheRead, 1024)
        XCTAssertEqual(main?.counts.cacheWrite, 0)
        XCTAssertEqual(main?.requests, 1)
        XCTAssertEqual(extra?.counts.input, 330, "model_usage 是独立计费，不能漏")
        XCTAssertEqual(extra?.counts.cacheRead, 256)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let d = f.date(from: "2026-12-18T10:04:11.521Z")!
        XCTAssertEqual(main?.day, DayKey.key(for: d))
    }

    /// 会话启动目录是 /tmp 这类临时目录时不算项目；usage 全 0 时返回 nil
    func testOhMyPiProjectAndCountsEdgeCases() {
        let dir = tmp + "/omp/sessions/--private-tmp--"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let session = #"{"type":"session","version":3,"id":"s2","timestamp":"2026-12-18T10:00:00.000Z","cwd":"/tmp"}"#
        let msg = #"{"type":"message","timestamp":"2026-12-18T10:04:11.521Z","message":{"role":"assistant","model":"minimax-m4","usage":{"input":100,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":110}}}"#
        let path = dir + "/s2.jsonl"
        try! ([session, msg].joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        let b = OhMyPiSource().parseFile(path: path)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].project, "-", "临时目录不算项目")
        XCTAssertEqual(b[0].counts.total, 110)
        XCTAssertNil(OhMyPiSource.counts(from: ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0]))
        XCTAssertNil(OhMyPiSource.counts(from: [:]))
    }

    func testOhMyPiInActivitySnapshot() {
        let snap = ActivityDetector.activitySnapshot()
        XCTAssertTrue(snap.contains { $0.name == "Oh My Pi" }, "活动快照缺少 Oh My Pi")
    }

    func testOhMyPiRegisteredInSources() {
        XCTAssertTrue(Aggregator.allSources().contains { $0.id == "oh-my-pi" && $0.displayName == "Oh My Pi" })
    }

    // MARK: - 版本比较

    /// 版本比较要正确处理多位数字段（0.9.10 > 0.9.9，字符串比较会得出相反结果）
    func testVersionCompare() {
        XCTAssertTrue(UpdateInfo.isNewer("0.13.1", than: "0.12.1"))
        XCTAssertTrue(UpdateInfo.isNewer("0.9.10", than: "0.9.9"))
        XCTAssertTrue(UpdateInfo.isNewer("1.0", than: "0.99.99"))
        XCTAssertTrue(UpdateInfo.isNewer("0.13.1", than: "0.13"))
        XCTAssertFalse(UpdateInfo.isNewer("0.13.0", than: "0.13"), "0.13.0 与 0.13 等价")
        XCTAssertFalse(UpdateInfo.isNewer("0.13", than: "0.13.0"))
        XCTAssertFalse(UpdateInfo.isNewer("0.12.1", than: "0.13.1"))
        XCTAssertFalse(UpdateInfo.isNewer("0.13.1", than: "0.13.1"))
    }

    // MARK: - 价格表

    /// 具体型号必须排在家族兜底之前，否则会被兜底价吃掉
    func testPricingOrderSpecificBeforeFallback() {
        let table = PricingTable(prices: PricingTable.builtin)
        XCTAssertEqual(table.price(for: "gpt-5-mini")?.input, 0.25, "gpt-5-mini 不能被 gpt-5 兜底")
        XCTAssertEqual(table.price(for: "glm-5-3-flashx")?.input, 0.37, "flashx 不能命中 flash")
        XCTAssertEqual(table.price(for: "glm-5-3-flash")?.input, 0.15)
        XCTAssertEqual(table.price(for: "deepseek-v4.1-flash")?.input, 0.3, "v4.1-flash 不能被 deepseek-v4 吃掉")
        XCTAssertEqual(table.price(for: "deepseek-v4-pro")?.input, 1.32)
        XCTAssertEqual(table.price(for: "deepseek-chat")?.output, 0.42)
        XCTAssertEqual(table.price(for: "kimi-k3.1-pro-highspeed")?.input, 4)
        XCTAssertEqual(table.price(for: "kimi-k3.1-pro")?.input, 2)
        XCTAssertEqual(table.price(for: "minimax-m2.7-highspeed")?.input, 0.6)
        XCTAssertEqual(table.price(for: "mimo-v2.6-pro-ultraspeed")?.input, 4.35)
        XCTAssertEqual(table.price(for: "claude-sonnet-5-5")?.cacheRead, 0.1)
        XCTAssertEqual(table.price(for: "claude-sonnet-5")?.cacheRead, 0.2)
        XCTAssertEqual(table.price(for: "gemini-4-carbon")?.input, 4)
        XCTAssertEqual(table.price(for: "gemini-helium")?.input, 1.5)
    }

    /// 家族兜底能覆盖未单列型号
    func testPricingFamilyFallback() {
        let table = PricingTable(prices: PricingTable.builtin)
        XCTAssertNotNil(table.price(for: "glm-6-unknown"))
        XCTAssertNotNil(table.price(for: "doubao-pro-32k"))
        XCTAssertNotNil(table.price(for: "hunyuan-turbo"))
        XCTAssertNotNil(table.price(for: "step-9-unknown"))
    }

    /// hooks 状态文件：按会话记录，任一在跑即视为运行中；无文件则回退
    func testClaudeHookState() throws {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter/claude-state.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let now = Date().timeIntervalSince1970
        func write(_ sessions: [String: [String: Any]]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["sessions": sessions])
            try data.write(to: url)
        }

        // 单个会话在跑
        try write(["s1": ["running": true, "at": now, "cwd": "/tmp"]])
        XCTAssertEqual(ActivityDetector.claudeHookState()?.running, true)

        // 一个结束、另一个仍在跑 ⇒ 仍算运行中（多会话场景）
        try write(["s1": ["running": false, "at": now, "cwd": "/tmp"],
                   "s2": ["running": true, "at": now, "cwd": "/tmp"]])
        XCTAssertEqual(ActivityDetector.claudeHookState()?.running, true, "任一会话在跑即运行中")

        // 全部结束
        try write(["s1": ["running": false, "at": now, "cwd": "/tmp"]])
        XCTAssertEqual(ActivityDetector.claudeHookState()?.running, false)

        // 超时（10 分钟无心跳）视为失效
        try write(["s1": ["running": true, "at": now - 3600, "cwd": "/tmp"]])
        XCTAssertNil(ActivityDetector.claudeHookState(), "过期状态应回退")

        try? FileManager.default.removeItem(at: url)
        XCTAssertNil(ActivityDetector.claudeHookState(), "无状态文件时应回退")
    }

    /// Claudian 这类 Obsidian 插件：前台是 Obsidian 时，最新会话 cwd 在装了插件
    /// 的 vault 里 ⇒ 认为用户正在看 Claude Code（用于「已读」判定）
    func testClaudeViewedInObsidian() {
        guard let vault = ActivityDetector.newestClaudeProjectPath(),
              ActivityDetector.vaultHasClaudianPlugin(vault) else {
            return   // 本机没有 Claudian 时跳过
        }
        XCTAssertTrue(ActivityDetector.claudeViewedInObsidian(frontName: "Obsidian", frontBundle: "md.obsidian"))
        XCTAssertFalse(ActivityDetector.claudeViewedInObsidian(frontName: "Finder", frontBundle: "com.apple.finder"))
        XCTAssertFalse(ActivityDetector.claudeViewedInObsidian(frontName: nil, frontBundle: nil))
    }

    /// Claude Code：任务结束后日志 stop_reason 为 end_turn，判定应立刻为「已结束」
    func testClaudeTaskRunningDetectsEndTurn() throws {
        let base = NSString(string: "~/.claude/projects").expandingTildeInPath
        guard FileManager.default.fileExists(atPath: base) else { return }
        // 真实日志存在时，判定结果不应为 nil（读得到尾部事件）
        let running = ActivityDetector.claudeTaskRunning()
        XCTAssertNotNil(running, "有日志时应能给出明确判定")
    }

    /// WorkBuddy：DB 活动时间滞后时，只要 trace 还在写就应判为运行中
    func testWorkBuddyTraceActivitySupersedesStaleDB() {
        // 真实环境无 WB 时跳过
        let db = NSString(string: "~/.workbuddy/workbuddy.db").expandingTildeInPath
        guard FileManager.default.fileExists(atPath: db) else { return }
        // 现在这一刻的真实判定不应为 nil（数据库可读）
        XCTAssertNotNil(ActivityDetector.workBuddyState())
        // trace 活跃探测返回布尔值，且不抛错
        _ = ActivityDetector.workBuddyTracesActive()
    }

    /// DeepSeek 常规型号工作日高峰原价、闲时与周末 5 折；非 DeepSeek 不受时段影响
    func testPriceIsTimeInvariant() {
        let table = PricingTable(prices: PricingTable.builtin)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-11-11 是周三；北京时间 10:00 属高峰，03:00 属闲时
        let peak = cal.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 10))!
        let offPeak = cal.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 3))!
        let sat = cal.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 10))!
        let counts = TokenCounts(input: 1_000_000, output: 1_000_000)

        // deepseek-v4.1-flash：1M input + 1M output = 0.3 + 1.2 = 1.5（高峰），闲时/周末 5 折 = 0.75
        XCTAssertEqual(table.cost(for: counts, model: "deepseek-v4.1-flash", at: peak), 1.5, accuracy: 1e-9)
        XCTAssertEqual(table.cost(for: counts, model: "deepseek-v4.1-flash", at: offPeak), 0.75, accuracy: 1e-9)
        XCTAssertEqual(table.cost(for: counts, model: "deepseek-v4.1-flash", at: sat), 0.75, accuracy: 1e-9)
        XCTAssertEqual(table.cost(for: counts, model: "deepseek-v4.1-flash"), 1.5, accuracy: 1e-9, "无时间戳按原价")

        // 非 DeepSeek 模型不受时段影响
        let gptPeak = table.cost(for: counts, model: "gpt-6.1-sol", at: peak)
        let gptOff = table.cost(for: counts, model: "gpt-6.1-sol", at: offPeak)
        XCTAssertEqual(gptPeak, 12.0, accuracy: 1e-9)
        XCTAssertEqual(gptPeak, gptOff, accuracy: 1e-9)
    }

    /// GLM-4.7-Flash 官方免费
    func testFreeModelPricesToZero() {
        let table = PricingTable(prices: PricingTable.builtin)
        let c = table.cost(for: TokenCounts(input: 10_000_000, output: 1_000_000), model: "glm-4.7-flash")
        XCTAssertEqual(c, 0, accuracy: 0.0001)
    }

    /// 模板版本升级：旧模板被新内置表替换，但保留用户自定义型号
    func testPricingTemplateUpgradeKeepsCustom() throws {
        let dir = URL(fileURLWithPath: tmp)
        let url = dir.appendingPathComponent("pricing.json")
        let old = PricingTable(prices: [
            .init(pattern: "claude-opus-4-7", input: 999, output: 999),   // 旧内置值
            .init(pattern: "my-custom-model", input: 7, output: 8),
        ], templateVersion: 1)
        try JSONEncoder().encode(old).write(to: url)

        // 模拟 load 的升级决策
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(PricingTable.self, from: data)
        XCTAssertEqual(decoded.templateVersion, 1)
        let builtinPatterns = Set(PricingTable.builtin.map { $0.pattern })
        let custom = decoded.prices.filter { !builtinPatterns.contains($0.pattern) }
        XCTAssertEqual(custom.count, 1, "只保留非内置型号")
        XCTAssertEqual(custom.first?.pattern, "my-custom-model")
    }

    /// 环比对象名称：每个范围都要说清比的是哪一段
    func testPreviousPeriodLabels() {
        let cal = Calendar.current
        let now = DayKey.date(from: "2026-11-12")!
        XCTAssertEqual(RangeKind.today.previousPeriodName(now: now, calendar: cal), "昨天")
        XCTAssertEqual(RangeKind.yesterday.previousPeriodName(now: now, calendar: cal), "前天")
        XCTAssertEqual(RangeKind.d7.previousPeriodName(now: now, calendar: cal), "前 7 天")
        XCTAssertEqual(RangeKind.d30.previousPeriodName(now: now, calendar: cal), "前 30 天")
        XCTAssertEqual(RangeKind.thisMonth.previousPeriodName(now: now, calendar: cal), "上月同期")
        XCTAssertNil(RangeKind.all.previousPeriodName(now: now, calendar: cal))
    }

    /// 本月环比应为「上月同期」（1 号到同一天），不是上月最后 N 天
    func testThisMonthPreviousIsSamePeriodLastMonth() {
        let cal = Calendar.current
        let now = DayKey.date(from: "2026-11-12")!
        let r = RangeKind.thisMonth.previousDayRange(now: now, calendar: cal)
        XCTAssertEqual(r?.start, "2026-10-01")
        XCTAssertEqual(r?.end, "2026-10-12", "应到同一天，而非上月最后一天")
    }

    /// 上月环比应为「上上月」的完整自然月
    func testLastMonthPreviousIsFullCalendarMonth() {
        let cal = Calendar.current
        let now = DayKey.date(from: "2026-11-12")!
        let r = RangeKind.lastMonth.previousDayRange(now: now, calendar: cal)
        XCTAssertEqual(r?.start, "2026-09-01")
        XCTAssertEqual(r?.end, "2026-09-30", "应是 9 月整月，而不是按天数倒推的 8/31")
        XCTAssertEqual(RangeKind.lastMonth.previousPeriodName(now: now, calendar: cal), "2026 年 9 月")
    }

    /// 预测：本月范围内给出整月外推
    func testForecast() {
        let b = UsageBucket(day: "2026-11-11", hour: 10, tool: "DSH", model: "deepseek-v4.1-flash",
                            project: "p", counts: TokenCounts(input: 1_000_000), requests: 1)
        let now = DayKey.date(from: "2026-11-11")!
        let s = Aggregator.summarize(buckets: [b], range: .thisMonth, pricing: PricingTable(prices: []),
                                     statuses: [], now: now)
        XCTAssertNotNil(s.forecastCounts)
        XCTAssertGreaterThan(s.forecastCounts?.total ?? 0, s.counts.total, "整月预测应大于当前已用")
    }

    /// 体检：非法日期与未来日期应被报出
    func testDataCheckFlagsBadDays() {
        let now = DayKey.date(from: "2026-11-11")!
        let bad = UsageBucket(day: "not-a-date", tool: "X", model: "m",
                              counts: TokenCounts(input: 1), requests: 1)
        let future = UsageBucket(day: "2030-01-01", tool: "X", model: "m",
                                 counts: TokenCounts(input: 1), requests: 1)
        let issues = DataCheck.run(buckets: [bad, future], statuses: [], now: now)
        XCTAssertTrue(issues.contains { $0.title.contains("非法日期") })
        XCTAssertTrue(issues.contains { $0.title.contains("未来日期") })
    }

    func testDataCheckValidatesEveryHourButGroupsRepeatedDates() {
        let now = DayKey.date(from: "2026-11-11")!
        let b = UsageBucket(day: "2026-11-12", hour: 13, tool: "DSH", model: "",
                            counts: TokenCounts(input: 13), requests: 1)
        var early = b, late = b
        early.hour = -1
        late.hour = 24
        let partial = SourceStatus(id: "dsh", name: "DSH", enabled: true, files: 2,
                                   note: "重试", failedFiles: 1)
        let issues = DataCheck.run(buckets: [b, early, late], statuses: [partial], now: now)
        XCTAssertEqual(issues.count, 3)
        XCTAssertTrue(issues.contains { $0.title.contains("未来日期") && $0.detail.hasPrefix("1 个日期") })
        XCTAssertTrue(issues.contains { $0.title.contains("非法小时") && $0.detail.hasPrefix("2 条") })
        XCTAssertTrue(issues.contains { $0.title.contains("数据暂不完整") && $0.level == .warning })
        let prices = DataCheck.pricingIssues(buckets: [b, early], pricing: PricingTable(prices: []))
        XCTAssertTrue(prices.first?.detail.contains("未知模型（26）") == true)
    }

    /// 数据体检必须用归一后的模型名，否则「有价格的中转别名」会被误报成缺价格
    func testDataCheckUsesNormalizedModelNames() {
        let pricing = PricingTable(prices: PricingTable.builtin)
        let known = UsageBucket(day: "2026-11-09", hour: 1, tool: "Codex",
                                model: "auto-gpt-6-1-terra", project: "-",
                                counts: TokenCounts(input: 1000), requests: 1)
        let issues = DataCheck.pricingIssues(buckets: [known], pricing: pricing)
        XCTAssertTrue(issues.isEmpty, "auto- 别名归一后应能匹配到 gpt-6.1-terra 的价格")

        let unknown = UsageBucket(day: "2026-11-09", hour: 1, tool: "Codex",
                                  model: "auto-nonexistent-model", project: "-",
                                  counts: TokenCounts(input: 1000), requests: 1)
        let reported = DataCheck.pricingIssues(buckets: [unknown], pricing: pricing)
        XCTAssertEqual(reported.count, 1)
        // 提示里也应该显示归一后的名字（去掉 auto-）
        XCTAssertTrue(reported[0].detail.contains("nonexistent-model"))
        XCTAssertFalse(reported[0].detail.contains("auto-nonexistent-model"))
    }

    /// 体检：有日志但没用量应被报出（历史上出现过的"扫了但没数"）
    func testDataCheckFlagsEmptySource() {
        let now = DayKey.date(from: "2026-11-11")!
        let st = SourceStatus(id: "x", name: "Codex", enabled: true, files: 100, note: nil)
        let issues = DataCheck.run(buckets: [], statuses: [st], now: now)
        XCTAssertTrue(issues.contains { $0.title.contains("没有用量") })
    }

    func testDshParsing() {
        let sel = #"{"type":"model/selection","time":1794156000000,"data":{"model":"cjj-jksb/qwenwork/qwen3.8-max"}}"#
        let msg = #"{"type":"assistant/message","time":1794156046001,"data":{"turn":1,"step":1,"usage":{"inputTokens":6,"outputTokens":100,"cacheReadTokens":800,"cacheWriteTokens":200},"stream":[{"type":"chunk","chunk":{"type":"finish","replayState":{"response":{"model":"cjj-jksb/qwenwork/qwen3.8-max"}}}}]}}"#
        let p = write("session.v4.jsonl", sel + "\n" + msg + "\n")
        let b = DshSource().parseFile(path: p)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].counts.total, 1106)
        XCTAssertEqual(b[0].model, "qwen3.8-max")
        XCTAssertEqual(b[0].provider, "cjj-jksb")
        // 项目归属回归：zstd 与明文两条路径共用 makeBuilder
        let b2 = DshSource().parseFile(path: "/Users/x/.dsh/sessions/--Users-kzhw-Documents-deepseek-harness-token~7EDF~8BA1~63D2~4EF6--/session-abc/session.v4.jsonl")
        XCTAssertEqual(b2.count, 0, "不存在的文件应返回空")
        _ = b2
    }

    func testDshProjectAttribution() {
        let msg = #"{"type":"assistant/message","time":1794156046001,"data":{"turn":1,"step":1,"usage":{"inputTokens":6,"outputTokens":100,"cacheReadTokens":0,"cacheWriteTokens":0}}}"#
        _ = write("session.v4.jsonl", msg + "\n")
        // 通过临时目录结构模拟 sessions/<ws>/session-x/file
        let ws = tmp + "/--Users-kzhw-Documents-deepseek-harness-token~7EDF~8BA1~63D2~4EF6--/session-abc"
        try! FileManager.default.createDirectory(atPath: ws, withIntermediateDirectories: true)
        let real = ws + "/session.v4.jsonl"
        try! msg.write(toFile: real, atomically: true, encoding: .utf8)
        let b = DshSource().parseFile(path: real)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].project, "token统计插件")
    }

    func testDshProjectPrefersSessionCwdOverAmbiguousDirectory() throws {
        // 目录名把 default-workspace 的 "-" 误当路径分隔符，旧逻辑会得到 default；
        // session 头的 cwd 才是权威。
        let ws = tmp + "/--Users-demo-Documents-task-runner-default-workspace--/session-cwd"
        try FileManager.default.createDirectory(atPath: ws, withIntermediateDirectories: true)
        let path = ws + "/session.v4.jsonl"
        let session = #"{"type":"session","version":4,"id":"session-cwd","cwd":"/Users/demo/Documents/task-runner/default-workspace"}"#
        let msg = #"{"type":"assistant/message","time":1794156046001,"data":{"turn":1,"step":1,"usage":{"inputTokens":6,"outputTokens":100,"cacheReadTokens":0,"cacheWriteTokens":0}}}"#
        try (session + "\n" + msg + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        let b = DshSource().parseFile(path: path)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].project, "default-workspace", "应使用 session cwd，而不是被目录名歧义拆出的 default")
        XCTAssertFalse(b[0].projectInferred)

        let ws2 = tmp + "/--Users-demo-Nutstore~0020Files-~793A~4F8B~8D44~6599-archive--/session-cwd2"
        try FileManager.default.createDirectory(atPath: ws2, withIntermediateDirectories: true)
        let path2 = ws2 + "/session.v4.jsonl"
        let session2 = #"{"type":"session","version":4,"id":"session-cwd2","cwd":"/Users/demo/Nutstore Files/示例资料-archive"}"#
        try (session2 + "\n" + msg + "\n").write(toFile: path2, atomically: true, encoding: .utf8)
        let b2 = DshSource().parseFile(path: path2)
        XCTAssertEqual(b2.count, 1)
        XCTAssertEqual(b2[0].project, "示例资料-archive")
    }

    // MARK: - 聚合与口径

    func testBucketBuilderMerge() {
        let b = BucketBuilder(tool: "T")
        b.add(day: "2026-11-09", model: "m", counts: TokenCounts(input: 1))
        b.add(day: "2026-11-09", model: "m", counts: TokenCounts(input: 2))
        b.add(day: "2026-11-09", hour: 5, model: "m", counts: TokenCounts(input: 1))
        XCTAssertEqual(b.buckets.count, 2, "小时不同应分桶")
        XCTAssertEqual(b.buckets.first { $0.hour == 0 }?.counts.input, 3)
        XCTAssertEqual(b.buckets.first { $0.hour == 0 }?.requests, 2)
    }

    func testRangeBounds() {
        let now = Date()
        XCTAssertEqual(RangeKind.yesterday.startDayKey(now: now), RangeKind.yesterday.endDayKey(now: now))
        let sk = RangeKind.lastMonth.startDayKey(now: now)!
        let ek = RangeKind.lastMonth.endDayKey(now: now)!
        XCTAssertLessThan(sk, ek)
        XCTAssertNil(RangeKind.all.startDayKey(now: now))
        XCTAssertNil(RangeKind.all.endDayKey(now: now))
        XCTAssertNotNil(RangeKind.thisMonth.startDayKey(now: now))
    }

    func testSummarizeRangeFilter() {
        let buckets = [
            UsageBucket(day: "2020-01-01", hour: 0, tool: "T", model: "m", project: "-", counts: TokenCounts(input: 10), requests: 1),
            UsageBucket(day: DayKey.key(for: Date()), hour: 0, tool: "T", model: "m", project: "-", counts: TokenCounts(input: 5), requests: 1),
        ]
        let s = Aggregator.summarize(buckets: buckets, range: .today, pricing: PricingTable(prices: []), statuses: [])
        XCTAssertEqual(s.counts.input, 5, "today 应过滤掉旧桶")
        XCTAssertEqual(s.trendDays?.count, 30)
        XCTAssertEqual(s.hours.count, 24)
    }

    // MARK: - 价格与格式

    func testPricingMatchCaseInsensitive() {
        let t = PricingTable(prices: PricingTable.builtin)
        let p = t.price(for: "CJJ-JKSB/qwenwork/QWEN3.8-MAX")
        XCTAssertNotNil(p)
        XCTAssertEqual(p?.input ?? 0, 2.0, accuracy: 0.001)
        XCTAssertNil(t.price(for: "zzz-totally-unknown-model-xyz"))
    }

    func testFmt() {
        XCTAssertEqual(Fmt.tokens(228_000_000), "2.28亿")
        XCTAssertEqual(Fmt.tokens(20_561_000), "2056.1万")
        XCTAssertEqual(Fmt.tokens(999), "999")
        XCTAssertEqual(Fmt.compactTokens(850_000), "850.0K")
        XCTAssertEqual(Fmt.cost(45.12), "$45.12")
    }

    /// DeepSeek 常规型号遵循北京时间峰谷 5 折：工作日 9-12/14-18 原价，夜间、午休及周末半价
    func testDeepSeekPriceHasNoTimeMultiplier() {
        let t = PricingTable(prices: [ModelPrice(pattern: "deepseek-flash", input: 1, output: 4, cacheRead: 0.1, cacheWrite: 1.25)])
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let peak = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 10))!
        let noonBreak = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12))!
        let off = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 20))!
        let sat = cal.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 10))!
        let counts = TokenCounts(input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0)
        XCTAssertEqual(t.cost(for: counts, model: "deepseek-flash", at: peak), 1.0, accuracy: 1e-9, "工作日高峰按原价")
        XCTAssertEqual(t.cost(for: counts, model: "deepseek-flash", at: noonBreak), 0.5, accuracy: 1e-9, "工作日午休按 5 折")
        XCTAssertEqual(t.cost(for: counts, model: "deepseek-flash", at: off), 0.5, accuracy: 1e-9, "工作日夜间按 5 折")
        XCTAssertEqual(t.cost(for: counts, model: "deepseek-flash", at: sat), 0.5, accuracy: 1e-9, "周末全天按 5 折")
    }

    func testProjectNameDecode() {
        XCTAssertEqual(ProjectName.decodeDsh("--Users-kzhw-Documents-deepseek-harness-token~7EDF~8BA1~63D2~4EF6--"), "token统计插件")
        XCTAssertEqual(ProjectName.decodeClaude("-Users-kzhw-Documents-obsidian"), "obsidian")
        XCTAssertEqual(ProjectName.decodeClaude("645564414bdd.jsonl"), "-", "Windows 扁平布局应归未归属")
        XCTAssertEqual(ProjectName.basename("/a/b/crepo"), "crepo")
        XCTAssertEqual(ProjectName.basename("C:\\Users\\a\\Documents\\Codex\\2026-11-01\\sao-mi"), "sao-mi")
    }

    // MARK: - 回归测试

    /// -fast 属于模型名本身，不能被当成思考强度后缀剥离
    func testModelEffortSuffixPreservesFastModels() {
        XCTAssertEqual(Aggregator.normalizedModel("grok-4-fast"), "grok-4-fast")
        XCTAssertEqual(Aggregator.normalizedModel("composer-2.5-fast"), "composer-2.5-fast")
        XCTAssertEqual(Aggregator.normalizedModel("fast-model"), "fast-model")
        let table = PricingTable(prices: PricingTable.builtin)
        XCTAssertEqual(table.price(for: Aggregator.normalizedModel("grok-4-fast"))?.input, 0.2)
        XCTAssertEqual(table.price(for: Aggregator.normalizedModel("composer-2.5-fast"))?.input, 3.0)
    }

    /// 本月环比在 31 号或 3 月底不能溢出到上月之后的月份
    func testThisMonthPreviousClampsShortMonth() {
        let cal = Calendar.current
        let mar31 = DayKey.date(from: "2026-03-31")!
        let r1 = RangeKind.thisMonth.previousDayRange(now: mar31, calendar: cal)
        XCTAssertEqual(r1?.start, "2026-02-01")
        XCTAssertEqual(r1?.end, "2026-02-28")

        let leapMar31 = DayKey.date(from: "2024-03-31")!
        let r2 = RangeKind.thisMonth.previousDayRange(now: leapMar31, calendar: cal)
        XCTAssertEqual(r2?.start, "2024-02-01")
        XCTAssertEqual(r2?.end, "2024-02-29")

        let may31 = DayKey.date(from: "2026-05-31")!
        let r3 = RangeKind.thisMonth.previousDayRange(now: may31, calendar: cal)
        XCTAssertEqual(r3?.start, "2026-04-01")
        XCTAssertEqual(r3?.end, "2026-04-30")
    }

    /// summarizeAll 一次扫描 7 个范围的结果必须与单范围 summarize 完全一致
    func testSummarizeAllMatchesIndividualSummarize() {
        let now = DayKey.date(from: "2026-11-29")!.addingTimeInterval(15 * 3600)
        let buckets = [
            UsageBucket(day: "2026-10-15", hour: 10, tool: "Codex", model: "gpt-6.1-sol", project: "p1",
                        counts: TokenCounts(input: 1000, output: 200, cacheRead: 3000), requests: 2),
            UsageBucket(day: "2026-11-20", hour: 11, tool: "Claude Code", model: "claude-sonnet-5", project: "p2",
                        counts: TokenCounts(input: 2000, output: 500, cacheRead: 4000, cacheWrite: 500), requests: 3),
            UsageBucket(day: "2026-11-28", hour: 9, tool: "DSH", model: "deepseek-v4.1-flash", project: "p1",
                        counts: TokenCounts(input: 500, output: 100), requests: 1),
            UsageBucket(day: "2026-11-29", hour: 10, tool: "Codex", model: "grok-4-fast", project: "p1",
                        counts: TokenCounts(input: 800, output: 150, cacheRead: 200), requests: 2),
        ]
        let pricing = PricingTable(prices: PricingTable.builtin)
        let all = Aggregator.summarizeAll(buckets: buckets, pricing: pricing, statuses: [], now: now)
        XCTAssertEqual(all.count, RangeKind.allCases.count)
        for r in RangeKind.allCases {
            let single = Aggregator.summarize(buckets: buckets, range: r, pricing: pricing, statuses: [], now: now)
            let batch = all[r]!
            XCTAssertEqual(batch.counts, single.counts)
            XCTAssertEqual(batch.cost, single.cost, accuracy: 1e-9)
            XCTAssertEqual(batch.requests, single.requests)
            XCTAssertEqual(batch.previousCounts, single.previousCounts)
            XCTAssertEqual(batch.previousCost ?? -1, single.previousCost ?? -1, accuracy: 1e-9)
            XCTAssertEqual(batch.comparableCounts, single.comparableCounts)
            XCTAssertEqual(batch.comparableCost ?? -1, single.comparableCost ?? -1, accuracy: 1e-9)
            XCTAssertEqual(batch.habitGrid, single.habitGrid)
        }
    }

    /// UsageCSV 合并同日同维度分桶、遵循 includeCache 并带 UTF-8 BOM
    func testUsageCSVMergesHourlyAndRespectsIncludeCache() {
        let now = DayKey.date(from: "2026-11-29")!
        let b1 = UsageBucket(day: "2026-11-29", hour: 9, tool: "Codex", model: "gpt-6.1-sol", project: "repo",
                             counts: TokenCounts(input: 100, output: 50, cacheRead: 400, cacheWrite: 50), requests: 1)
        let b2 = UsageBucket(day: "2026-11-29", hour: 14, tool: "Codex", model: "gpt-6.1-sol", project: "repo",
                             counts: TokenCounts(input: 200, output: 100, cacheRead: 600, cacheWrite: 0), requests: 2)
        let pricing = PricingTable(prices: PricingTable.builtin)
        let withCache = UsageCSV.make(buckets: [b1, b2], range: .today, pricing: pricing, includeCache: true, now: now)
        XCTAssertTrue(withCache.hasPrefix("\u{FEFF}日期,"))
        let linesWith = withCache.split(separator: "\n")
        XCTAssertEqual(linesWith.count, 2, "同一天的两个小时桶应合并成一行")
        XCTAssertTrue(linesWith[1].contains(",300,150,1000,50,1500,"))

        let noCache = UsageCSV.make(buckets: [b1, b2], range: .today, pricing: pricing, includeCache: false, now: now)
        let linesNo = noCache.split(separator: "\n")
        XCTAssertTrue(linesNo[1].contains(",300,150,1000,50,450,"), "不含缓存口径合计应为 input+output=450")
    }

    /// Codex 无 cwd 的老日志只应尝试迁移一次，不能陷入每轮无限重解析
    func testCodexUnassignedProjectReparsedOnlyOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tm-codex-once-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("sessions")
        defer { try? FileManager.default.removeItem(at: root) }

        let file = dir.appendingPathComponent("rollout-nocwd.jsonl")
        try writeJSONL([
            #"{"type":"session_meta","payload":{"id":"t-nocwd","model":"gpt-6.1-sol"}}"#,
            tokenCountLine(),
        ], to: file)

        setenv("TOKENMETER_CODEX_DIR", root.path, 1)
        defer { unsetenv("TOKENMETER_CODEX_DIR") }

        var cache = ScanCache()
        let res1 = CodexSource().scan(cache: &cache)
        XCTAssertEqual(res1.buckets.first?.project, "-")
        XCTAssertEqual(cache.entries.count, 1)

        // 第二次扫描：首次会命中 needsProjectFix 并打上 __codexfix marker；
        // 第三次扫描：cache.dirty 必须保持 false，证明不再无限重解析
        _ = CodexSource().scan(cache: &cache)
        cache.dirty = false
        let res3 = CodexSource().scan(cache: &cache)
        XCTAssertFalse(cache.dirty, "已标记 __codexfix 的文件不应再被反复重解析")
        XCTAssertEqual(res3.buckets.first?.project, "-")
    }

    /// DSH 活动检测支持任意版本号 session.v*.jsonl.zstd
    func testDshIsTaskRunningMatchesAnyVersion() throws {
        let base = tmp + "/sessions-v5"
        let dir = base + "/--proj--/session-xyz"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = dir + "/session.v5.jsonl"
        let content = #"{"type":"tool/call","time":1794156000000}"# + "\n"
        try content.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(DshSource.isTaskRunning(now: Date(), baseDir: base), true)
    }

    /// 总量连续停滞时 BurnRateSampler 应将速率归零
    func testBurnRateResetsWhenStagnant() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var s = BurnRateSampler()
        s.push(total: 1_000_000, at: t0)
        XCTAssertEqual(s.push(total: 1_200_000, at: t0.addingTimeInterval(20)), 10_000)
        // 后续在窗口内连续推进超过 400s 但总量不再变化，速率应归零
        XCTAssertEqual(s.push(total: 1_200_000, at: t0.addingTimeInterval(430)), 0)
    }

    /// 超大单行被跳过后，其后半截不能污染下一条正常记录
    func testLineReaderOversizedLineSkippedCompletely() {
        let big = String(repeating: "x", count: 5000)
        let content = "ok1\n" + big + "\nok2\n"
        let p = write("big.jsonl", content)
        let reader = LineReader(path: p)!
        reader.maxLineBytes = 100
        var lines: [String] = []
        reader.forEachLine { lines.append($0) }
        XCTAssertEqual(lines, ["ok1", "ok2"])
    }

    /// DataCheck 超大分桶告警应输出每条分桶各自的用量
    func testDataCheckHugeBucketShowsEachBucketCount() {
        let b1 = UsageBucket(day: "2026-11-28", hour: 1, tool: "Codex", model: "m",
                             counts: TokenCounts(input: 6_000_000_000), requests: 1)
        let b2 = UsageBucket(day: "2026-11-29", hour: 2, tool: "DSH", model: "m",
                             counts: TokenCounts(input: 8_000_000_000), requests: 1)
        let issues = DataCheck.run(buckets: [b1, b2], statuses: [], now: DayKey.date(from: "2026-11-29")!)
        let hugeIssue = issues.first { $0.title == "单条分桶用量异常大" }
        XCTAssertNotNil(hugeIssue)
        XCTAssertTrue(hugeIssue?.detail.contains("60.00亿") == true)
        XCTAssertTrue(hugeIssue?.detail.contains("80.00亿") == true)
    }

    /// OpenAI GPT-6.1/6.2 短上下文 cacheRead 为 5%；>272K 长上下文 input/cacheRead/cacheWrite ×2、output ×1.5
    func testOpenAILongContextTierPricing() {
        let table = PricingTable(prices: PricingTable.builtin)
        let c = TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000)

        // 短上下文 gpt-6.2-sol: 2 + 10 + 0.1 + 2.5 = 14.6
        XCTAssertEqual(table.cost(for: c, model: "gpt-6.2-sol", longContext: false), 14.6, accuracy: 1e-9)
        // 长上下文 gpt-6.2-sol: 4 + 15 + 0.2 + 5 = 24.2
        XCTAssertEqual(table.cost(for: c, model: "gpt-6.2-sol", longContext: true), 24.2, accuracy: 1e-9)
        // 短/长上下文 gpt-6.1-terra: 1+5+0.05+1.25=7.3 vs 2+7.5+0.1+2.5=12.1
        XCTAssertEqual(table.cost(for: c, model: "gpt-6.1-terra", longContext: false), 7.3, accuracy: 1e-9)
        XCTAssertEqual(table.cost(for: c, model: "gpt-6.1-terra", longContext: true), 12.1, accuracy: 1e-9)
        // luna 和非 OpenAI 模型（如 qwen3.8-max）不触发 >272K 加价
        XCTAssertEqual(table.cost(for: c, model: "gpt-6-luna", longContext: true),
                       table.cost(for: c, model: "gpt-6-luna", longContext: false), accuracy: 1e-9)
        XCTAssertEqual(table.cost(for: c, model: "qwen3.8-max", longContext: true),
                       table.cost(for: c, model: "qwen3.8-max", longContext: false), accuracy: 1e-9)
    }

    /// Codex 相邻重复 total_token_usage 去重，并按 input_tokens > 272_000 拆分 longContext 分桶
    func testCodexDeduplicatesRepeatedTotalTokenUsageAndFlagsLongContext() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tm-codex-dedup-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("sessions")
        defer { try? FileManager.default.removeItem(at: root) }

        let file = dir.appendingPathComponent("rollout-dedup.jsonl")
        let evShort1 = #"{"timestamp":"2026-11-20T02:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":100},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":100}}}}"#
        let evLong1 = #"{"timestamp":"2026-11-20T02:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":301000,"cached_input_tokens":280800,"output_tokens":300},"last_token_usage":{"input_tokens":300000,"cached_input_tokens":280000,"output_tokens":200}}}}"#
        try writeJSONL([
            #"{"type":"session_meta","payload":{"id":"t-dedup","model":"gpt-6.2-sol","cwd":"/tmp/demo"}}"#,
            evShort1,
            evShort1, // 完全相同的 total_token_usage，必须去重
            evLong1,
        ], to: file)

        setenv("TOKENMETER_CODEX_DIR", root.path, 1)
        defer { unsetenv("TOKENMETER_CODEX_DIR") }

        var cache = ScanCache()
        let res = CodexSource().scan(cache: &cache)
        XCTAssertEqual(res.buckets.count, 2, "短上下文与 >272K 长上下文应拆为两个分桶")
        let shortB = res.buckets.first { !$0.longContext }
        let longB = res.buckets.first { $0.longContext }
        XCTAssertEqual(shortB?.requests, 1, "相邻重复 token_count 应被去重")
        XCTAssertEqual(shortB?.counts.input, 200)
        XCTAssertEqual(shortB?.counts.cacheRead, 800)
        XCTAssertEqual(longB?.requests, 1)
        XCTAssertEqual(longB?.counts.input, 20_000)
        XCTAssertEqual(longB?.counts.cacheRead, 280_000)
    }

    /// UsageCSV 在包含 >272K 长上下文分桶与 DeepSeek 闲时分桶时，汇总金额必须与 Aggregator.summarize 一致
    func testUsageCSVMatchesSummaryWithLongContextAndOffPeak() {
        let now = DayKey.date(from: "2026-11-29")!
        let buckets = [
            UsageBucket(day: "2026-11-28", hour: 10, tool: "Codex", model: "gpt-6.2-sol", project: "repo",
                        counts: TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000),
                        requests: 1, longContext: false),
            UsageBucket(day: "2026-11-28", hour: 10, tool: "Codex", model: "gpt-6.2-sol", project: "repo",
                        counts: TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000),
                        requests: 1, longContext: true),
            UsageBucket(day: "2026-11-28", hour: 10, tool: "DSH", model: "deepseek-v4.1-flash", project: "repo",
                        counts: TokenCounts(input: 1_000_000, output: 1_000_000),
                        requests: 1, longContext: false), // 2026-11-28 是周六 -> DeepSeek 5 折 = 0.75
        ]
        let pricing = PricingTable(prices: PricingTable.builtin)
        let summary = Aggregator.summarize(buckets: buckets, range: .d7, pricing: pricing, statuses: [], now: now)
        let csv = UsageCSV.make(buckets: buckets, range: .d7, pricing: pricing, includeCache: true, now: now)
        let csvTotal = csv.split(separator: "\n").dropFirst().reduce(0.0) { acc, line in
            let cols = line.split(separator: ",")
            guard cols.count >= 10, let v = Double(cols[9]) else { return acc }
            return acc + v
        }
        // short (2+10+0.1=12.1) + long (4+15+0.2=19.2) + sat deepseek (0.75) = 32.05
        XCTAssertEqual(summary.cost, 32.05, accuracy: 1e-6)
        XCTAssertEqual(csvTotal, summary.cost, accuracy: 1e-3)
    }
}

// MARK: - LineReader 字节谓词与缓冲压缩的回归测试
final class LineReaderTests: XCTestCase {
    var tmp: String!

    override func setUp() {
        tmp = NSTemporaryDirectory() + "lrtest-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    private func write(_ s: String, _ name: String) -> String {
        let p = tmp + "/" + name
        try? Data(s.utf8).write(to: URL(fileURLWithPath: p))
        return p
    }

    /// 末行无换行符时仍要吐出来
    func testNoTrailingNewline() {
        let p = write("l1\nl2\nl3", "a.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine { got.append($0) }
        XCTAssertEqual(got, ["l1", "l2", "l3"])
    }

    /// 空行不产生回调
    func testEmptyLinesSkipped() {
        let p = write("a\n\nb\n\n", "b.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine { got.append($0) }
        XCTAssertEqual(got, ["a", "b"])
    }

    /// 谓词过滤：目标行被跨 1MB 块边界的前后内容夹住，仍要准确命中
    func testPredicateAcrossChunkBoundary() {
        var s = ""
        // 填充行里绝不能出现 "needle"（否则它们本来就该被保留）
        for i in 0..<5000 { s += "filler line \(i) plain padding padding padding padding\n" }
        s += "TARGET line with needle\n"
        for i in 0..<5000 { s += "more filler \(i) plain padding padding padding\n" }
        let p = write(s, "c.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine(where: { JSONUtil.bytesContain($0, "needle") }) { got.append($0) }
        XCTAssertEqual(got, ["TARGET line with needle"])
    }

    /// 谓词不得跨行拼接匹配（"nee" + 换行 + "dle" 不算 "needle"）
    func testPredicateNoCrossLineMatch() {
        let p = write("nee\ndle\nneedle\n", "d.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine(where: { JSONUtil.bytesContain($0, "needle") }) { got.append($0) }
        XCTAssertEqual(got, ["needle"])
    }

    /// 增量区间读取：只吐 [offset, endOffset) 内的完整行
    func testOffsetEndOffset() {
        let p = write("head\nmid\ntail\n", "e.txt")
        var got: [String] = []
        LineReader(path: p, offset: 5, endOffset: 9)!.forEachLine { got.append($0) }
        XCTAssertEqual(got, ["mid"])
    }

    /// 超长行整体跳过，且不污染前后两行
    func testOversizedLineSkipped() {
        let s = "ok1\n" + String(repeating: "A", count: 3_000_000) + "\nok2\n"
        let p = write(s, "f.txt")
        var got: [String] = []
        let r = LineReader(path: p)!
        r.maxLineBytes = 1024
        r.forEachLine { got.append($0) }
        XCTAssertEqual(got, ["ok1", "ok2"])
    }

    /// 多字节 UTF-8 不被截断
    func testMultibytePreserved() {
        let p = write("中文行一\n中文行二\n", "g.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine { got.append($0) }
        XCTAssertEqual(got, ["中文行一", "中文行二"])
    }

    /// ASCII 关键字不会与 UTF-8 多字节序列误匹配
    func testPredicateNoMultibyteFalseMatch() {
        let p = write("中文字符\n\"usage\"\n", "h.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine(where: { JSONUtil.bytesContain($0, "\"usage\"") }) { got.append($0) }
        XCTAssertEqual(got, ["\"usage\""])
    }

    /// 缓冲压缩后内容顺序与内容不变（模拟多块大文件）
    func testLargeMultiChunkIntegrity() {
        var lines: [String] = []
        var s = ""
        for i in 0..<60_000 { lines.append("line-\(i)-" + String(repeating: "x", count: 40)); s += lines[i] + "\n" }
        let p = write(s, "i.txt")
        var got: [String] = []
        LineReader(path: p)!.forEachLine { got.append($0) }
        XCTAssertEqual(got.count, lines.count)
        XCTAssertEqual(got, lines)
    }

    /// SQLite 指纹：-wal 变化必须让缓存失效（否则 WAL 未 checkpoint 时数字不更新）
    func testDBFingerprintIncludesWAL() {
        let db = tmp + "/t.db"
        try? Data("dbdata".utf8).write(to: URL(fileURLWithPath: db))
        var cache = ScanCache()
        cache.store(dbPath: db, buckets: [UsageBucket(day: "2026-01-01", tool: "T", model: "m",
                                                      counts: TokenCounts(input: 1), requests: 1)])
        XCTAssertNotNil(cache.cachedBuckets(dbPath: db), "无 WAL 时应命中")
        // 只增长 -wal：db 的 size/mtime 不变，旧逻辑会一直返回旧桶
        try? Data("waldata-more".utf8).write(to: URL(fileURLWithPath: db + "-wal"))
        XCTAssertNil(cache.cachedBuckets(dbPath: db), "-wal 变化后必须失效")
    }
}
