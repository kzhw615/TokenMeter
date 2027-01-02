import Foundation
import TokenMeterCore

struct Selection {
    var tool: String?
    var project: String?
    var deep = false
    var byCost = true
    var aiProvider: String?
    var question: String?
    var port: Int = 8765
    var file: String?
    var replace = false
}

func parseArgs(_ args: [String]) -> (command: String, range: RangeKind, json: Bool, noCache: Bool,
                                     excludeCache: Bool, out: String?, limit: Int, interval: Double, selection: Selection) {
    var selection = Selection()
    var command = "report"
    var range: RangeKind = .today
    var json = false
    var noCache = false
    var excludeCache = false
    var out: String?
    var limit = 10
    var interval = 5.0
    var i = 0
    var positional: [String] = []
    func invalid(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "。参数说明见 tokenmeter --help\n").utf8))
        exit(2)
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "check-update":
            let appPlist = "/Applications/TokenMeter.app/Contents/Info.plist"
            let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                ?? (NSDictionary(contentsOfFile: appPlist)?["CFBundleShortVersionString"] as? String)
                ?? "未知"
            print("当前版本: \(current)")
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    let latest = try await UpdateInfo.fetchLatest()
                    print("最新版本: \(latest.version)（通道: \(latest.channel)）")
                    if let u = latest.pageURL { print("发布页:   \(u.absoluteString)") }
                    if let a = latest.assetURL { print("安装包:   \(a.absoluteString)") } else { print("安装包:   无（该通道取不到，可手动下载）") }
                    print(UpdateInfo.isNewer(latest.version, than: current) ? "结果:     有新版本" : "结果:     已是最新")
                } catch {
                    print("检查失败: \(error)")
                }
                sem.signal()
            }
            sem.wait()
            exit(0)

        case "hook-event":
            let event = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "Unknown"
            HookEvent.record(event: event)
            exit(0)
        case "hook-install":
            HookEvent.install(apply: CommandLine.arguments.contains("--apply"))
            exit(0)
        case "debug-activity":
            if let hook = ActivityDetector.claudeHookState() {
                print("  claude-hook   \(hook.running ? "运行中" : "已结束")（hooks 事件：\(Int(Date().timeIntervalSince(hook.at)))s 前）")
            } else {
                print("  claude-hook   未启用（回退日志解析）")
            }
            if let vault = ActivityDetector.newestClaudeProjectPath() {
                let has = ActivityDetector.vaultHasClaudianPlugin(vault)
                print("  claude-vault  \(vault)  装 Claudian=\(has ? "是" : "否")")
            }
            if let running = ActivityDetector.claudeTaskRunning() {
                print("  claude-task   \(running ? "运行中" : "已结束")（日志尾部 stop_reason 判定）")
            }
            if let wb = ActivityDetector.workBuddyState() {
                let label = ["运行中", "待阅读", "空闲"][max(0, min(2, wb))]
                let traces = ActivityDetector.workBuddyTracesActive() ? "trace 正在写" : "trace 无近期写入"
                print("  wb-state      \(label)（DB 状态 + \(traces)）")
            }
            if let cs = ActivityDetector.codexTurnState() {
                let age = cs.lastActive.map { Int(Date().timeIntervalSince($0)) }.map { "\($0)s 前" } ?? "-"
                print("  codex-turn    \(cs.running ? "运行中" : "已结束")（sqlite turn 状态，最近活动 \(age)）")
            }
            if let running = DshSource.isTaskRunning() {
                print("  dsh-task      \(running ? "运行中" : "已结束")（会话锁 + 日志尾部事件）")
            } else {
                print("  dsh-task      无法判断（回退 mtime）")
            }
            for (name, ms) in ActivityDetector.timingBreakdown() {
                print(String(format: "  %-12s %6.1f ms", (name as NSString).utf8String!, ms))
            }
            exit(0)
        case "--range", "-r":
            i += 1
            guard i < args.count else { invalid("\(a) 需要时间范围") }
            switch args[i] {
            case "today": range = .today
            case "yesterday": range = .yesterday
            case "7d": range = .d7
            case "30d": range = .d30
            case "month", "thismonth", "mtd": range = .thisMonth
            case "lastmonth": range = .lastMonth
            case "all": range = .all
            default: invalid("无法识别时间范围 \(args[i])")
            }
        case "--timing": break
        case "--json": json = true
        case "--deep": selection.deep = true
        case "--by-tokens": selection.byCost = false
        case "--tool", "--project":
            i += 1
            guard i < args.count, !args[i].isEmpty, !args[i].hasPrefix("--"),
                  !["-n", "-r", "-o", "-h"].contains(args[i]) else { invalid("\(a) 需要名称") }
            if a == "--tool" { selection.tool = args[i] } else { selection.project = args[i] }
        case "--no-cache": noCache = true
        case "--exclude-cache": excludeCache = true
        case "--replace": selection.replace = true
        case "--file":
            i += 1
            guard i < args.count, !args[i].isEmpty else { invalid("--file 需要路径") }
            selection.file = args[i]
        case "--port":
            i += 1
            guard i < args.count, let v = Int(args[i]), (1...65535).contains(v) else {
                invalid("--port 需要 1...65535 的端口号")
            }
            selection.port = v
        case "--ai-provider":
            i += 1
            guard i < args.count, ["auto", "codex", "claude", "opencode"].contains(args[i]) else {
                invalid("--ai-provider 需要 auto|codex|claude|opencode")
            }
            selection.aiProvider = args[i]
        case "--help", "-h", "help":
            command = "help"
        case "--out", "-o":
            i += 1
            guard i < args.count, !args[i].isEmpty, !args[i].hasPrefix("-") else { invalid("\(a) 需要文件路径") }
            out = args[i]
        case "--limit", "-n":
            i += 1
            guard i < args.count, let v = Int(args[i]), v > 0 else { invalid("\(a) 需要正整数") }
            limit = v
        case "--interval":
            i += 1
            guard i < args.count, let v = Double(args[i]), v.isFinite, v > 0 else { invalid("\(a) 需要正数秒数") }
            interval = v
        default:
            // 拼错过滤选项时拒绝执行，不能静默扩大导出范围。
            guard !a.hasPrefix("-") else { invalid("无法识别选项 \(a)") }
            positional.append(a)
        }
        i += 1
    }
    if command != "help", let first = positional.first { command = first }
    if command == "ask" {
        if positional.count > 1 {
            selection.question = positional.dropFirst().joined(separator: " ")
        }
    } else if command == "import" {
        if selection.file == nil, positional.count > 1 {
            selection.file = positional.dropFirst().joined(separator: " ")
        } else if positional.count > 1 {
            invalid("多余的参数 \(positional[1])")
        }
    } else if command != "debug-dsh", positional.count > 1 {
        invalid("多余的参数 \(positional[1])")
    }
    return (command, range, json, noCache, excludeCache, out, limit, interval, selection)
}

func pad(_ s: String, _ w: Int) -> String {
    // 中文宽度近似：非 ASCII 记 2 列
    var width = 0
    for sc in s.unicodeScalars { width += sc.value < 128 ? 1 : 2 }
    let padCount = max(0, w - width)
    return s + String(repeating: " ", count: padCount)
}

// 此命令由 Claude Code 状态栏调用，不能创建报告、启动其他工具或向已有状态栏混入日志。
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "claude-statusline" {
    var args = arguments.dropFirst()
    let forward = args.last == "--forward"
    if forward {
        args = args.dropLast()
        // 原状态栏可能不读 stdin 就退出。即使管道已关闭，也要读完并保存额度。
        signal(SIGPIPE, SIG_IGN)
    }
    var connection: UUID?
    if !args.isEmpty {
        guard args.count == 2, args.first == "--connection", let id = UUID(uuidString: args.last ?? "") else { exit(2) }
        connection = id
    }
    var data = Data()
    let limit = 1_048_576
    while let chunk = try? FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
        if forward { try? FileHandle.standardOutput.write(contentsOf: chunk) }
        if data.count <= limit { data.append(chunk) }
    }
    let changed: Bool
    if data.count > limit { changed = false }
    else if let connection { changed = (try? ClaudeQuota.receiveConnected(data, id: connection)) == true }
    else { changed = (try? ClaudeQuota.receive(data)) == true }
    if changed {
        DistributedNotificationCenter.default().postNotificationName(
            ClaudeQuota.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }
    exit(0)
}
let opts = parseArgs(arguments)
if opts.command == "quota" {
    let quotas = SubscriptionQuota.fetchAll()
    if opts.json { printJSON(quotas) } else { printQuota(quotas) }
    exit(0)
}
if opts.command == "serve" {
#if os(macOS)
    do {
        try AgentHTTPServer(port: UInt16(opts.selection.port)).run()
    } catch {
        FileHandle.standardError.write(Data("TokenMeter API 启动失败：\(error.localizedDescription)\n".utf8))
        exit(1)
    }
#else
    FileHandle.standardError.write(Data("serve 仅支持 macOS\n".utf8))
    exit(2)
#endif
}
if opts.command == "mcp" {
#if os(macOS)
    AgentMCP.run()
    exit(0)
#else
    FileHandle.standardError.write(Data("mcp 仅支持 macOS\n".utf8))
    exit(2)
#endif
}
#if os(macOS)
if opts.command == "import" {
    guard let raw = opts.selection.file?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        FileHandle.standardError.write(Data("用法：tokenmeter import <file.csv> [--tool 工具] [--replace]\n".utf8))
        exit(2)
    }
    let path = (raw as NSString).expandingTildeInPath
    guard let data = FileManager.default.contents(atPath: path),
          let text = String(data: data, encoding: .utf8) else {
        FileHandle.standardError.write(Data("无法读取文件：\(path)\n".utf8))
        exit(1)
    }
    do {
        let (normalized, records) = try UsageImporter.normalizeCSV(text, defaultTool: opts.selection.tool)
        let fm = FileManager.default
        let dir = ImportedUsageSource.directory
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let safe = base.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let dest = dir + "/" + (safe.isEmpty ? "imported" : safe) + ".csv"
        if fm.fileExists(atPath: dest), !opts.selection.replace {
            FileHandle.standardError.write(Data("目标已存在：\(dest)；使用 --replace 覆盖\n".utf8))
            exit(1)
        }
        try normalized.write(toFile: dest, atomically: true, encoding: .utf8)
        let pricing = PricingTable.load()
        let models = Set(records.map(\.model)).sorted()
        let unpriced = models.filter { pricing.price(for: Aggregator.normalizedModel($0)) == nil }
        let total = records.reduce(Int64(0)) { $0 + $1.counts.total }
        let tools = Set(records.map(\.tool)).sorted()
        if opts.json {
            struct ImportJSON: Codable {
                let rows: Int
                let tokens: Int64
                let tools: [String]
                let models: [String]
                let unpricedModels: [String]
                let destination: String
            }
            printJSON(ImportJSON(rows: records.count, tokens: total, tools: tools, models: models,
                                 unpricedModels: unpriced, destination: dest))
        } else {
            print("已导入 \(records.count) 行 · \(Fmt.tokens(total)) tokens · 工具：\(tools.joined(separator: "、"))")
            print("写入：\(dest)")
            if !unpriced.isEmpty {
                print("提示：以下模型没有价格条目，费用按 0 计：\(unpriced.joined(separator: "、"))；可在设置→模型价格表补充")
            }
            print("下次统计自动生效，可在 \(dest) 查看/编辑归一化 CSV。")
        }
    } catch {
        FileHandle.standardError.write(Data("导入失败：\(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}
#endif
let scope = UsageScope(tool: opts.selection.tool, project: opts.selection.project, includeCache: !opts.excludeCache)
if opts.selection.deep && (opts.command != "verify" || opts.noCache) {
    FileHandle.standardError.write(Data("--deep 仅用于 verify，且需要读取已有缓存\n".utf8))
    exit(2)
}

@discardableResult
func phase<T>(_ label: String, _ block: () -> T) -> T {
    let t0 = Date()
    let value = block()
    FileHandle.standardError.write(Data(String(format: "  %-14s %7.1f ms\n", (label as NSString).utf8String!, Date().timeIntervalSince(t0) * 1000).utf8))
    return value
}
let verbose = CommandLine.arguments.contains("--timing")
if opts.command == "help" {
    print("""
    TokenMeter CLI — 本机 AI 编程工具的 token 用量与费用统计

    用法:
      tokenmeter [report] [选项]              今日用量报告（默认命令）
      tokenmeter top [--limit N] [--range R]  排行：模型 / 项目 / 工具
      tokenmeter insights [-r R] [-n N]       费用增减归因与缓存净节省
      tokenmeter sessions [-r R] [-n N]       可识别的会话排行，默认按费用
      tokenmeter quota [--json]               订阅额度：Codex / Antigravity / OpenCode Go / Claude Code / Copilot CLI
      tokenmeter review [-r R] [--ai-provider P]  AI 用量复盘（调用本机 Codex / Claude / OpenCode）
      tokenmeter ask "问题" [-r R] [--ai-provider P]  用自然语言询问本机用量
      tokenmeter live [--json]                实时指挥台：运行中的工具 / 活跃会话 / 异常提示
      tokenmeter subscriptions [--json]        订阅回本：跨工具套餐与单工具订阅的月度等效、月费与回本倍率
      tokenmeter serve [--port 8765]          本地只读 HTTP API（仅监听 127.0.0.1）
      tokenmeter mcp                          MCP stdio server（供其他 Agent 查询本机用量/额度/预算）
      tokenmeter import <file.csv> [--tool 工具] [--replace]  导入外部用量（Cursor、Gemini CLI 等）
      tokenmeter claude-statusline            仅接收 Claude Code 状态栏传入的额度数据
      tokenmeter export [--out 文件.csv]      导出明细 CSV（默认输出到 stdout）
      tokenmeter watch [--interval 秒]        实时刷新（Ctrl-C 退出）
      tokenmeter verify [--deep] [-n N]       数据体检，深度模式只读重算最近静置的 Codex / DSH 文件
      tokenmeter sources                      各数据源状态与最后写入
      tokenmeter activity [--json]            当前在跑哪些工具
      tokenmeter check-update                 检查新版本
      tokenmeter hook-install [--apply]       安装 Claude Code 钩子

    选项:
      -r, --range today|yesterday|7d|30d|month|lastmonth|all   时间范围（默认 today）
          --json          输出 JSON
          --exclude-cache 用不含缓存口径
          --tool NAME     仅看此工具（报表、导出、排行、分析与 watch）
          --project NAME  仅看此项目，未归属用 -
          --ai-provider P AI 分析工具：auto|codex|claude|opencode（默认 auto）
          --port N        serve 监听端口（默认 8765，仅 127.0.0.1）
          --file PATH     import 的 CSV 文件路径（也可作为位置参数）
          --replace       import 时覆盖同名目标文件
          --by-tokens     会话按所选口径的 token 数排名
          --no-cache      忽略扫描缓存（强制全量重扫）
          --timing        打印各阶段耗时
          --out PATH      导出文件路径
      -n, --limit N       排行条数（默认 10）
          --interval S    实时刷新间隔秒数（默认 5）

    示例:
      tokenmeter top -n 5
      tokenmeter export -r 7d --out ~/Desktop/7天.csv
      tokenmeter watch --interval 3
    """)
    exit(0)
}

// 轻量命令无需触发全量扫描与汇总

/// 非项目会话在终端报告里的显示名：单一原因直接显示原因，多原因显示总称
func nonProjectLabel(_ s: Summary) -> String {
    guard let np = s.nonProject, !np.isEmpty else { return "未归属" }
    if np.count == 1 { return unassignedReasonTitle(np[0].reason) }
    return "非项目会话（" + np.map { "\(unassignedReasonTitle($0.reason)) \(Fmt.tokens($0.counts.total))" }.joined(separator: "、") + "）"
}
func projectReportLabel(_ name: String, _ s: Summary) -> String {
    name == "-" ? nonProjectLabel(s) : name
}

switch opts.command {
case "activity":
    let active = ActivityDetector.activeSourcesOnce()
    if opts.json {
        let payload: [String: Any] = ["burning": !active.isEmpty, "sources": active]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        print(String(decoding: data, as: UTF8.self))
    } else if active.isEmpty {
        print("当前无活跃会话（近 2 分钟无日志写入）")
    } else {
        print("正在燃烧 token 的会话：\(active.joined(separator: ", "))")
    }
    exit(0)
case "debug-dsh":
    let path = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
    DshSource().debugParse(path: path)
    exit(0)
case "watch":
    setvbuf(stdout, nil, _IOLBF, 0)   // 行缓冲：重定向到文件时也能立刻看到每帧
    FileHandle.standardError.write(Data("每 \(opts.interval) 秒刷新，Ctrl-C 退出\n".utf8))
    let clock = DateFormatter()
    clock.dateFormat = "HH:mm:ss"
    var watchCache = ScanCache()
    while true {
        // 任一时间范围都使用完整文件列表，只重读有变化的文件。
        watchCache = opts.noCache ? ScanCache() : ScanCache.load(reusing: watchCache)
        let sc = Aggregator.scan(cache: &watchCache)
        if !opts.noCache, watchCache.dirty, !watchCache.save() {
            FileHandle.standardError.write(Data("无法写入扫描缓存，下次重试\n".utf8))
        }
        let p = PricingTable.load()
        let sm = Aggregator.summarizeWatch(buckets: scope.filter(sc.buckets), range: opts.range, pricing: p)
        print("\u{1B}[2J\u{1B}[H", terminator: "")
        let active = ActivityDetector.activeSources(includeTurnDetails: false)
        let burning = active.isEmpty ? "" : "  ·  燃烧中: \(active.joined(separator: ", "))"
        print("TokenMeter · \(opts.range.label) · \(clock.string(from: Date()))\(burning)")
        print(String(repeating: "-", count: 64))
        let shown = opts.excludeCache ? sm.counts.input + sm.counts.output : sm.counts.total
        print("总用量 \(Fmt.tokens(shown)) tokens · 预估 \(Fmt.cost(sm.cost)) · 缓存命中 \(Fmt.percent(sm.cacheHitRate))")
        for issue in sc.statuses where issue.hasReadFailure && (scope.tool == nil || scope.tool == issue.name) {
            print("数据暂不完整 · \(issue.note ?? issue.name)")
        }
        print("")
        for t in sm.tools.prefix(8) {
            let v = opts.excludeCache ? t.counts.input + t.counts.output : t.counts.total
            print("  \(pad(t.tool, 16)) \(pad(Fmt.tokens(v), 12)) \(pad(Fmt.cost(t.cost), 10))")
        }
        fflush(stdout)
        Thread.sleep(forTimeInterval: opts.interval)
    }
default:
    break
}

// 只有这些命令需要扫描。拼错命令时直接报告错误，避免读取日志和写入缓存。
enum ScanCommand: String {
    case report, top, insights, sessions, subscriptions, verify, export, sources, review, ask, live
}
guard let scanCommand = ScanCommand(rawValue: opts.command) else {
    FileHandle.standardError.write(Data("无法识别命令 \(opts.command)，请查看 tokenmeter --help\n".utf8))
    exit(2)
}

Aggregator.timingEnabled = verbose
func timed<T>(_ label: String, _ block: () -> T) -> T { verbose ? phase(label, block) : block() }

var cache = timed("cache-load") { opts.noCache ? ScanCache() : ScanCache.load() }
let verification = opts.selection.deep ? CacheVerification(cache: cache, limit: opts.limit) : nil
let scanned = timed("scan") { Aggregator.scan(cache: &cache) }
// 若另一进程在保存时抢先提交，合并后的 cache 可能比此次总桶更新。先固定会话索引。
let sessions = opts.command == "sessions" ? SessionIndex(cache: cache) : SessionIndex()
if !opts.noCache, !opts.selection.deep, cache.dirty, !timed("cache-save", { cache.save() }) {
    FileHandle.standardError.write(Data("无法写入扫描缓存，下次重试\n".utf8))
}
let pricing = PricingTable.load()
let reportDate = Date()
let selected = scope.filter(scanned.buckets)
func reportSummary(series: Bool) -> Summary {
    timed("summarize") {
        if !series {
            return Aggregator.summarizeText(buckets: selected, range: opts.range, pricing: pricing,
                                            statuses: scanned.statuses, now: reportDate)
        }
        return Aggregator.summarizeAll(buckets: selected, ranges: [opts.range], pricing: pricing,
                                       statuses: scanned.statuses, now: reportDate)[opts.range]!
    }
}

let readFailures = scanned.statuses.filter { $0.hasReadFailure && (scope.tool == nil || $0.name == scope.tool) }
if !readFailures.isEmpty && !["verify", "sources"].contains(opts.command) {
    let notes = readFailures.map { $0.note ?? $0.name }.joined(separator: "；")
    FileHandle.standardError.write(Data("数据暂不完整 · \(notes)\n".utf8))
    if opts.command == "export" { exit(1) }
}

switch scanCommand {
case .live:
#if os(macOS)
    let active = ActivityDetector.activeSourcesOnce(now: reportDate)
    let snapshot = ActivityDetector.activitySnapshot(now: reportDate)
    var lastBy: [String: Date] = [:]
    for item in snapshot {
        if let d = item.lastActive { lastBy[item.name] = max(lastBy[item.name] ?? .distantPast, d) }
    }
    let index = SessionIndex(cache: cache)
    let board = LiveCommandCenter.snapshot(
        summary: reportSummary(series: true), index: index, activeSources: active,
        lastActiveBySource: lastBy, pricing: pricing, titles: [:], now: reportDate)
    if opts.json { printJSON(board) } else { printLiveBoard(board) }
#else
    FileHandle.standardError.write(Data("实时指挥台仅支持 macOS\n".utf8))
    exit(2)
#endif
case .review, .ask:
#if os(macOS)
    let isAsk = scanCommand == .ask
    let question = isAsk ? (opts.selection.question ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : nil
    if isAsk, question?.isEmpty != false {
        FileHandle.standardError.write(Data("用法：tokenmeter ask \"你的问题\"\n".utf8))
        exit(2)
    }
    let summary = reportSummary(series: true)
    let insights = UsageInsights(buckets: selected, pricing: pricing, range: opts.range, scope: scope,
                                 now: reportDate, limit: 10)
    let index = SessionIndex(cache: cache)
    let ranking = SessionRanking(index: index, buckets: selected, pricing: pricing, range: opts.range,
                                 scope: scope, now: reportDate, byCost: true, limit: 12)
    let briefs = ranking.sessions.map { row in
        AISessionBrief(tool: row.tool, project: row.projects.first ?? "-", models: row.models,
                       tokens: row.usage.tokens, cost: row.usage.cost,
                       requests: row.usage.requests, title: nil)
    }
    var scopeParts: [String] = []
    if let t = scope.tool { scopeParts.append("工具=\(t)") }
    if let p = scope.project { scopeParts.append("项目=\(p)") }
    let scopeNote = scopeParts.isEmpty ? nil : "筛选：" + scopeParts.joined(separator: "，")
    let digest = AIUsageDigestBuilder.build(
        summary: summary, includeCache: scope.includeCache, insights: insights,
        scopeNote: scopeNote, sessions: briefs,
        notes: [], english: Fmt.english, now: reportDate)
    let rendered = digest.render(english: Fmt.english)
    let prompt: String
    if let question {
        prompt = AIUsagePrompts.askPrompt(question: question, digest: rendered, english: Fmt.english)
    } else {
        prompt = AIUsagePrompts.reviewPrompt(digest: rendered, english: Fmt.english)
    }
    do {
        let provider = try AIClient.resolveProvider(preference: opts.selection.aiProvider)
        if !opts.json {
            FileHandle.standardError.write(Data("AI 分析 · \(provider.displayName) · 上下文 \(rendered.count) 字\n".utf8))
        }
        let answer = try AIClient.run(provider: provider, prompt: prompt)
        if opts.json {
            struct AIAnswerJSON: Codable {
                let provider: String
                let question: String?
                let answer: String
            }
            printJSON(AIAnswerJSON(provider: provider.rawValue, question: question, answer: answer))
        } else {
            print(answer)
        }
    } catch {
        FileHandle.standardError.write(Data("AI 分析失败：\(error.localizedDescription)\n".utf8))
        exit(1)
    }
#else
    FileHandle.standardError.write(Data("AI 分析仅支持 macOS\n".utf8))
    exit(2)
#endif
case .insights:
    let result = UsageInsights(buckets: selected, pricing: pricing, range: opts.range, scope: scope,
                               now: reportDate, limit: opts.limit)
    if opts.json { printJSON(result) } else { printInsights(result) }
case .sessions:
    let result = SessionRanking(index: sessions, buckets: selected, pricing: pricing,
                                range: opts.range, scope: scope, now: reportDate,
                                byCost: opts.selection.byCost, limit: opts.limit)
    if opts.json { printJSON(result) } else { printSessions(result) }
case .subscriptions:
#if os(macOS)
    let month = timed("summarize") {
        Aggregator.summarizeAll(buckets: scanned.buckets, ranges: [.thisMonth], pricing: pricing,
                               statuses: scanned.statuses, now: reportDate, series: false)[.thisMonth]!
    }
    let defaults = UserDefaults(suiteName: SubscriptionPlans.defaultsSuiteName) ?? .standard
    let config = SubscriptionPlans.loadConfiguration(from: defaults)
    let report = SubscriptionAccounting.report(month: month, plans: config.plans,
                                               subscribedTools: config.subscribedTools, toolFees: config.toolFees)
    if opts.json { printJSON(report) } else { printSubscriptions(report) }
#else
    FileHandle.standardError.write(Data("subscriptions 仅支持 macOS\n".utf8))
    exit(2)
#endif
case .verify:
    var issues = DataCheck.run(buckets: scanned.buckets, statuses: scanned.statuses)
    issues += DataCheck.pricingIssues(buckets: scanned.buckets, pricing: pricing)
    if let verification {
        issues += verification.issues
        if !opts.json {
            print("缓存核对 · \(verification.checked) 份已重算，\(verification.differences.count) 份不符，\(verification.skipped) 份跳过，\(verification.unreadable) 份读取失败")
        }
    }
    if opts.json {
        var payload: [String: Any] = ["issues": issues.map {
            ["level": $0.level.rawValue, "title": $0.title, "detail": $0.detail]
        }]
        if let verification, let data = try? JSONEncoder().encode(verification) {
            payload["verification"] = try? JSONSerialization.jsonObject(with: data)
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
    } else if issues.isEmpty {
        print("数据体检通过：未发现异常（共检查 \(scanned.buckets.count) 条分桶）")
    } else {
        print("数据体检发现 \(issues.count) 项问题：")
        for i in issues {
            print("  [\(i.level.rawValue)] \(i.title)")
            print("        \(i.detail)")
        }
    }
case .export:
    let export = UsageCSV.report(buckets: selected, range: opts.range, pricing: pricing,
                                 includeCache: !opts.excludeCache, now: reportDate)
    let csv = export.csv
    if let out = opts.out {
        let path = NSString(string: out).expandingTildeInPath
        do {
            try csv.write(toFile: path, atomically: true, encoding: .utf8)
            print("已导出 \(export.rows) 行到 \(path)")
        } catch {
            FileHandle.standardError.write(Data("导出失败：\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    } else {
        print(csv, terminator: "")
    }
case .top:
    let summary = reportSummary(series: false)
    let topDisp: (TokenCounts) -> Int64 = { c in opts.excludeCache ? c.input + c.output : c.total }
    print("TokenMeter · \(opts.range.label) · 前 \(opts.limit)")
    print(String(repeating: "-", count: 64))
    let groups: [(String, [(String, TokenCounts, Double)])] = [
        ("模型", summary.models.map { ($0.model, $0.counts, $0.cost) }),
        ("项目", summary.projects.map { (projectReportLabel($0.project, summary), $0.counts, $0.cost) }),
        ("工具", summary.tools.map { ($0.tool, $0.counts, $0.cost) }),
    ]
    for (title, items) in groups where !items.isEmpty {
        let total = max(1, items.reduce(Int64(0)) { $0 + topDisp($1.1) })
        print("")
        print("按\(title)：")
        for item in items.sorted(by: { topDisp($0.1) > topDisp($1.1) }).prefix(opts.limit) {
            let share = String(format: "%5.1f%%", Double(topDisp(item.1)) / Double(total) * 100)
            print("  \(pad(item.0, 28)) \(pad(Fmt.tokens(topDisp(item.1)), 12)) \(share)  \(pad(Fmt.cost(item.2), 10))")
        }
    }
case .sources:
    print("数据来源：")
    for s in scanned.statuses {
        let flag = s.enabled ? "启用" : "禁用"
        let note = s.note.map { "（\($0)）" } ?? ""
        print("  \(pad(s.id, 14)) \(pad(s.name, 14)) \(flag)  文件 \(s.files)\(note)")
    }
case .report:
    let summary = reportSummary(series: opts.json)
    if opts.json {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(summary) {
            print(String(decoding: data, as: UTF8.self))
        }
        break
    }
    let rangeLabel: String
    let sk = opts.range.startDayKey(now: reportDate)
    let ek = opts.range.endDayKey(now: reportDate)
    if let sk, let ek {
        rangeLabel = sk == ek ? "\(opts.range.label)（\(sk)）" : "\(opts.range.label)（\(sk) ~ \(ek)）"
    } else if let sk {
        rangeLabel = "\(opts.range.label)（自 \(sk)）"
    } else {
        rangeLabel = opts.range.label
    }
    let disp: (TokenCounts) -> Int64 = { c in opts.excludeCache ? c.input + c.output : c.total }
    let totalDisp = max(1, disp(summary.counts))
    let shareOf: (TokenCounts) -> Double = { Double(disp($0)) / Double(totalDisp) }
    print("TokenMeter · \(rangeLabel) · \(opts.excludeCache ? "不含缓存" : "含缓存")口径")
    print(String(repeating: "-", count: 64))
    print("总用量(\(opts.excludeCache ? "不含缓存" : "含缓存"))  \(pad(Fmt.tokens(disp(summary.counts)) + " tokens", 18)) 预估费用 \(pad(Fmt.cost(summary.cost), 10)) 缓存命中率 \(Fmt.percent(summary.cacheHitRate))")
    print("  输入 \(Fmt.tokens(summary.counts.input)) · 输出 \(Fmt.tokens(summary.counts.output)) · 缓存读 \(Fmt.tokens(summary.counts.cacheRead)) · 缓存写 \(Fmt.tokens(summary.counts.cacheWrite)) · 调用 \(summary.requests) 次")
    print("")
    print("按工具：")
    if summary.tools.isEmpty { print("  （无数据）") }
    for t in summary.tools {
        print("  \(pad(t.tool, 16)) \(pad(Fmt.tokens(disp(t.counts)), 12)) \(pad(Fmt.percent(shareOf(t.counts)), 8)) \(pad(Fmt.cost(t.cost), 10)) \(t.requests) 次")
    }
    print("")
    print("按模型：")
    if summary.models.isEmpty { print("  （无数据）") }
    for m in summary.models {
        print("  \(pad(m.model, 34)) \(pad(Fmt.tokens(disp(m.counts)), 12)) \(pad(Fmt.percent(shareOf(m.counts)), 8)) \(pad(Fmt.cost(m.cost), 10)) [\(m.tools.joined(separator: ","))]")
    }
    print("")
    print("按项目：")
    if summary.projects.isEmpty { print("  （无数据）") }
    for p in summary.projects.prefix(10) {
        let label = projectReportLabel(p.project, summary)
        print("  \(pad(label, 28)) \(pad(Fmt.tokens(disp(p.counts)), 12)) \(pad(Fmt.percent(shareOf(p.counts)), 8)) \(Fmt.cost(p.cost))  [\(p.tools.joined(separator: ","))]")
        if p.project == "-", let np = summary.nonProject, np.count == 1, let reason = np.first?.reason {
            // 只有一个未归属原因时已经在标签里显示；多原因时补一行分布
            _ = reason
        }
    }
    print("")
    print("每日：")
    for d in summary.days.suffix(14) {
        print("  \(d.day)  \(pad(Fmt.tokens(disp(d.counts)), 12)) \(Fmt.cost(d.cost))")
    }
    if !summary.unpricedModels.isEmpty {
        print("")
        print("未定价模型（费用记 0，可在 pricing.json 补充）：\(summary.unpricedModels.joined(separator: ", "))")
    }
    print("")
    print("来源：")
    for s in summary.sourceStatuses {
        let flag = s.enabled ? "ok" : "off"
        let note = s.note.map { " \($0)" } ?? ""
        print("  [\(flag)] \(pad(s.id, 14)) 文件 \(s.files)\(note)")
    }
}
