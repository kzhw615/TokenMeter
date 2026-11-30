#if os(macOS)
import SwiftUI
import AppKit
@preconcurrency import TokenMeterCore

// MARK: - 全屏判定

/// 当前是否有应用占满屏幕（全屏模式 / 隐藏菜单栏 / 最大化）。有的话菜单栏也是全黑，
/// 这时候顶栏就是一块干净的空间，适合塞一个胶囊进去。
enum FullScreenProbe {
    private static var cache: (at: Date, active: Bool, titleBarHeight: CGFloat)?

    /// 是否处于「顶栏全黑」的全屏态
    static func isFullScreen(now: Date = Date()) -> Bool {
        probe(now: now).active
    }

    /// 全屏应用标题栏的高度（胶囊就摆在这条空白带里）
    static func titleBarHeight(now: Date = Date()) -> CGFloat {
        probe(now: now).titleBarHeight
    }

    private static func probe(now: Date) -> (active: Bool, titleBarHeight: CGFloat) {
        if let c = cache, now.timeIntervalSince(c.at) < 1.0 { return (c.active, c.titleBarHeight) }

        // 判据（宁可漏判也不要误判——误判会让胶囊在普通窗口上乱冒）：
        //   ① 菜单栏被隐藏                                   → 几乎一定是全屏空间
        //   ② 或：菜单栏可见，但「菜单栏下方那一片」被前台应用窗口盖住了
        //      → 这就是你截图里的情况：Chrome 最大化后，状态栏所在的那条被应用的黑底顶到，
        //        菜单栏本身还在（Chrome 的「全屏」其实是最大化窗口），但看起来是黑的。
        //   ③ 且：没有任何可见的普通窗口仍是「带圆角的普通窗口」（即全部铺满屏宽）
        let screenH = NSScreen.main?.frame.height ?? 900
        let screenW = NSScreen.main?.frame.width ?? 1440
        let menuBarH = max(24, screenH - (NSScreen.main?.visibleFrame.maxY ?? screenH))
        let menuHidden = (NSMenu.menuBarVisible() == false)

        var topCovered = false     // 有整宽窗口盖住了菜单栏附近
        var anyNormalWindow = false
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            for w in list {
                guard (w[kCGWindowLayer as String] as? Int) == 0,
                      let b = w[kCGWindowBounds as String] as? [String: Any],
                      let h = b["Height"] as? CGFloat,
                      let y = b["Y"] as? CGFloat,
                      let wd = b["Width"] as? CGFloat else { continue }
                let owner = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
                if owner.contains("driver") || owner.contains("helper") || owner.contains("agent")
                    || owner.contains("control mode") || owner.contains("windowmanager")
                    || owner.contains("accessibility") || owner.contains("tokenmeter") { continue }
                // Chrome 这类应用会把界面拆成多条整宽的子窗口（标签栏 41pt、地址栏 81pt…），
                // 所以「整宽」不能单独作为判据，必须是「整宽 + 顶到屏幕最顶 + 明显更高」。
                // 真正全屏时窗口 y 会是 0 或接近 0；普通窗口在最顶上是菜单栏，跳过。
                if wd >= screenW - 2, h >= 300, y <= menuBarH + 2 {
                    topCovered = true
                } else if h > 120 {
                    anyNormalWindow = true      // 有普通窗口（带标题栏、未铺满）→ 明显不是全屏
                }
            }
        }
        let active = (menuHidden || topCovered) && !anyNormalWindow
        let clamp: CGFloat = min(max(menuBarH, 26), 48)
        cache = (now, active, clamp)
        return (active, clamp)
    }

    /// 后台切换/空间切换后立即失效缓存
    static func invalidate() { cache = nil }
}

// MARK: - 胶囊视图

/// 顶栏胶囊：火苗 + 今日用量 + 费用。点一下开面板，右键出菜单。
struct IslandView: View {
    @EnvironmentObject var model: AppModel

    private var summary: Summary? { model.summariesByRange[.today] }
    private var tokensText: String {
        guard let s = summary else { return "—" }
        let t = model.includeCache ? s.counts.total : s.counts.input + s.counts.output
        return Fmt.tokens(t)
    }
    private var costText: String {
        guard let s = summary else { return "" }
        return Fmt.cost(s.cost)
    }

    var body: some View {
        HStack(spacing: 8) {
            FrameSequenceView(frames: model.flameFrames(for: 15), ticker: model.flame, size: 15)
                .frame(width: 15, height: 15)
            HStack(spacing: 7) {
                Text(tokensText)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text(costText)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.62))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 5.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.82))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                )
        )
        .contentShape(Capsule())
        .onTapGesture { AppActions.shared.togglePanel() }
        .contextMenu {
            Button(L10n.t("打开面板")) { AppActions.shared.openPanel() }
            Button(L10n.t("立即刷新统计")) { AppActions.shared.refresh() }
            Divider()
            Button(L10n.t("设置…")) { AppActions.shared.openSettings() }
            Button(L10n.t("退出 TokenMeter")) { AppActions.shared.quit() }
        }
        .allowsHitTesting(true)
    }
}

// MARK: - 控制器

/// 全屏时显示在顶栏的胶囊。全屏退出后自动收起，侧边坞恢复。
@MainActor
final class IslandController {
    private var panel: NSPanel?
    private weak var model: AppModel?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var isRestoringDock = false
    private var dbgLast: Bool = false
    private var mode: String = "auto"

    var isShowing: Bool { panel != nil }

    func start(model: AppModel) {
        guard timer == nil else { return }
        self.model = model
        // 胶囊形态由设置项控制：关闭 / 自动（仅全屏）/ 总是显示
        mode = model.islandMode
        // 1.5 秒一次足够：全屏状态不会秒级跳变，探测本身是 CGWindowList + 缓存，很便宜
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)

        let names: [NSNotification.Name] = [
            NSApplication.didChangeScreenParametersNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for n in names {
            let o = NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { FullScreenProbe.invalidate() }
            }
            observers.append(o)
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        hide()
    }

    private func tick() {
        guard let model else { return }
        mode = model.islandMode
        // TOKENMETER_FORCE_ISLAND=1：无论真实全屏与否都显示胶囊，用于截图/自测
        if ProcessInfo.processInfo.environment["TOKENMETER_FORCE_ISLAND"] != nil {
            if !isShowing { show() }
            if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil, !dbgLast {
                dbgLast = true
                FileHandle.standardError.write(Data("DBG island forced showing=\(isShowing)\n".utf8))
            }
            return
        }
        if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
            let fs = FullScreenProbe.isFullScreen()
            if fs != dbgLast {
                dbgLast = fs
                let mb = NSMenu.menuBarVisible()
                FileHandle.standardError.write(Data("DBG island fullScreen=\(fs) menuBarVisible=\(mb) showing=\(isShowing)\n".utf8))
            }
        }
        FullScreenProbe.invalidate()
        let want: Bool
        switch mode {
        case "always": want = true
        case "auto":   want = FullScreenProbe.isFullScreen()
        default:       want = false
        }
        if want && !isShowing { show() }
        if !want && isShowing { hide() }
        if isShowing { position() }
    }

    private func show() {
        guard let model, let screen = NSScreen.main else { return }
        // 全屏期间把侧边坞收起来（设置里的值保留，退出全屏后恢复）
        if model.sideDock != "off", !isRestoringDock {
            isRestoringDock = true
            model.sideDockWasRestoredForIsland = true
            model.dockControllerForTest.hideForIsland()
            isRestoringDock = false
        }

        let hosting = NSHostingView(rootView: IslandView().environmentObject(model))
        hosting.setFrameSize(hosting.fittingSize)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        // .fullScreenAuxiliary 让它能在别人的全屏空间里显示
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.ignoresMouseEvents = false
        p.contentView = hosting
        p.orderFrontRegardless()
        panel = p
        _ = screen
        position()
    }

    private func position() {
        guard let panel, let screen = NSScreen.main else { return }
        let size = panel.frame.size
        let bar = FullScreenProbe.titleBarHeight()
        // 顶点居中，垂直居中在标题栏空白带里
        let y = screen.frame.maxY - bar / 2 - size.height / 2
        let x = screen.frame.midX - size.width / 2
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func hide() {
        panel?.orderOut(nil)
        panel = nil
        // 退出全屏 → 侧边坞回来
        if let model, model.sideDockWasRestoredForIsland {
            model.sideDockWasRestoredForIsland = false
            model.dockControllerForTest.restoreAfterIsland()
        }
    }
}
#endif
