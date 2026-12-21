#if os(macOS)
import SwiftUI
import Darwin
import AppKit
import ServiceManagement
import Combine
@preconcurrency import TokenMeterCore

/// 应用入口：NSStatusItem 承载菜单栏图标（左键面板 / 右键菜单）
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?
    private var model: AppModel?

    func applicationWillTerminate(_ notification: Notification) {
        // 记录退出时间：下次启动时用它把「关机前就完成」的任务直接判为已读
        model?.noteRunEnd()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // 常驻菜单栏应用必须显式关闭 macOS 的自动终止/突然终止。
        //
        // 不关闭会出现「明明没退出，图标自己消失了」：LSUIElement 应用在
        // macOS 10.7+ SDK 下**默认支持自动终止**，规则是「没有可见窗口 + 空闲 → 系统可回收」。
        // TokenMeter 的窗口全是临时面板（悬浮坞收起、主面板关掉后都不算可见窗口），
        // 所以很容易被判定为可回收。
        //
        // 实测证据（2026-12-12 22:51~22:52）：
        //   22:51:58  _kLSApplicationWouldBeTerminatedByTALKey = 1
        //   22:52:04  launchservicesd 撤销断言
        //   22:52:05  进程退出，RBSProcessExitContext = unknown（不是崩溃，是系统回收）
        // 近 24 小时该标记触发 14 次，只是之前系统没真动手。
        ProcessInfo.processInfo.disableAutomaticTermination("TokenMeter 是常驻菜单栏应用")
        ProcessInfo.processInfo.disableSuddenTermination()
        // 调试：启动即展开面板，避免自动化点击菜单栏图标带来的不稳定
        if ProcessInfo.processInfo.environment["TOKENMETER_SHOW_PANEL"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.statusBar?.showPanel()
            }
        }
        // 自测用：按顺序切换悬浮坞状态，验证「关掉后还能再打开」
        if let seq = ProcessInfo.processInfo.environment["TOKENMETER_DOCK_SEQ"] {
            let steps = seq.split(separator: ",").map(String.init)
            for (i, step) in steps.enumerated() {
                let delay: Double = 9.0 + Double(i) * 2.5
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let model = self?.model else { return }
                    // 支持 side:xxx / style:xxx 两种指令，方便自测坞的重建路径
                    if step.hasPrefix("style:") {
                        model.dockStyle = String(step.dropFirst("style:".count))
                    } else if step.hasPrefix("side:") {
                        model.sideDock = String(step.dropFirst("side:".count))
                    } else {
                        model.sideDock = step
                    }
                    let shown: Bool = model.dockControllerForTest.isShowing
                    let text: String = "DBG dock seq step=\(step) → \(shown ? "显示" : "隐藏")\n"
                    FileHandle.standardError.write(Data(text.utf8))
                }
            }
        }
        // 自测用：TOKENMETER_CLEANUP_OUT=<路径> 时把「残留副本扫描 + 清理」结果写成文本
        if let out = ProcessInfo.processInfo.environment["TOKENMETER_CLEANUP_OUT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                let before = AppModel.findInstalledCopies()
                let removed = AppModel.cleanupStrayCopies()
                let after = AppModel.findInstalledCopies()
                let text = "before(\(before.count)): \(before.joined(separator: "\n"))\n"
                    + "removed=\(removed)\n"
                    + "after(\(after.count)): \(after.joined(separator: "\n"))\n"
                try? text.write(toFile: out, atomically: true, encoding: .utf8)
                FileHandle.standardError.write(Data("DBG cleanup wrote \(out)\n".utf8))
            }
        }
        // 自测用：TOKENMETER_SHOW_RECEIPT=1 时自动点开小票预览
        if ProcessInfo.processInfo.environment["TOKENMETER_SHOW_RECEIPT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                NotificationCenter.default.post(name: .tokenMeterOpenReceipt, object: nil)
            }
        }
        // 自测用：TOKENMETER_UNPRICED_OUT=<路径> 时把各范围的未定价模型列表写成文本
        if let out = ProcessInfo.processInfo.environment["TOKENMETER_UNPRICED_OUT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let model = self?.model else { return }
                var lines: [String] = []
                for r in RangeKind.allCases {
                    let u = model.summariesByRange[r]?.unpricedModels ?? []
                    lines.append("\(r.rawValue): \(u.isEmpty ? "无" : u.joined(separator: ", "))")
                }
                let text = lines.joined(separator: "\n") + "\n"
                try? text.write(toFile: out, atomically: true, encoding: .utf8)
                FileHandle.standardError.write(Data("DBG unpriced wrote \(out)\n".utf8))
            }
        }
        // 自测用：TOKENMETER_RECEIPT_OUT=<路径> 时直接把小票渲染成 PNG
        if let out = ProcessInfo.processInfo.environment["TOKENMETER_RECEIPT_OUT"] {
            let rangeName = ProcessInfo.processInfo.environment["TOKENMETER_RECEIPT_RANGE"] ?? ""
            let targetRange = RangeKind(rawValue: rangeName)
            let compact = ProcessInfo.processInfo.environment["TOKENMETER_RECEIPT_COMPACT"] != nil
            // 必须等全量扫描结束再渲染，否则拿到的是旧缓存/半成品数据
            // （缓存版本升级后会触发全量重扫，需要几分钟）
            var waited = 0.0
            func tryRender() {
                guard let model = self.model else { return }
                let r = targetRange ?? model.range
                if model.scanning && waited < 900 {
                    waited += 2
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { tryRender() }
                    return
                }
                if !model.scanning && model.hasCompleteSnapshot {
                    render(model: model, range: r)
                } else {
                    FileHandle.standardError.write(Data("DBG receipt skipped: incomplete scan\n".utf8))
                }
                if ProcessInfo.processInfo.environment["TOKENMETER_RECEIPT_EXIT"] != nil {
                    NSApp.terminate(nil)
                }
            }
            func render(model: AppModel, range: RangeKind) {
                guard let s = model.summariesByRange[range] else { return }
                let group = ProcessInfo.processInfo.environment["TOKENMETER_RECEIPT_GROUP"] == "project"
                    ? ReceiptData.BreakdownMode.project : .tool
                let data = ReceiptData(summary: s, now: s.generatedAt, topModelsPerTool: compact ? 5 : .max,
                                       scope: UsageScope(includeCache: model.includeCache), breakdown: group)
                let img = ReceiptRenderer.render(data, icons: model.harnessIcons)
                if let png = ReceiptRenderer.draw(img) {
                    try? png.write(to: URL(fileURLWithPath: out))
                    let tot = String(format: "%.2f", s.cost)
                    FileHandle.standardError.write(Data("DBG receipt wrote \(out) cost=\(tot) scanned=\(!model.scanning)\n".utf8))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { tryRender() }
        }
        // 截图/排查用：直接打开设置窗口
        if ProcessInfo.processInfo.environment["TOKENMETER_SHOW_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                AppActions.shared.openSettings()
            }
        }
        // 一键更新后的重启：此时旧实例可能还没退干净，不能按「重复实例」处理
        let isPostUpdate = CommandLine.arguments.contains("--post-update")
        if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
            let me = ProcessInfo.processInfo.processIdentifier
            let bid = Bundle.main.bundleIdentifier ?? "nil"
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .filter { $0.processIdentifier != me }
                .map { "\($0.processIdentifier)/\($0.localizedName ?? "?")" }
            FileHandle.standardError.write(Data("DBG dup-check bid=\(bid) others=\(others) postUpdate=\(isPostUpdate)\n".utf8))
        }
        let isReceiptExport = ProcessInfo.processInfo.environment["TOKENMETER_RECEIPT_OUT"] != nil
        if !isPostUpdate, !isReceiptExport, StatusBarController.terminateIfDuplicate() {
            NSApp.terminate(nil)
            return
        }
        Fmt.english = L10n.isEnglish   // 数字单位（万/亿 vs K/M/B）跟语言走
        PricingTable.writeTemplateIfMissing()
        let model = AppModel()
        self.model = model
        statusBar = StatusBarController(model: model, actions: AppActions.shared)
        // 调试：TOKENMETER_FORCE_REFRESH=2 每 2 秒刷新一次，用于复现「刷新时日历闪」
        if let v = ProcessInfo.processInfo.environment["TOKENMETER_FORCE_REFRESH"].flatMap(Double.init), v > 0 {
            Timer.scheduledTimer(withTimeInterval: v, repeats: true) { _ in
                Task { @MainActor in model.refresh() }
            }
        }
        // 调试：TOKENMETER_DUMP_CSV=1 时把各范围导出到 /tmp，便于核对导出内容
        if ProcessInfo.processInfo.environment["TOKENMETER_DUMP_CSV"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                for r in RangeKind.allCases {
                    let csv = CSVExport.makeCSV(model: model, range: r)
                    try? csv.write(toFile: "/tmp/tm-export-\(r.rawValue).csv", atomically: true, encoding: .utf8)
                }
            }
        }
        if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
            let keys = model.harnessIcons.keys.sorted().joined(separator: ",")
            FileHandle.standardError.write(Data("DBG icons=\(keys)\n".utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let titles = NSApp.windows.map { "[\($0.className) t=\($0.title) f=\($0.frame) vis=\($0.isVisible)]" }.joined(separator: " | ")
                FileHandle.standardError.write(Data("DBG windows \(NSApp.windows.count): \(titles)\n".utf8))
            }
        }
    }
}

    /// 自愈 Claude Code 钩子：设置文件里的 tokenmeter 钩子路径失效（应用被移动/重装）
    /// 或命令没加引号（旧版本的 bug，路径含空格会被 shell 拆断）时重新安装。
fileprivate func ensureClaudeHooks() {
        let settings = NSString(string: "~/.claude/settings.json").expandingTildeInPath
        let bin = "/Applications/TokenMeter.app/Contents/Resources/tokenmeter"
        guard FileManager.default.isExecutableFile(atPath: bin) else { return }
        let text = (try? String(contentsOfFile: settings, encoding: .utf8)) ?? ""
        let hasHook = text.contains("tokenmeter hook-event")
        let wrongPath = hasHook
            && (!text.contains(bin) || text.contains("Application Support/TokenMeter/bin/tokenmeter"))
        // 钩子「配置了但从未生效」：Claude 日志最近还在写，而状态文件缺失或超过 2 天没更新。
        // 这通常是会话在钩子装好之前就启动了（Claude Code 只在会话启动时读一次配置），
        // 或者 settings.json 被别的工具覆盖过。静默重装一次，下次新会话即可生效。
        let neverFired: Bool = {
            guard hasHook else { return false }
            let fm = FileManager.default
            let statePath = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Application Support/TokenMeter/claude-state.json")
            let stateAge = (try? fm.attributesOfItem(atPath: statePath)[.modificationDate] as? Date) ?? nil
            let stale: Bool
            if let stateAge { stale = Date().timeIntervalSince(stateAge) > 2 * 86400 } else { stale = true }
            guard stale else { return false }
            // Claude 最近是否真的在用
            let root = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects")
            guard let en = fm.enumerator(atPath: root) else { return false }
            let cutoff = Date().addingTimeInterval(-2 * 86400)
            for case let rel as String in en where rel.hasSuffix(".jsonl") {
                let p = root + "/" + rel
                if let m = (try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date) ?? nil, m > cutoff {
                    return true
                }
            }
            return false
        }()
        let needsRepair = wrongPath || neverFired || !hasHook
        guard needsRepair else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["hook-install", "--apply"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

/// 后台任务独占可变缓存。内存压力下释放；与 CLI 并发时通过磁盘指纹复核。
enum CacheStore {
    private static let lock = NSLock()
    private static var cache: ScanCache?
    private static let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
    private static let observe: Void = {
        pressure.setEventHandler { lock.withLock { cache = nil } }
        pressure.resume()
    }()

    static func take() -> ScanCache {
        _ = observe
        let previous = lock.withLock { () -> ScanCache? in
            defer { cache = nil }
            return cache
        }
        return ScanCache.load(reusing: previous)
    }

    static func store(_ snapshot: ScanCache) {
        lock.withLock { cache = snapshot.canKeepInMemory ? snapshot : nil }
    }
}

/// 面板火焰复用坞的原生图层，开启「减少动态效果」时仅显示静态图。
struct FlameIcon: View {
    let ticker: FlameTicker
    let sheet: FlameSheet?
    var size: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let sheet, reduceMotion, let poster = sheet.poster {
            Image(nsImage: poster)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else if let sheet, !reduceMotion {
            FrameSequenceView(sheet: sheet, ticker: ticker)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "flame.fill")
                .foregroundStyle(.orange)
                .font(.system(size: size * 0.8))
        }
    }
}

/// 菜单栏、面板和坞共享同一个起点。手动逐帧模式仅用于诊断。
@MainActor
final class FlameTicker: ObservableObject {
    let animationStart: CFTimeInterval?

    init(automatic: Bool = false) {
        animationStart = automatic ? CACurrentMediaTime() : nil
    }

    @Published private(set) var frame: Int = 0
    private var playbackTime: TimeInterval = 0

    func advance(elapsed: TimeInterval, layout: FlameLayout) {
        advance(elapsed: elapsed, period: layout.period, count: layout.count, step: layout.step)
    }

    func advance(elapsed: TimeInterval, period: TimeInterval, count: Int, step: Int = 1) {
        guard period > 0, count > 0, step > 0 else { return }
        playbackTime += elapsed
        let phase = playbackTime.truncatingRemainder(dividingBy: period) / period
        let next = Int((phase * Double(count / step)).rounded()) * step % count
        if frame != next { frame = next }
    }
}

#endif
