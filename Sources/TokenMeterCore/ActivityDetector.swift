import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if os(macOS)
import SQLite3
import Darwin
#endif

/// 会话活跃度检测：某 harness 的日志文件在最近 window 秒内被写入 ⇒ 视为「正在燃烧 token」。
/// 模型流式输出 / 工具调用都会持续刷新日志；等待用户输入时日志静止，超时后图标复原。
public enum ActivityDetector {
    public static let defaultWindow: TimeInterval = 60

    /// 各 harness 的桌面宿主 App（bundle id，已知的精确匹配）。
    public static let sourceBundleIDs: [String: String] = [
        "Codex": "com.openai.codex",
        "DSH": "com.deepseek.dsh",
        "WorkBuddy": "com.tencent.workbuddy.mac",
    ]

    /// 该数据源的「状态判定依据」——用于悬浮时告诉用户这个灯是「确定」还是「推断」
    public static func stateBasis(for source: String) -> String {
        switch source {
        case "WorkBuddy": return "依据：WorkBuddy 真实已读状态"
        case "Codex": return "依据：Codex 任务状态库 + CLI 进程"
        case "Claude Code": return "依据：Claude 会话事件 / hook + CLI 进程"
        case "DSH": return "依据：DSH 会话锁 + 日志事件"
        case "Antigravity": return "依据：Antigravity CLI 进程 + 日志写入"
        case "CodeBuddy": return "依据：CodeBuddy CLI 进程 + 日志写入"
        case "Oh My Pi": return "依据：Oh My Pi CLI 进程 + 日志写入"
        case "OpenCode": return "依据：OpenCode CLI 进程 + 会话数据库"
        default: return "依据：日志写入时间（推断）"
        }
    }

    /// 坞内空间小，给出极简依据标签
    public static func shortBasis(for source: String) -> String {
        switch source {
        case "WorkBuddy": return "真实已读"
        case "Codex": return "状态库+进程"
        case "Claude Code": return "事件+进程"
        case "DSH": return "会话锁"
        case "Antigravity", "CodeBuddy", "Oh My Pi": return "进程+日志"
        case "OpenCode": return "进程+数据库"
        default: return "日志时间"
        }
    }

    /// 名字关键词 → 数据源（前台 App 名称命中即认为该工具正在被查看）：当前台 App 的名字包含关键词时，认为是该工具的宿主 App。
    /// 覆盖面比硬编码 bundle id 广（Kiro / Qoder / ZCode / OpenCode 等装了桌面版就能识别）。
    /// 前台 App 名称关键词表：命中即视为「用户正在看该工具」
    public static let hostAppKeywords: [(String, [String])] = [
        // Claude Code 可能通过桌面客户端 / Obsidian 插件（Claudian）驱动
        ("Claude Code", ["claude", "claudian", "anthropic"]),
        ("Codex", ["codex"]),
        ("DSH", ["deepseek", "dsh"]),
        ("WorkBuddy", ["workbuddy"]),
        ("Kiro", ["kiro"]),
        ("Qoder", ["qoder"]),
        ("ZCode", ["zcode"]),
        ("Hermes", ["hermes"]),
        ("OpenMausBot", ["openmausbot", "mausbot"]),
        ("OpenCode", ["opencode"]),
        ("Droid", ["droid", "factory"]),
        ("MiniMax Code", ["minimax"]),
        ("Reasonix", ["reasonix"]),
        ("Copilot CLI", ["copilot"]),
        ("Antigravity", ["antigravity", "gemini"]),
    ]

    /// 该数据源是否有「可判断已读」的宿主 App 信号
    public static func hasHostAppSignal(for source: String) -> Bool {
        if sourceBundleIDs[source] != nil { return true }
        return hostAppKeywords.contains { $0.0 == source }
    }

    public static func sourceName(matching appName: String?, bundleID: String?) -> String? {
        let hay = [appName, bundleID].compactMap { $0?.lowercased() }.joined(separator: " ")
        guard !hay.isEmpty else { return nil }
        let keywords = hostAppKeywords
        for (source, words) in keywords where words.contains(where: hay.contains) {
            return source
        }
        return nil
    }

    public struct SourceActivity {
        public let name: String
        /// 任意日志文件的最后写入（用于「是否在跑」）
        public let lastActive: Date?
        /// 顶层会话（排除子智能体）的最后写入（用于「主任务是否完成」）
        public let topLevel: Date?
        fileprivate var latestSession: (path: String, mtime: Date)?
        /// 只用日志文件时间补充目录事件，任务数据库的心跳不触发用量扫描。
        public internal(set) var lastLogWrite: Date?

        /// 复用刚遍历过的会话路径，不再为读尾部重复扫描所有项目。
        public func taskRunning(now: Date) -> Bool? {
            guard let latestSession else { return nil }
            switch name {
            case "Claude Code": return ActivityDetector.claudeTaskRunning(now: now, target: latestSession)
            case "DSH": return DshSource.isTaskRunning(now: now, target: latestSession)
            default: return nil
            }
        }
    }

    /// 一次遍历拿到全部源的活动信息（避免重复扫目录造成高 CPU）。
    /// 只有最近 window 内被写入的文件才会读头部判断子智能体，开销极小。
    /// 各源耗时诊断（毫秒），用于排查活动探测的性能问题
    public static func timingBreakdown() -> [(String, Double)] {
        func ms(_ block: () -> Void) -> Double {
            let t0 = Date()
            block()
            return Date().timeIntervalSince(t0) * 1000
        }
        var out: [(String, Double)] = []
        out.append(("claude", ms { _ = latestMtime(under: "~/.claude/projects", suffixes: [".jsonl"]) }))
        out.append(("codex", ms { _ = codexMtime(now: Date(), topLevelOnly: false, recentCutoff: Date().addingTimeInterval(-600)) }))
        out.append(("codex-top", ms { _ = codexMtime(now: Date(), topLevelOnly: true, recentCutoff: Date().addingTimeInterval(-600)) }))
        out.append(("dsh", ms { _ = latestMtime(under: "~/.dsh/sessions", suffixes: [".zstd", ".jsonl"]) }))
        out.append(("workbuddy", ms {
            for root in WorkBuddySource.logDirectories { _ = latestMtime(under: root, suffixes: [".jsonl"]) }
        }))
        out.append(("hermes", ms { _ = hermesMtime() }))
        out.append(("wb-state", ms { _ = workBuddyState(now: Date()) }))
        return out
    }

    private typealias Snapshot = (activities: [SourceActivity], codexTurn: (running: Bool, lastActive: Date?, lastCompleted: Date?)?)
    private static var snapshotCache: (at: Date, hasTurnDetails: Bool, value: Snapshot)?
    private static let snapshotLock = NSLock()

    public static func activitySnapshot(now: Date = Date()) -> [SourceActivity] {
        activitySnapshotWithDetails(now: now).activities
    }

    public static func activitySnapshotWithDetails(now: Date = Date()) -> (activities: [SourceActivity], codexTurn: (running: Bool, lastActive: Date?, lastCompleted: Date?)?) {
        snapshot(now: now, includeTurnDetails: true)
    }

    private static func snapshot(now: Date, includeTurnDetails: Bool) -> Snapshot {
        // 完整结果可供 CLI 使用。反过来必须重算，包括 Codex 的 topLevel。
        func reusable() -> Snapshot? {
            guard let c = snapshotCache, now.timeIntervalSince(c.at) < 1.5,
                  c.hasTurnDetails || !includeTurnDetails else { return nil }
            return c.value
        }
        if let hit = snapshotLock.withLock({ reusable() }) { return hit }
        let result = computeSnapshot(now: now, includeTurnDetails: includeTurnDetails)
        return snapshotLock.withLock {
            // 并发完成的轻量读取不能覆盖仍然有效的完整快照。
            if !includeTurnDetails, let hit = reusable() { return hit }
            snapshotCache = (now, includeTurnDetails, result)
            return result
        }
    }

    private static func computeSnapshot(now: Date, includeTurnDetails: Bool,
                                        confirmedByProcess: CLIProcessState = .init()) -> Snapshot {
        let recentCutoff = includeTurnDetails ? now.addingTimeInterval(-600) : nil
        // 同一棵目录树只走一遍：latest 与 topLevel 一起算出来。
        // 原来 latestMtime / latestTopLevelMtime 各遍历一次，等于每次轮询把上万文件 stat 两遍。
        func walk(_ dir: String, _ suffixes: [String], skipDirs: Set<String> = []) -> (Date?, Date?) {
            let r = latestBoth(under: dir, suffixes: suffixes, recentCutoff: recentCutoff, skipDirs: skipDirs)
            return (r.latest, r.top)
        }

        let claude = confirmedByProcess.claudePrint ? (latest: nil, top: nil, file: nil) :
            latestBoth(under: "~/.claude/projects", suffixes: [".jsonl"], recentCutoff: recentCutoff) {
                !$0.contains("/subagents/")
            }
        let codexTurn = confirmedByProcess.codexExec ? nil : codexTurnState(now: now, includeDetails: includeTurnDetails)
        let codexFiles = confirmedByProcess.codexExec ? (latest: nil, top: nil) :
            codexBothMtime(now: now, recentCutoff: recentCutoff)
        let dsh = latestBoth(under: "~/.dsh/sessions", suffixes: [".zstd", ".jsonl"], recentCutoff: recentCutoff) {
            ($0 as NSString).lastPathComponent.hasPrefix("session.v") &&
                ($0.hasSuffix(".jsonl.zstd") || $0.hasSuffix(".jsonl"))
        }
        let wb = WorkBuddySource.logDirectories.reduce((nil as Date?, nil as Date?)) { previous, root in
            // tool-results 下是上千个 .txt 工具输出，没有 .jsonl 会话日志 —— 不进去
            let value = walk(root, [".jsonl"], skipDirs: ["tool-results"])
            return (newer(previous.0, value.0), newer(previous.1, value.1))
        }
        let omb = walk("~/.openmausbot/usage", [".jsonl"])
        let ohMyPi = confirmedByProcess.ohMyPi ? (nil, nil) : walk("~/.omp/agent/sessions", [".jsonl"])
        let codeBuddy = confirmedByProcess.codebuddy ? (nil, nil) : walk("~/.codebuddy/traces", [".jsonl"])
        let reasonix = walk("~/.reasonix", ["usage.jsonl"])
        let droid = walk("~/.factory/sessions", [".jsonl", ".json"])

        let openCode = confirmedByProcess.openCodeRun ? nil : openCodeLastActivity()
        let hermes = hermesMtime()
        let zcode = fileMtime("~/.zcode/cli/db/db.sqlite")
        let kiro = fileMtime("~/Library/Application Support/KiroUser/globalStorage/kiro.kiroagent/dev_data/devdata.sqlite")
        let copilot = newer(fileMtime("~/.copilot/cli/state.db"), fileMtime("~/.copilot/state.db"))
        let minimax = fileMtime("~/.minimax/runtime-state.sqlite")
        let qoder = newer(newer(fileMtime("~/.qoder/db.sqlite"), fileMtime("~/.qoder-cn/db.sqlite")),
                          newer(fileMtime("~/Library/Application Support/Qoder/db.sqlite"),
                                fileMtime("~/Library/Application Support/QoderCN/db.sqlite")))
        // 原生和 T3 ACP 会话共用 Antigravity 状态。
        let antigravity = confirmedByProcess.antigravity ? nil : antigravityMtime()

        let activities = [
            SourceActivity(name: "Claude Code", lastActive: claude.latest, topLevel: claude.top,
                           latestSession: claude.file, lastLogWrite: claude.latest),
            SourceActivity(name: "Codex",
                           lastActive: newer(codexFiles.latest, codexTurn?.lastActive),
                           topLevel: newer(codexFiles.top, codexTurn?.lastCompleted), lastLogWrite: codexFiles.latest),
            SourceActivity(name: "DSH", lastActive: dsh.latest, topLevel: dsh.top,
                           latestSession: dsh.file, lastLogWrite: dsh.latest),
            SourceActivity(name: "WorkBuddy", lastActive: wb.0, topLevel: wb.1, lastLogWrite: wb.0),
            SourceActivity(name: "OpenCode", lastActive: openCode, topLevel: openCode),
            SourceActivity(name: "Hermes", lastActive: hermes, topLevel: hermes),
            SourceActivity(name: "ZCode", lastActive: zcode, topLevel: zcode),
            SourceActivity(name: "OpenMausBot", lastActive: omb.0, topLevel: omb.1, lastLogWrite: omb.0),
            SourceActivity(name: "Oh My Pi", lastActive: ohMyPi.0, topLevel: ohMyPi.1, lastLogWrite: ohMyPi.0),
            SourceActivity(name: "CodeBuddy", lastActive: codeBuddy.0, topLevel: codeBuddy.1, lastLogWrite: codeBuddy.0),
            SourceActivity(name: "Reasonix", lastActive: reasonix.0, topLevel: reasonix.1, lastLogWrite: reasonix.0),
            SourceActivity(name: "Droid", lastActive: droid.0, topLevel: droid.1, lastLogWrite: droid.0),
            SourceActivity(name: "Kiro", lastActive: kiro, topLevel: kiro),
            SourceActivity(name: "Copilot CLI", lastActive: copilot, topLevel: copilot),
            SourceActivity(name: "MiniMax Code", lastActive: minimax, topLevel: minimax),
            SourceActivity(name: "Qoder", lastActive: qoder, topLevel: qoder),
            SourceActivity(name: "Antigravity", lastActive: antigravity, topLevel: antigravity, lastLogWrite: antigravity),
        ]
        return (activities, codexTurn)
    }



    /// ACP 常驻，转录可能在回复结束后才出现。会话数据库这里只看写入时间，不读内容或计量。
    static func antigravityMtime(paths: AgentLogPaths = AgentLogPaths()) -> Date? {
        var latest: Date?
        for base in paths.antigravityBases {
            if base.hasSuffix("/antigravity-acp") {
                latest = newer(latest, latestMtime(under: base + "/conversations", suffixes: [".db", ".db-wal"]))
            }
            let root = base + "/brain"
            guard let sessions = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for s in sessions {
                for name in ["transcript_full.jsonl", "transcript.jsonl"] {
                    if let d = fileMtime("\(root)/\(s)/.system_generated/logs/\(name)") {
                        latest = newer(latest, d)
                    }
                }
            }
        }
        return latest
    }

    /// OpenMausBot 最近一次「真的在干活」的写入时间。
    /// 只看实时信号：事件流 ndjson、SQLite 的 -wal、每回合的 usage 行、决策流；
    /// 刻意排除 engine-status.json / ai-checks.json 这类心跳，否则空闲也会被当成运行中。
    public static func openMausBotLastTouch() -> Date? {
        var newest: Date?
        _ = hasOpenMausBotTouch(base: SourcePaths.expand("~/.openmausbot")) { date in
            if newest == nil || date > newest! { newest = date }
            return false
        }
        return newest
    }

    /// 状态只关心有没有近期活动，查询精确时间的调用方则要遍历全部候选。
    static func hasOpenMausBotTouch(base: String, matching: (Date) -> Bool) -> Bool {
        #if os(macOS)
        let fm = FileManager.default
        for dir in ["native", "usage", "decisions"] {
            let root = base + "/" + dir
            guard fm.fileExists(atPath: root),
                  let enumerator = fm.enumerator(at: URL(fileURLWithPath: root),
                                                 includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for case let url as URL in enumerator {
                let p = url.path
                guard p.hasSuffix(".ndjson") || p.hasSuffix(".jsonl") else { continue }
                if let d = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   matching(d) { return true }
            }
        }
        for p in [base + "/messages.db-wal", base + "/runtime.db-wal",
                  base + "/messages.db", base + "/runtime.db"] {
            if let d = fileMtime(p), matching(d) { return true }
        }
        #endif
        return false
    }

    /// OpenMausBot 三态：用 bots.json 里的 unread 回执，而不是靠日志 mtime 猜。
    /// - 0 运行中：45 秒内有用量、事件流或数据库活动
    /// - 1 待阅读：任一 bot 标记 unread = true（用户读过之后它会立刻变 false）
    /// - 2 空闲：其余
    /// 返回 nil 表示没装或读不到 bots.json，调用方回退 mtime 启发式。
    public static func openMausBotState(now: Date = Date()) -> Int? {
        openMausBotState(base: SourcePaths.expand("~/.openmausbot"), now: now)
    }

    static func openMausBotState(base: String, now: Date) -> Int? {
        #if os(macOS)
        let path = base + "/bots.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        // 长任务可能只更新事件流或 SQLite 的 WAL，usage 要等回合结束才写入。
        if hasOpenMausBotTouch(base: base, matching: { now.timeIntervalSince($0) <= 45 }) {
            return 0
        }
        if list.contains(where: { ($0["unread"] as? Bool) == true }) { return 1 }
        return 2
        #else
        return nil
        #endif
    }

    /// 兼容旧接口：是否正在燃烧
    public static func activeSources(now: Date = Date(), window: TimeInterval = defaultWindow) -> [String] {
        activeSources(now: now, window: window, includeTurnDetails: true)
    }

    package static func activeSources(now: Date = Date(), window: TimeInterval = defaultWindow,
                                      includeTurnDetails: Bool,
                                      cliProcesses: CLIProcessState? = nil) -> [String] {
        let cli = cliProcesses ?? runningCLIs()
        let activities = snapshot(now: now, includeTurnDetails: includeTurnDetails).activities
        return activeNames(activities, cli: cli, now: now, window: window)
    }

    /// 只供一次性 activity 命令使用。进程已确认活跃时省去查库和日志遍历，
    /// 这种不完整的快照不能写进 watch 和 App 共用的缓存。
    package static func activeSourcesOnce(now: Date = Date(), cliProcesses: CLIProcessState? = nil) -> [String] {
        let cli = cliProcesses ?? runningCLIs()
        let activities = computeSnapshot(now: now, includeTurnDetails: false, confirmedByProcess: cli).activities
        return activeNames(activities, cli: cli, now: now, window: defaultWindow)
    }

    private static func activeNames(_ activities: [SourceActivity], cli: CLIProcessState,
                                    now: Date, window: TimeInterval) -> [String] {
        activities.compactMap { item in
            if item.name == "WorkBuddy", let st = workBuddyState(now: now, includeUnread: false) {
                return st == 0 ? item.name : nil
            }
            // OpenMausBot 长回合期间 usage 文件不更新，但事件流/数据库在持续写入；
            // 不能只看 usage 文件时间，要与悬浮坞共用同一套三态判定。
            if item.name == "OpenMausBot", let st = openMausBotState(now: now) {
                return st == 0 ? item.name : nil
            }
            if item.name == "Antigravity", cli.antigravity { return item.name }
            if item.name == "CodeBuddy", cli.codebuddy { return item.name }
            if item.name == "Oh My Pi", cli.ohMyPi { return item.name }
            if item.name == "Codex", cli.codexExec { return item.name }
            if item.name == "Claude Code", cli.claudePrint { return item.name }
            if item.name == "OpenCode", cli.openCodeRun { return item.name }
            if let d = item.lastActive, now.timeIntervalSince(d) <= window { return item.name }
            return nil
        }
    }

    /// 正在运行的 CLI 进程状态。有些工具只在整轮结束时才落盘（Antigravity CLI 的 transcript
    /// 在回复完成后才写），或者一次生成可以超过 60 秒没有新写入（CodeBuddy CLI），
    /// 只看日志 mtime 会「跑完才亮灯」或中途熄灯；进程在才算真正在跑。
    public struct CLIProcessState: Sendable {
        public var antigravity = false
        public var codebuddy = false
        /// `omp --print` 非交互任务在跑（这类调用整轮结束才写会话日志）
        public var ohMyPi = false
        /// `codex exec` 非交互子任务在跑（`--ephemeral` 不写会话日志，也不进任务库）
        public var codexExec = false
        /// `claude -p/--print` 非交互任务在跑（`--no-session-persistence` 完全不写日志）
        public var claudePrint = false
        /// `opencode run` / `-p` 非交互任务在跑（用量数据库在结束时才更新）
        public var openCodeRun = false
    }

    /// 扫描进程表：所有可能被其它 agent 以非交互方式拉起、且在运行期间日志/数据库更新
    /// 不及时的 CLI（Antigravity、CodeBuddy、Oh My Pi、Codex、Claude Code、OpenCode）。
    /// 实测 600+ 进程约 3–6ms，只在活动轮询里调用。
    public static func runningCLIs() -> CLIProcessState {
        #if os(macOS)
        var out = CLIProcessState()
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard n > 0 else { return out }
        var pathBuf = [CChar](repeating: 0, count: 4096)
        for i in 0..<min(n, pids.count) {
            let pid = pids[i]
            guard pid > 0 else { continue }
            let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            guard len > 0 else { continue }
            let path = String(cString: pathBuf)
            let base = (path as NSString).lastPathComponent.lowercased()
            let lowerPath = path.lowercased()
            let maybeAgy = path.hasSuffix("/agy")
            let maybeOmp = path.hasSuffix("/omp")
            let maybeCodex = base == "codex" || base == "codex.exe"
            let maybeOpenCode = base == "opencode" || base == "opencode.exe"
            // Claude Code 的 npm 原生二进制叫 claude.exe；原生安装器则落在
            // ~/.local/share/claude/versions/<版本号>，两种都要覆盖。
            let maybeClaude = base == "claude" || base == "claude.exe"
                || lowerPath.contains("/claude/versions/")
            let maybeNode = base.contains("node") || base.contains("codebuddy") || base.contains("bun")
            guard maybeAgy || maybeOmp || maybeCodex || maybeOpenCode || maybeClaude || maybeNode else { continue }
            // AI 复盘/问数会拉起本机的 codex / claude / opencode 子进程；那是 TokenMeter
            // 自己在分析用量，不是用户发起的任务，不能点亮对应工具的运行中状态。
            if isTokenMeterOwnedProcess(pid) { continue }

            let arguments = processArguments(pid: pid)
            let argvBase = arguments.first.map { ($0 as NSString).lastPathComponent.lowercased() } ?? ""
            if maybeAgy || argvBase == "agy" {
                // 常驻 ACP 连接、Web UI（--hub）、额度查询（usage）与空闲交互 TUI 都不能证明有任务在运行。
                if isActiveAgyCommand(arguments) { out.antigravity = true }
            } else if maybeOmp || argvBase == "omp" {
                // Oh My Pi 的 --print 非交互模式整轮结束前不写会话日志，只看 mtime 会在长请求里熄灯；
                // 进程还在跑就说明这一轮在工作。
                if isActiveOmpCommand(arguments) { out.ohMyPi = true }
            } else if maybeCodex || argvBase == "codex" {
                // 嵌套 codex exec（尤其 --ephemeral）不写会话文件，任务库也没有对应记录。
                if isActiveCodexExecCommand(arguments) { out.codexExec = true }
            } else if maybeClaude || argvBase == "claude" || argvBase == "claude.exe" {
                // 常驻 stream-json SDK 进程不带 --print，不会被当成一次任务。
                if isActiveClaudePrintCommand(arguments) { out.claudePrint = true }
            } else if maybeOpenCode || argvBase == "opencode" {
                // 常驻后台服务 opencode serve --service 不算任务。
                if isActiveOpenCodeRunCommand(arguments) { out.openCodeRun = true }
            } else if maybeNode {
                if arguments.contains(where: { $0.lowercased().contains("codebuddy") }) {
                    out.codebuddy = true
                }
            }
            if out.antigravity && out.codebuddy && out.ohMyPi
                && out.codexExec && out.claudePrint && out.openCodeRun { break }
        }
        return out
        #else
        return CLIProcessState()
        #endif
    }

    /// 当前进程的祖先里是否有 TokenMeter App 或 CLI 本体。
    static func isTokenMeterOwnedProcess(_ pid: pid_t) -> Bool {
        var current = pid
        for _ in 0..<8 {
            guard let parent = parentPID(of: current), parent > 1 else { return false }
            if let path = executablePath(of: parent) {
                let base = (path as NSString).lastPathComponent.lowercased()
                if base == "tokenmeter" { return true }
            }
            current = parent
        }
        return false
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard result == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    /// Antigravity CLI 非交互任务：`-p` / `--print` / `--prompt`。
    /// 空闲交互 TUI（无参数）、`acp`、`usage`、`--hub` 常驻服务本身不含 print 参数，不会被算进来；
    /// 再排除 `--prompt-interactive` 与 help/version 瞬时命令。
    static func isActiveAgyCommand(_ arguments: [String]) -> Bool {
        let args = Array(arguments.dropFirst())
        if args.contains(where: { $0 == "--help" || $0 == "-h" || $0 == "--version" || $0 == "-v" }) { return false }
        if args.contains(where: { $0 == "--prompt-interactive" || $0 == "-i" }) { return false }
        return args.contains("-p") || args.contains("--print") || args.contains("--prompt")
            || args.contains(where: { $0.hasPrefix("--prompt=") })
    }

    /// `omp --print` / `-p`（非交互模式）进程在跑 = 这一轮正在工作。
    /// 排除常驻 worker daemon、空闲的交互 TUI（只写着 omp）与 --help/--version 等瞬时命令。
    static func isActiveOmpCommand(_ arguments: [String]) -> Bool {
        let args = Array(arguments.dropFirst())
        if args.contains(where: { $0.hasPrefix("__omp_") }) { return false }
        if args.contains("--version") || args.contains("-v") || args.contains("--help") || args.contains("-h") { return false }
        return args.contains("--print") || args.contains("-p")
    }

    /// `codex exec ...` 非交互任务在跑 = 这一轮正在工作。
    /// 排除常驻 `app-server` / MCP server / daemon 与 help/version；
    /// 也排除 Codex 桌面端自己定期发起的后台任务（见 `codexInternalThreadSources`）。
    static func isActiveCodexExecCommand(_ arguments: [String]) -> Bool {
        let args = Array(arguments.dropFirst())
        if args.contains(where: { $0 == "--help" || $0 == "-h" || $0 == "--version" || $0 == "-V" || $0 == "-v" }) { return false }
        if args.contains(where: {
            $0 == "app-server" || $0 == "exec-server" || $0 == "mcp-server" || $0 == "mcp"
                || $0 == "daemon" || $0 == "__daemon"
        }) { return false }
        if let source = codexThreadSource(arguments), codexInternalThreadSources.contains(source) {
            return false
        }
        return args.contains("exec")
    }

    /// Codex 桌面端内部后台任务的 `--thread-source` 分类。它们会以 `codex exec --ephemeral`
    /// 的形式周期性跑起来，但不是用户发起的任务，不能点亮「运行中」呼吸灯：
    /// - `computer_history`：Skysight 的电脑历史记忆摘要（SkyComputerUseService 每隔一两分钟拉起一次）
    /// - `memory_consolidation`：Codex 自己的记忆整理
    static let codexInternalThreadSources: Set<String> = ["computer_history", "memory_consolidation"]

    /// 取 `--thread-source` 的值（支持 `--thread-source X` 与 `--thread-source=X` 两种写法）
    static func codexThreadSource(_ arguments: [String]) -> String? {
        let args = Array(arguments.dropFirst())
        if let i = args.firstIndex(of: "--thread-source"), i + 1 < args.count {
            return args[i + 1].lowercased()
        }
        if let v = args.first(where: { $0.hasPrefix("--thread-source=") }) {
            return String(v.dropFirst("--thread-source=".count)).lowercased()
        }
        return nil
    }

    /// `claude -p` / `claude --print` 非交互任务在跑 = 这一轮正在工作。
    /// 排除长驻的 stream-json SDK 进程（不带 --print）、交互 TUI 与 help/version。
    static func isActiveClaudePrintCommand(_ arguments: [String]) -> Bool {
        let args = Array(arguments.dropFirst())
        if args.contains(where: { $0 == "--help" || $0 == "-h" || $0 == "--version" || $0 == "-v" }) { return false }
        return args.contains("--print") || args.contains("-p")
    }

    /// `opencode run` 或 `opencode -p/--prompt` 非交互任务在跑 = 这一轮正在工作。
    /// 排除常驻后台服务 `opencode serve --service`、web/acp/mcp、交互 TUI 与 help/version。
    static func isActiveOpenCodeRunCommand(_ arguments: [String]) -> Bool {
        let args = Array(arguments.dropFirst())
        if args.contains(where: { $0 == "--help" || $0 == "-h" || $0 == "--version" || $0 == "-v" }) { return false }
        let hasPromptFlag = args.contains("-p") || args.contains("--prompt")
            || args.contains(where: { $0.hasPrefix("--prompt=") })
        // 跳过全局 flag，找到第一个位置参数（子命令或目录）；避免
        // `opencode serve` 或 `opencode /path/run` 被 prompt 里的词误伤。
        let valueFlags: Set<String> = ["--server", "--session", "-s", "--prompt", "-p", "--log-level",
                                       "--log-file", "--model", "-m", "--agent", "--format"]
        var firstPositional: String?
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                i += 1
                if i < args.count { firstPositional = args[i] }
                break
            }
            if arg.hasPrefix("-") {
                i += valueFlags.contains(arg) ? 2 : 1
                continue
            }
            firstPositional = arg
            break
        }
        if firstPositional == "run" { return true }
        return hasPromptFlag
    }

    /// 读取进程命令行参数（KERN_PROCARGS2）。读不到（权限/已退出）返回空数组。
    static func processArguments(pid: pid_t) -> [String] {
        #if os(macOS)
        var mib: [Int32] = [CTL_KERN, 49 /* KERN_PROCARGS2 */, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, argc < 4096 else { return [] }
        let bytes = buf.prefix(size)
        var idx = MemoryLayout<Int32>.size
        func skipZeros() { while idx < bytes.count, bytes[idx] == 0 { idx += 1 } }
        func readCString() -> String? {
            let start = idx
            while idx < bytes.count, bytes[idx] != 0 { idx += 1 }
            guard idx > start else { return nil }
            let s = String(decoding: bytes[start..<idx], as: UTF8.self)
            idx += 1
            return s
        }
        _ = readCString()   // exec_path
        skipZeros()
        var args: [String] = []
        for _ in 0..<argc {
            guard let a = readCString() else { break }
            args.append(a)
        }
        return args
        #else
        return []
        #endif
    }

    /// Codex 精确 turn 状态：新版 Codex（CLI/Desktop）把每轮对话记在 thread_history sqlite 里，
    /// status = inProgress / completed。比「日志 mtime」可靠得多——
    /// 被继续的会话会写回旧日期目录（如 sessions/2026/11/05/），只扫今天/昨天会完全看不到。
    public static func codexTurnState(now: Date = Date()) -> (running: Bool, lastActive: Date?, lastCompleted: Date?)? {
        codexTurnState(now: now, includeDetails: true)
    }

    private static func codexTurnState(now: Date, includeDetails: Bool)
        -> (running: Bool, lastActive: Date?, lastCompleted: Date?)? {
        #if os(macOS)
        let path = NSString(string: "~/.codex/thread_history_1.sqlite").expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let db = SourceDatabase.open(path) else { return nil }
        defer { sqlite3_close(db) }
        func scalar(_ sql: String) -> Int64? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return sqlite3_column_type(stmt, 0) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 0)
        }
        let nowSec = Int64(now.timeIntervalSince1970)
        let running = includeDetails && (scalar("SELECT COUNT(*) FROM thread_turns WHERE status='inProgress' AND started_at > \(nowSec - 7200)") ?? 0) > 0
        let lastActive = scalar("SELECT MAX(COALESCE(completed_at, started_at)) FROM thread_turns").map { Date(timeIntervalSince1970: Double($0)) }
        guard includeDetails else { return (false, lastActive, nil) }
        let lastCompleted = scalar("SELECT MAX(completed_at) FROM thread_turns WHERE status='completed'").map { Date(timeIntervalSince1970: Double($0)) }
        return (running, lastActive, lastCompleted)
        #else
        return nil
        #endif
    }

    /// WorkBuddy 三态（macOS，基于 sessions 表真实状态；其他平台 nil 回退 mtime 启发式）：
    /// 0 运行中 = status working / active 且 60s 内活动；
    /// 1 待阅读 = 24h 内未读回执 / 最近 10min 内有 completed 会话；
    /// 2 空闲 = 其余（背景同步写日志不再误判）
    /// 读取 Claude Code hooks 写入的状态（最精确的信号来源）。
    /// 返回 nil 表示没装 hook 或状态太旧，调用方回退到日志解析。
    public static func claudeHookState(now: Date = Date()) -> (running: Bool, at: Date, cwd: String)? {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter", isDirectory: true)
            .appendingPathComponent("claude-state.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let sessions = obj["sessions"] as? [String: Any], !sessions.isEmpty else { return nil }

        var anyRunning = false
        var newest: Date?
        var cwd = ""
        for (_, value) in sessions {
            guard let e = value as? [String: Any],
                  let at = (e["at"] as? Double) ?? (e["at"] as? NSNumber)?.doubleValue else { continue }
            let date = Date(timeIntervalSince1970: at)
            // 单会话超时视为已失效（崩溃/强退时不会再收到 Stop）。
            // 取 30 分钟：用户提交后到 Stop 之间可能有大段「纯思考」没有工具事件，
            // 窗口太短会在任务进行中误判成已结束。
            guard now.timeIntervalSince(date) < 1800 else { continue }
            if (e["running"] as? Bool) == true { anyRunning = true }
            if newest == nil || date > newest! {
                newest = date
                cwd = (e["cwd"] as? String) ?? ""
            }
        }
        guard let last = newest else { return nil }
        return (anyRunning, last, cwd)
    }

    /// Claude Code 是否正被「Obsidian 插件（如 Claudian）」查看。
    /// 这类客户端跑在 Obsidian 里，前台 App 永远是 Obsidian，只能靠
    /// 「最新会话的工作目录是个装了 claudian 插件的 vault」来推断。
    public static func claudeViewedInObsidian(frontName: String?, frontBundle: String?) -> Bool {
        let front = [frontName ?? "", frontBundle ?? ""].joined(separator: " ").lowercased()
        guard front.contains("obsidian") else { return false }
        guard let vault = newestClaudeProjectPath() else { return false }
        return vaultHasClaudianPlugin(vault)
    }

    private static let cacheLock = NSLock()
    private static var claudeVaultCache: (at: Date, path: String?)?

    /// 从会话日志开头提取 cwd（只读前 256KB）
    static func cwdFromLog(_ path: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 256 * 1024) else { return nil }
        for line in LineReader.split(data) {
            guard line.contains("\"cwd\"") else { continue }
            if let o = JSONUtil.object(line), let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty {
                return cwd
            }
        }
        return nil
    }

    /// 最新 Claude 会话所属项目路径（由 projects 目录名解码，缓存 30 秒）
    public static func newestClaudeProjectPath() -> String? {
        let now = Date()
        if let hit = cacheLock.withLock({ claudeVaultCache }), now.timeIntervalSince(hit.at) < 30 { return hit.path }
        let base = SourcePaths.expand("~/.claude/projects")
        var newest: (dir: String, mtime: Date)?
        if let projects = try? FileManager.default.contentsOfDirectory(atPath: base) {
            for project in projects {
                let dir = base + "/" + project
                guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                for f in files where f.hasSuffix(".jsonl") {
                    guard let m = SourcePaths.mtime(dir + "/" + f) else { continue }
                    if newest == nil || m > newest!.mtime { newest = (dir, m) }
                }
            }
        }
        // 目录名编码有损（中文会变成 ----），直接读日志里的 cwd 更可靠
        var path: String?
        if let dir = newest?.dir,
           let files = try? FileManager.default.contentsOfDirectory(atPath: dir),
           let newestFile = files.filter({ $0.hasSuffix(".jsonl") })
               .max(by: { (SourcePaths.mtime(dir + "/" + $0) ?? .distantPast) < (SourcePaths.mtime(dir + "/" + $1) ?? .distantPast) }) {
            path = Self.cwdFromLog(dir + "/" + newestFile)
        }
        cacheLock.withLock { claudeVaultCache = (now, path) }
        return path
    }

    private static var claudianCache: [String: (at: Date, has: Bool)] = [:]

    /// 该目录是否装了 claudian 插件（缓存 60 秒）
    public static func vaultHasClaudianPlugin(_ path: String) -> Bool {
        let now = Date()
        if let c = cacheLock.withLock({ claudianCache[path] }), now.timeIntervalSince(c.at) < 60 { return c.has }
        let plugins = path + "/.obsidian/plugins"
        var has = false
        if let names = try? FileManager.default.contentsOfDirectory(atPath: plugins) {
            has = names.contains { $0.lowercased().contains("claudian") }
        }
        cacheLock.withLock { claudianCache[path] = (now, has) }
        return has
    }

    /// Claude Code 是否仍在推进：读最新会话日志尾部，看最后一条事件的语义。
    /// - assistant.stop_reason == tool_use ⇒ 在跑工具（运行中）
    /// - assistant.stop_reason == end_turn / max_tokens ⇒ 本轮已结束
    /// - user 里带 tool_result ⇒ 工具刚返回，agent 会继续
    /// 返回 nil 表示无法判断（回退到日志时间）。
    public static func claudeTaskRunning(now: Date = Date()) -> Bool? {
        #if os(macOS)
        let base = SourcePaths.expand("~/.claude/projects")
        guard let projects = try? FileManager.default.contentsOfDirectory(atPath: base) else { return nil }
        var newest: (path: String, mtime: Date)?
        for project in projects {
            let dir = base + "/" + project
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for f in files where f.hasSuffix(".jsonl") {
                let p = dir + "/" + f
                guard let m = SourcePaths.mtime(p) else { continue }
                if newest == nil || m > newest!.mtime { newest = (p, m) }
            }
        }
        guard let target = newest else { return nil }
        return claudeTaskRunning(now: now, target: target)
        #else
        return nil
        #endif
    }

    private static func claudeTaskRunning(now: Date, target: (path: String, mtime: Date)) -> Bool? {
        #if os(macOS)
        // 超过 15 分钟没有任何写入，必然已结束
        if now.timeIntervalSince(target.mtime) > 900 { return false }

        guard let fh = FileHandle(forReadingAtPath: target.path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return nil }
        let window: UInt64 = 256 * 1024
        let start: UInt64 = size > window ? size - window : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return nil }

        var lines = LineReader.split(data)
        if start > 0, !lines.isEmpty { lines.removeFirst() }   // 首行可能被截断
        for line in lines.reversed() {
            guard let o = JSONUtil.object(line), let type = JSONUtil.string(o, "type") else { continue }
            switch type {
            case "assistant":
                guard let msg = JSONUtil.dict(o, "message") else { continue }
                let stop = JSONUtil.string(msg, "stop_reason") ?? ""
                if stop.contains("tool") { return true }       // 正在等工具结果
                return false                                   // end_turn / max_tokens 等
            case "user":
                // 工具返回后 agent 会继续；真实用户提问同理
                return true
            case "result", "last-prompt":
                return false
            default:
                continue
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    /// OpenCode 最近一次「真正产出用量」的时间。
    /// 不能用 opencode.db 的文件修改时间：OpenChamber 关闭后它拉起的 serve 进程仍在后台
    /// 做 WAL 检查点等写入，mtime 会持续变化，导致没在用时也闪成"运行中"。
    public static func openCodeLastUsage() -> Date? {
        #if os(macOS)
        let path = SourcePaths.expand("~/.local/share/opencode/opencode.db")
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let db = SourceDatabase.open(path) else { return nil }
        defer { sqlite3_close(db) }
        func maxTime(_ sql: String) -> Int64? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW,
                  sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return nil }
            return sqlite3_column_int64(stmt, 0)
        }
        // 只读 time_created / type 两列，不触碰 data 大字段
        let newer = maxTime("SELECT MAX(time_created) FROM session_message WHERE type='assistant'")
        let older = maxTime("SELECT MAX(time_created) FROM message")
        guard let ms = [newer, older].compactMap({ $0 }).max() else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
        #else
        return nil
        #endif
    }

    /// OpenCode 的活动时间：优先「真实用量时间」，取不到才退回数据库 mtime
    static func openCodeLastActivity() -> Date? {
        openCodeLastUsage() ?? fileMtime("~/.local/share/opencode/opencode.db")
    }

    /// WorkBuddy 三态。
    /// 注意：DB 的 last_activity_at 只在若干事件点更新（实测可落后 3 分钟以上），
    /// 单靠它会把正在跑的长任务判成空闲；真正的活跃信号是 traces 目录里持续追加的日志。
    public static func workBuddyState(now: Date = Date()) -> Int? {
        workBuddyState(now: now, includeUnread: true)
    }

    package static func workBuddyState(now: Date, includeUnread: Bool) -> Int? {
        #if os(macOS)
        let path = NSString(string: "~/.workbuddy/workbuddy.db").expandingTildeInPath
        return workBuddyState(path: path, now: now, includeUnread: includeUnread)
        #else
        return nil
        #endif
    }

    #if os(macOS)
    static func workBuddyState(path: String, now: Date, includeUnread: Bool = true) -> Int? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let db = SourceDatabase.open(path) else { return nil }
        defer { sqlite3_close(db) }
        func scalar(_ sql: String) -> Int64? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return sqlite3_column_int64(stmt, 0)
        }
        func hasTable(_ name: String) -> Bool {
            var stmt: OpaquePointer?
            let sql = "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='\(name)'"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return false }
            return sqlite3_column_int64(stmt, 0) > 0
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let freshWindow: Int64 = 180_000   // 3 分钟：容住 DB 活动时间的滞后

        // 判据只信数据库里的真实状态字段，不看文件 mtime。
        //
        // 之前用过「workbuddy.db / -wal / -shm 的 mtime 在 15 秒内变过 = 在运行」，
        // 实测是错的：WorkBuddy 的后台进程（Electron、浏览器扩展 native host、
        // MCP bridge）会反复打开数据库做**读**操作，每次都刷新 mtime，
        // 而 WAL 文件大小始终是 0 字节——一个字节都没写进去。
        // 结果就是没跑任务也一直亮呼吸灯。
        //
        // 现在只认两种证据：
        //   ① automation_runtime_state.running = 1（定时任务的官方运行标志）
        //   ② sessions 里有 status='working' 的会话，且 3 分钟内有活动
        // 缺证据就判为空闲。漏判只是显示偏保守，误判才是真正误导用户的问题。

        if hasTable("automation_runtime_state"),
           scalar("SELECT 1 FROM automation_runtime_state WHERE running = 1 LIMIT 1") != nil {
            return 0
        }
        if let last = scalar("SELECT MAX(last_activity_at) FROM sessions WHERE status='working'"),
           last > 0, nowMs - last <= freshWindow {
            return 0
        }
        // activeSources 只区分是否运行。保留上方的 nil，让无法开库时仍按日志时间判断。
        guard includeUnread else { return 2 }
        // ② 待阅读：有未读会话（24 小时内活动过的）
        if scalar("SELECT 1 FROM sessions WHERE unread = 1 AND last_activity_at > \(nowMs - 86_400_000) LIMIT 1") != nil {
            return 1
        }
        return 2
    }
    #endif

    /// traces 目录里是否还有近期写入（缓存 10 秒，避免每轮都 stat 数百个文件）
    private static var tracesCache: (at: Date, active: Bool)?
    public static func workBuddyTracesActive(now: Date = Date(), window: TimeInterval = 120) -> Bool {
        if let c = cacheLock.withLock({ tracesCache }), now.timeIntervalSince(c.at) < 10 { return c.active }
        let fm = FileManager.default
        let base = SourcePaths.expand("~/.workbuddy/traces")
        var newest: Date?
        if let names = try? fm.contentsOfDirectory(atPath: base) {
            for name in names {
                let dir = base + "/" + name
                guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for f in files where f.hasSuffix(".jsonl") {
                    let p = dir + "/" + f
                    if let m = try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date,
                       m > (newest ?? .distantPast) { newest = m }
                }
            }
        }
        let active = newest.map { now.timeIntervalSince($0) <= window } ?? false
        cacheLock.withLock { tracesCache = (now, active) }
        return active
    }

    /// WorkBuddy 真实已读态：sessions.unread=1 的会话数（macOS；其他平台 0）
    public static func workBuddyUnreadCount() -> Int {
        #if os(macOS)
        let path = NSString(string: "~/.workbuddy/workbuddy.db").expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        guard let db = SourceDatabase.open(path) else { return 0 }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sessions WHERE unread = 1", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
        #else
        return 0
        #endif
    }

    /// Hermes 只看根库与 profiles/*/state.db（不递归 ~/.hermes，那里有十万级无关文件）
    /// Hermes 只看根库与 profiles/*/state.db。
    /// 路径逻辑在此内联（不依赖 HermesSource）：后者依赖 SQLite3，仅 macOS 编译，
    /// 早期直接调用会让 Linux/Windows 编译失败。
    private static func hermesMtime() -> Date? {
        let fm = FileManager.default
        var paths = [SourcePaths.expand("~/.hermes/state.db")]
        let profiles = SourcePaths.expand("~/.hermes/profiles")
        if let names = try? fm.contentsOfDirectory(atPath: profiles) {
            paths += names.map { profiles + "/" + $0 + "/state.db" }
        }
        var latest: Date?
        for path in paths where fm.fileExists(atPath: path) {
            latest = newer(latest, fileMtime(path))
        }
        return latest
    }

    /// Codex 只扫今天/昨天的日期目录，一次遍历同时算出 latest 与 topLevel
    private static func codexBothMtime(now: Date, recentCutoff: Date?) -> (latest: Date?, top: Date?) {
        let cal = Calendar.current
        var latest: Date?
        var top: Date?
        for offset in 0...1 {
            guard let day = cal.date(byAdding: .day, value: -offset, to: now) else { continue }
            let comps = cal.dateComponents([.year, .month, .day], from: day)
            let dir = String(format: "~/.codex/sessions/%04d/%02d/%02d", comps.year!, comps.month!, comps.day!)
            let r = latestBoth(under: dir, suffixes: [".jsonl", ".zst"], recentCutoff: recentCutoff)
            latest = newer(latest, r.latest)
            top = newer(top, r.top)
        }
        return (latest, top)
    }

    private static func codexMtime(now: Date, topLevelOnly: Bool, recentCutoff: Date) -> Date? {
        let cal = Calendar.current
        var latest: Date?
        for offset in 0...1 {
            guard let day = cal.date(byAdding: .day, value: -offset, to: now) else { continue }
            let comps = cal.dateComponents([.year, .month, .day], from: day)
            let dir = String(format: "~/.codex/sessions/%04d/%02d/%02d", comps.year!, comps.month!, comps.day!)
            let d = topLevelOnly
                ? latestTopLevelMtime(under: dir, suffixes: [".jsonl", ".zst"], recentCutoff: recentCutoff)
                : latestMtime(under: dir, suffixes: [".jsonl", ".zst"])
            if let d, latest == nil || d > latest! { latest = d }
        }
        return latest
    }

    /// 顶层会话的最后写入时间：只对「近期被写入」的文件读头部判子智能体，
    /// 更早的文件直接按 mtime 计入（不可能是最大值来源，省掉全部文件 IO）
    private static func latestTopLevelMtime(under dir: String, suffixes: [String], recentCutoff: Date) -> Date? {
        let fm = FileManager.default
        let path = SourcePaths.expand(dir)
        guard fm.fileExists(atPath: path),
              let enumerator = fm.enumerator(at: URL(fileURLWithPath: path),
                                             includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var recent: [(String, Date)] = []
        var olderMax: Date?
        for case let url as URL in enumerator {
            let p = url.path
            guard suffixes.contains(where: p.hasSuffix) else { continue }
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            if v >= recentCutoff { recent.append((p, v)) }
            else if olderMax == nil || v > olderMax! { olderMax = v }
        }
        var latest = olderMax
        for (p, v) in recent.sorted(by: { $0.1 > $1.1 }) {
            if isSubagentFile(p) { continue }
            if latest == nil || v > latest! { latest = v }
            break
        }
        return latest
    }

    /// 一次遍历同时算出「最新活动时间」和「最新顶层时间」。
    /// 原来 latestMtime / latestTopLevelMtime 各走一遍目录树，
    /// 而 activitySnapshot 对每个源都两个都要 —— 等于每次轮询把上万个文件 stat 两遍。
    /// recentCutoff 为 nil 时只取最新活动，不筛选顶层会话或读取日志头。
    /// skipDirs：不进这些名字的子目录（如 WorkBuddy 的 tool-results 下上千个 .txt）。
    private static func latestBoth(under dir: String, suffixes: [String],
                                   recentCutoff: Date?, skipDirs: Set<String> = [],
                                   candidate: ((String) -> Bool)? = nil)
            -> (latest: Date?, top: Date?, file: (path: String, mtime: Date)?) {
        let fm = FileManager.default
        let path = SourcePaths.expand(dir)
        guard fm.fileExists(atPath: path),
              let enumerator = fm.enumerator(at: URL(fileURLWithPath: path),
                                             includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return (nil, nil, nil)
        }
        var file: (path: String, mtime: Date)?
        var latest: Date?
        var olderMax: Date?
        var recent: [(String, Date)] = []
        for case let url as URL in enumerator {
            if !skipDirs.isEmpty, url.hasDirectoryPath, skipDirs.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let p = url.path
            guard suffixes.contains(where: p.hasSuffix) else { continue }
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { continue }
            if latest == nil || v > latest! { latest = v }
            guard let recentCutoff else { continue }
            if let candidate, v > (file?.mtime ?? .distantPast), candidate(p) { file = (p, v) }
            if v >= recentCutoff {
                recent.append((p, v))
            } else if olderMax == nil || v > olderMax! {
                olderMax = v
            }
        }
        var top = olderMax
        if !recent.isEmpty {
            for (p, v) in recent.sorted(by: { $0.1 > $1.1 }) {
                if isSubagentFile(p) { continue }
                if top == nil || v > top! { top = v }
                break
            }
        }
        return (latest, top, file)
    }

    private static func latestMtime(under dir: String, suffixes: [String]) -> Date? {
        let fm = FileManager.default
        let path = SourcePaths.expand(dir)
        guard fm.fileExists(atPath: path),
              let enumerator = fm.enumerator(at: URL(fileURLWithPath: path),
                                             includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var latest: Date?
        for case let url as URL in enumerator {
            let p = url.path
            guard suffixes.contains(where: p.hasSuffix) else { continue }
            if let v = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                if latest == nil || v > latest! { latest = v }
            }
        }
        return latest
    }

    /// 是否为子智能体（subagent）产生的会话文件 —— 这些不计入"任务是否结束"
    private static func isSubagentFile(_ path: String) -> Bool {
        // 路径级标记（Claude Code 的 subagents/ 子目录、DSH 的 subagent 分区）
        let lower = path.lowercased()
        if lower.contains("/subagent") || lower.contains("subagents/") || lower.contains("-sub-") { return true }
        // 压缩文件不做明文 UTF-8 头部搜索
        if lower.hasSuffix(".zst") || lower.hasSuffix(".zstd") { return false }
        // 内容级标记（Codex session_meta.thread_source == "subagent" 或含 parent_thread_id）
        // 只读文件头部，判断代价极低
        guard let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 65536), !head.isEmpty else { return false }
        let text = String(decoding: head, as: UTF8.self)
        return text.contains(#""thread_source":"subagent""#)
            || text.contains(#""source":{"subagent""#)
            || text.contains(#""type":"subagent""#)
    }

    private static func fileMtime(_ path: String) -> Date? {
        let p = SourcePaths.expand(path)
        return try? URL(fileURLWithPath: p).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func newer(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
        case let (a?, b?): return a > b ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }
}
