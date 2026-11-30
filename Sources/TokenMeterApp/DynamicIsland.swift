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

        // 主判据：菜单栏被隐藏（进入全屏空间时系统会整体移除菜单栏；
        // 侧边坞存在与否不影响这个值）。「自动隐藏菜单栏」设置也会造成这一项为真，
        // 所以下面再用几何条件交叉验证：必须有前置窗口从 y=0 起占满屏宽。
        let menuHidden = (NSMenu.menuBarVisible() == false)
        var active: Bool = false
        var titleBar: CGFloat = 0
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            let screenW = (NSScreen.main?.frame.width ?? 1440)
            let screenH = (NSScreen.main?.frame.height ?? 900)
            for w in list {
                // 只看普通应用窗口（层级 0），跳过菜单栏/坞/面板这类系统层
                guard (w[kCGWindowLayer as String] as? Int) == 0,
                      let bounds = w[kCGWindowBounds as String] as? [String: Any],
                      let h = bounds["Height"] as? CGFloat,
                      let y = bounds["Y"] as? CGFloat,
                      let wd = bounds["Width"] as? CGFloat,
                      let x = bounds["X"] as? CGFloat else { continue }
                // 排除辅助层窗口：实测 cua-driver 这类工具会挂一个 0 层、整屏大小的
                // 透明窗口在屏幕上（用来做无障碍驱动），会把我们误判成「全屏」。
                // 真全屏的应用窗口一定有名称/层号，辅助窗口的 owner 就是驱动进程本身。
                // 已白名单实测：cua-driver 挂在 0 层、整屏大小，会把普通窗口态误判成全屏；
                // 辅助功能进程（含控制 Mode 的）也一样，必须跳过。
                let owner = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
                let auxOwner = owner.contains("driver") || owner.contains("helper") || owner.contains("agent")
                    || owner.contains("control mode") || owner.contains("windowmanager") || owner.contains("accessibility")
                if auxOwner { continue }
                // 占满整屏宽度 + 从 y=0 开始（全屏时窗口会越过原标题栏位置）→ 全屏空间
                if wd >= screenW - 2, abs(y) <= 2, h >= screenH - 60 {
                    active = true
                }
                // 整宽窗口的头顶高度 = 标题栏空白带（没有全屏时也用来定位）
                if wd >= screenW - 2, abs(y) <= 2 { titleBar = max(titleBar, min(h, 120)) }
            }
        }
        if !active && menuHidden { active = true }   // 菜单栏没了就认为在全屏
        // 标题栏高度兜底：略高于标准 28pt 窗口头，且不越界
        let clamp: CGFloat = min(max(titleBar, 26), 48)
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
                FileHandle.standardError.write(Data("DBG island fullScreen=\(fs) showing=\(isShowing)\n".utf8))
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
