#if os(macOS)
import SwiftUI
import Darwin
import AppKit
import ServiceManagement
@preconcurrency import TokenMeterCore

@MainActor
final class AppModel: ObservableObject {
    /// 所有范围的预计算结果：切换范围 = 内存查表，瞬时响应
    @Published private(set) var summariesByRange: [RangeKind: Summary] = [:]
    /// 最近一次扫描的原始分桶与价目表：导出 CSV 用（不参与 UI 渲染）
    private(set) var lastBuckets: [UsageBucket] = []
    private(set) var lastPricing: PricingTable = .load()
    private(set) var lastSessions = SessionIndex()
    private var refreshKey: RefreshKey?
    private var refreshRequested = false
    private var pollingActivity = false
    var hasCompleteSnapshot: Bool { canReport(tool: nil) }
    func canReport(tool: String?) -> Bool {
        guard lastFullScanAt != nil, let summary else { return false }
        return !summary.sourceStatuses.contains { $0.hasReadFailure && (tool == nil || tool == $0.name) }
    }
    private struct RefreshKey: Equatable {
        var cacheID: ScanCache.Revision
        var usage: Int
        var prices: [ModelPrice]
        var statuses: [SourceStatus]
        var hour: Date?
        var zone: String
        var english: Bool
    }
    /// 上一次运行结束的时间（启动时读取并冻结）。
    /// 用途：重启电脑/重开 App 时，关机前就已完成的任务不该再亮「待阅读」——
    /// 那些完成时间比上次退出还早，我们根本没机会「读」到它。
    private let previousExitAt: Date? = {
        guard let ts = UserDefaults.standard.object(forKey: "lastRunEndAt") as? Double, ts > 0 else { return nil }
        return Date(timeIntervalSince1970: ts)
    }()
    var summary: Summary? { summariesByRange[range] }

    @Published var range: RangeKind = .today
    private var lastFullScanAt: Date?
    @Published var lastScan: Date?
    @Published var scanning = false {
        didSet { updateScanProgressTimer() }
    }
    @Published var scanStartedAt: Date?
    /// 扫描进度（0...1）与已处理/总文件数。
    /// 合成一个 @Published：分开三个字段时每个 tick 连写三次会发三次 objectWillChange，
    /// 坞可见时就是每秒 10 次整树重绘（含阴影与渐变描边）。
    struct ScanProgressSnapshot: Equatable {
        var fraction: Double = 0
        var done: Int = 0
        var total: Int = 0
    }
    @Published private(set) var scanSnapshot = ScanProgressSnapshot()
    var scanFraction: Double { scanSnapshot.fraction }
    var scanDone: Int { scanSnapshot.done }
    var scanTotal: Int { scanSnapshot.total }
    /// 当前正在扫描的数据源（骨架屏展示用）
    @Published var scanLabel: String = ""
    private var scanProgress: ScanProgress?
    @Published var updateChecking = false
    /// 检查更新的结果提示（已是最新 / 失败原因 / 发现新版），面板头部展示
    @Published var updateNotice: String?
    /// 最近一次检查失败的具体原因，用于拼提示文案
    var lastCheckError: String?
    /// 面板是否展开（用于降低后台轮询频率省电）
    @Published var panelOpen = false {
        didSet {
            guard panelOpen != oldValue else { return }
            if scanning { updateScanProgressTimer() }
            if panelOpen {
                panelOpenedAt = Date()
                if debouncedRefresh != nil || (!scanning && Date().timeIntervalSince(lastRefreshAt) >= refreshInterval) {
                    refresh()
                }
                if Date().timeIntervalSince(lastPollAt) >= 5 { pollActivity() }
            }
        }
    }
    /// 统计口径：true = 含缓存（input+output+cacheRead+cacheWrite），false = 不含缓存（input+output）
    @Published var includeCache: Bool = UserDefaults.standard.object(forKey: "includeCache") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeCache, forKey: "includeCache") }
    }
    /// 主题色（Accent）
    @Published var themeID: String = UserDefaults.standard.string(forKey: "themeID") ?? "teal" {
        didSet { UserDefaults.standard.set(themeID, forKey: "themeID") }
    }
    var theme: AppTheme { AppTheme.theme(for: themeID) }

    /// 菜单栏显示样式：both / tokens / cost / icon
    @Published var menuBarStyle: String = UserDefaults.standard.string(forKey: "menuBarStyle") ?? "both" {
        didSet { UserDefaults.standard.set(menuBarStyle, forKey: "menuBarStyle") }
    }

    /// 侧边悬浮坞：off / left / right
    @Published var sideDock: String = UserDefaults.standard.string(forKey: "sideDock") ?? "off" {
        didSet {
            UserDefaults.standard.set(sideDock, forKey: "sideDock")
            // 拖到另一侧时 snap() 已经挪好了窗口，这里不要再 apply 一次（会把 Y 重置成默认值）。
            // 但「被关掉后重新打开」必须 apply —— 否则坞不会回来（关掉时 side 还是上次的值）。
            if sideDock != dockController.side || !dockController.isShowing {
                dockController.apply(mode: sideDock, model: self, useSaved: false)
            }
            if scanning { updateScanProgressTimer() }
        }
    }
    private let dockController = SideDockController()
    /// 仅供自测钩子读取
    var dockControllerForTest: SideDockController { dockController }

    /// 开机自启（SMAppService）
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @Published var settingsMessage: String?
    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = on
            settingsMessage = L10n.t(on ? "已加入登录项" : "已移除登录项")
        } catch {
            settingsMessage = L10n.t("设置失败：") + error.localizedDescription
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.settingsMessage = nil
        }
    }

    /// 燃烧速率（tokens/秒），由热扫描采样差分得出
    @Published var burnRate: Int64?
    private var rateSampler = BurnRateSampler()

    /// 更新检查状态
    @Published var latestVersion: String?
    @Published var releaseURL: URL?
    @Published var latestAssetURL: URL?
    @Published var latestDigest: String?
    @Published var updatePhase: UpdatePhase = .idle

    enum UpdatePhase: Equatable {
        case idle, downloading, verifying, installing, restarting, failed(String)
        var busy: Bool {
            switch self {
            case .idle, .failed: return false
            default: return true
            }
        }
    }

    /// 一键更新不可用时的原因（显示在更新横幅里，避免用户以为功能坏了）
    var autoUpdateUnavailableReason: String {
        if latestAssetURL == nil { return L10n.t("一键更新不可用：拿不到下载地址，请用下载页") }
        if latestDigest == nil {
            return L10n.t("GitHub API 受限，改用备用通道（会校验版本号与签名）")
        }
        return ""
    }

    var updateButtonTitle: String {
        switch updatePhase {
        case .idle, .failed: return L10n.t("一键更新")
        case .downloading: return L10n.t("下载中…")
        case .verifying: return L10n.t("校验中…")
        case .installing: return L10n.t("安装中…")
        case .restarting: return L10n.t("重启中…")
        }
    }

    /// 正在燃烧的 harness（日志近 2 分钟有写入）
    @Published var burningSources: [String] = [] {
        didSet { updateFlameTimer() }
    }
    private static let forceBurn = ProcessInfo.processInfo.environment["TOKENMETER_FORCE_BURN"] != nil
    private static let forcedFlameTier = ProcessInfo.processInfo.environment["TOKENMETER_FLAME_TIER"]
    var isBurning: Bool {
        // 调试：TOKENMETER_FORCE_BURN=1 强行进入「燃烧中」，方便验证菜单栏宽度变化
        Self.forceBurn || !burningSources.isEmpty
    }

    /// 坞底 harness 三态：0 运行中 / 1 待阅读 / 2 空闲；仅含本机有日志的源
    @Published var sourceStates: [(String, Int)] = []
    /// 各源最后写入时间（供设置页「数据来源」读取，避免主线程同步扫盘）
    @Published var sourceLastActive: [String: Date] = [:]
    @Published private(set) var sourceSignals: [String: DockSignal] = [:]
    @Published var dataIssues: [DataIssue] = []
    @Published private(set) var burstLimit = Int64(UserDefaults.standard.integer(forKey: "burstLimit"))
    @Published var notificationNotice: String?
    let notificationSender = NotificationSender()
    var burstMonitor = UsageBurstMonitor()
    private var burstTimer: Timer?

    func setBurstLimit(_ value: Int64) {
        notificationSender.cancel(prefix: "burstAlert-")
        burstLimit = max(0, value)
        UserDefaults.standard.set(burstLimit, forKey: "burstLimit")
        burstMonitor = UsageBurstMonitor()
        notificationNotice = nil
        updateBurstTimer()
        if burstLimit > 0 && startServices {
            requestNotificationAuth()
            refresh()
        }
    }

    private func updateBurstTimer() {
        burstTimer?.invalidate()
        burstTimer = nil
        guard startServices, burstLimit > 0 else { return }
        // 用户主动打开提醒时才维持观察窗口。已有事件触发过扫描则跳过。
        burstTimer = Timer.scheduledTimer(withTimeInterval: 240, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.scanning, Date().timeIntervalSince(self.lastRefreshAt) >= 240 else { return }
                self.refresh()
            }
        }
        burstTimer?.tolerance = 30
    }

    /// 订阅制工具配置（仅按订阅月费计，不计入按量现金预算告警）
    @Published var subscriptionTools: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "subscriptionTools") ?? []) {
        didSet {
            UserDefaults.standard.set(Array(subscriptionTools).sorted(), forKey: "subscriptionTools")
            evaluateBudget()
        }
    }
    @Published var subscriptionFees: [String: Double] = {
        guard let data = UserDefaults.standard.data(forKey: "subscriptionFees"),
              let map = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return map
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(subscriptionFees) {
                UserDefaults.standard.set(data, forKey: "subscriptionFees")
            }
        }
    }
    /// 预算变更版本号（用于通知收窄后的菜单栏订阅重绘）
    @Published var budgetRevision = 0
    @Published var excludeSubscriptionFromBudget: Bool = {
        UserDefaults.standard.object(forKey: "excludeSubscriptionFromBudget") as? Bool ?? true
    }() {
        didSet {
            UserDefaults.standard.set(excludeSubscriptionFromBudget, forKey: "excludeSubscriptionFromBudget")
            evaluateBudget()
        }
    }

    func isSubscription(_ tool: String) -> Bool { subscriptionTools.contains(tool) }

    func toggleSubscription(_ tool: String) {
        if subscriptionTools.contains(tool) { subscriptionTools.remove(tool) }
        else { subscriptionTools.insert(tool) }
    }

    func subscriptionFee(for tool: String) -> Double { subscriptionFees[tool] ?? 0 }

    func setSubscriptionFee(_ fee: Double, for tool: String) {
        if fee <= 0 { subscriptionFees.removeValue(forKey: tool) }
        else { subscriptionFees[tool] = fee }
    }

    func costBreakdown(for s: Summary) -> (payg: Double, subscription: Double) {
        guard !subscriptionTools.isEmpty else { return (s.cost, 0) }
        var sub = 0.0
        for t in s.tools where subscriptionTools.contains(t.tool) {
            sub += t.cost
        }
        let payg = max(0, s.cost - sub)
        return (payg, sub)
    }

    func effectiveCost(for s: Summary) -> Double {
        excludeSubscriptionFromBudget ? costBreakdown(for: s).payg : s.cost
    }

    func filteredSummary(tool: String?, project: String?) -> Summary? {
        guard tool != nil || project != nil else { return summary }
        guard lastFullScanAt != nil else { return nil }
        // 记忆化：body 每次求值都会调这里（hover 是 60–120Hz），不缓存的话
        // 鼠标在面板上移动的每一帧都要重跑一遍 1.5 万桶过滤 + 完整聚合。
        let key = FilterKey(tool: tool, project: project, range: range, scanAt: lastFullScanAt)
        if let hit = filteredCache, hit.key == key { return hit.value }
        let filtered = UsageScope(tool: tool, project: project).filter(lastBuckets)
        let statuses = summary?.sourceStatuses ?? []
        let value = Aggregator.summarize(buckets: filtered, range: range, pricing: lastPricing, statuses: statuses,
                                         now: summary?.generatedAt ?? Date())
        filteredCache = (key, value)
        return value
    }

    /// filteredSummary 的记忆化键：范围或扫描结果变了就重算
    private struct FilterKey: Equatable {
        let tool: String?
        let project: String?
        let range: RangeKind
        let scanAt: Date?
    }
    private var filteredCache: (key: FilterKey, value: Summary?)?
    /// 面板外观：auto（跟随系统）/ dark / light
    @Published var panelAppearance: String = UserDefaults.standard.string(forKey: "panelAppearance") ?? "auto" {
        didSet { UserDefaults.standard.set(panelAppearance, forKey: "panelAppearance") }
    }
    /// 悬浮坞材质：ink（纯黑）/ glass（液态玻璃）
    @Published var dockStyle: String = UserDefaults.standard.string(forKey: "dockStyle") ?? "ink" {
        didSet {
            UserDefaults.standard.set(dockStyle, forKey: "dockStyle")
            // 重建坞以应用新材质
            dockController.apply(mode: sideDock, model: self, useSaved: true)
        }
    }
    /// 玻璃不透明度：0 = 全透明，1 = 完全不透明。面板与悬浮坞共用
    @Published var glassOpacity: Double = UserDefaults.standard.object(forKey: "glassOpacity") as? Double ?? 0.55 {
        didSet {
            UserDefaults.standard.set(glassOpacity, forKey: "glassOpacity")
            dockController.updateGlassOpacity(glassOpacity)
        }
    }

    func enableDockGlassEffects() {
        dockController.enableGlassEffects()
    }

    /// 侧边坞隐藏名单（默认全展示已安装源）
    @Published var hiddenDockSources: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "dockHiddenSources") ?? []) {
        didSet {
            UserDefaults.standard.set(Array(hiddenDockSources), forKey: "dockHiddenSources")
            dockController.apply(mode: sideDock, model: self, useSaved: true)
        }
    }
    /// harness 真实 App 图标（本机装了 .app 的源）；其余用品牌色字母徽章
    @Published var harnessIcons: [String: NSImage] = [:]
    private static let harnessAppPaths: [String: String] = [
        "WorkBuddy": "/Applications/WorkBuddy.app",
    ]
    /// 内置品牌 logo 资源名（官网 favicon/官方 logo 打包）
    private static let harnessBundledIcons: [String: String] = [
        "Claude Code": "claude",      // Anthropic spark
        "Codex": "codex",              // OpenAI knot
        "DSH": "deepseek",             // DeepSeek whale
        "OpenCode": "opencode",        // opencode block glyph
        "Hermes": "hermes",            // 用户提供：黑白女孩标
        "ZCode": "zcode",              // 用户提供：黑底白 Z
        "Reasonix": "reasonix",        // reasonix.io favicon
        "Droid": "droid",              // Factory AI 官方 avatar
        "Kiro": "kiro",                // kiro.dev favicon（紫底幽灵）
        "Copilot CLI": "copilot",      // GitHub Copilot 官方 mark（反白）
        "MiniMax Code": "minimax",     // minimax.io favicon
        "Qoder": "qoder",              // Qoder 官方 avatar
        "OpenMausBot": "openmausbot",  // 用户提供：黑白幽灵标
        "Antigravity": "antigravity",  // 官方 app 图标（/Applications/Antigravity.app icon.icns 提取）
    ]
    private var harnessIconsLoaded = false
    func loadHarnessIcons() {
        guard !harnessIconsLoaded else { return }
        harnessIconsLoaded = true
        var icons: [String: NSImage] = [:]
        for (name, res) in Self.harnessBundledIcons {
            if let url = Bundle.module.url(forResource: res, withExtension: "png", subdirectory: "harness"),
               let img = NSImage(contentsOf: url), img.size.width > 0 {
                icons[name] = img
            }
        }
        for (name, path) in Self.harnessAppPaths where FileManager.default.fileExists(atPath: path) {
            let img = NSWorkspace.shared.icon(forFile: path)
            if img.size.width > 0 { icons[name] = img }
        }
        // 调试：TOKENMETER_HIDE_ICON=Qoder 临时去掉某个图标，用来验证「缺图标」时的回退样式
        if let hide = ProcessInfo.processInfo.environment["TOKENMETER_HIDE_ICON"] {
            icons[hide] = nil
        }
        harnessIcons = icons
    }

    /// 侧边坞是否展示 harness 状态条（总开关）
    @Published var dockShowHarness: Bool = UserDefaults.standard.object(forKey: "dockShowHarness") == nil ? true : UserDefaults.standard.bool(forKey: "dockShowHarness") {
        didSet {
            UserDefaults.standard.set(dockShowHarness, forKey: "dockShowHarness")
            dockController.apply(mode: sideDock, model: self, useSaved: true)
        }
    }
    var visibleDockSources: [(String, Int)] {
        guard dockShowHarness else { return [] }
        return sourceStates.filter { !hiddenDockSources.contains($0.0) }
    }

    /// 菜单栏是否有空间显示速度。仅在自动模式下决定显隐。
    @Published var menuBarCrowded = false
    /// 菜单栏与悬浮坞共用速度设置，延用原有的持久化键。
    @Published var rateDisplayMode: String = UserDefaults.standard.string(forKey: "menuBarRateMode") ?? "auto" {
        didSet { UserDefaults.standard.set(rateDisplayMode, forKey: "menuBarRateMode") }
    }

    func menuBarText(_ s: Summary, includeRate: Bool = true) -> String {
        let shown = includeCache ? s.counts.total : s.counts.input + s.counts.output
        // 速率段不再用 figure space 补成定宽。
        // 补位是为了避免数字位数变化让图标左右挪，但代价是低速时（如 923/s）
        // 会留下一大段看不见的空白，看起来像「速度和用量之间隔了很远」。
        // 现在只在菜单栏拥挤时整体收起速率，宁可接受几 pt 的位数抖动。
        let value = burnRate ?? (Self.forceBurn ? 29_500 : 0)
        let wantsRate = includeRate && isBurning && (rateDisplayMode == "always" || Self.forceBurn || value > 0)
        let rate = wantsRate ? "\(Fmt.compactTokens(value))/s · " : ""
        switch menuBarStyle {
        // 与面板、坞保持一致：用 Fmt.tokens（亿两位小数）。
        // compactTokens 只保留一位小数，会把 6.99亿 显示成 7.0亿，和别处对不上。
        case "tokens": return rate + Fmt.tokens(shown)
        case "cost": return rate + Fmt.cost(s.cost)
        case "icon": return ""
        default: return rate + "\(Fmt.tokens(shown)) · \(Fmt.cost(s.cost))"
        }
    }

    func setRange(_ r: RangeKind) {
        guard r != range else { return }
        range = r   //  summariesByRange 已预计算，直接查表，无需重扫
    }

    private static let flameFPS = 30.0
    /// 调试：TOKENMETER_HEARTBEAT 覆盖火苗心跳间隔（秒）。只读一次，timer 创建时用。
    private static let heartbeatOverride: TimeInterval? = {
        guard let v = ProcessInfo.processInfo.environment["TOKENMETER_HEARTBEAT"].flatMap(Double.init),
              v.isFinite, v > 0 else { return nil }
        return v
    }()

    /// 先按整组帧的可见区域裁掉透明边，再缩放/预解码。
    /// 火焰素材 88×88 里可见部分只占约 41% 宽，直接缩到 12pt 时火焰只剩 5pt，
    /// 视觉上就离文字很远。用整组并集包围盒可保证逐帧对齐、不抖。
    private static func loadFlameFrames(_ prefix: String, tier: FlameTier) -> [NSImage] {
        let originals: [NSImage] = (0..<Int(ceil(tier.period * flameFPS))).compactMap { i in
            guard let url = Bundle.main.resourceURL?.appendingPathComponent("\(prefix)\(i)@2x.png"),
                  let img = NSImage(contentsOf: url) else { return nil }
            return img
        }
        guard !originals.isEmpty else { return [] }
        // 整组的可见包围盒（取并集，避免逐帧抖动）
        var union: CGRect?
        var cgs: [CGImage] = []
        for img in originals {
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            cgs.append(cg)
            if let box = visibleBox(cg) { union = union.map { $0.union(box) } ?? box }
        }
        guard let u = union, cgs.count == originals.count else {
            return originals.map { finish($0) }
        }
        let side = max(u.width, u.height)
        let crop = CGRect(x: u.midX - side / 2, y: u.midY - side / 2, width: side, height: side).integral
        return cgs.compactMap { cg in
            guard let part = cg.cropping(to: crop) else { return nil }
            return finish(NSImage(cgImage: part, size: NSSize(width: 19, height: 19)))
        }
    }

    /// 缩放 + 预解码成位图（30fps 下每帧解 PNG 很浪费）
    private static func finish(_ img: NSImage) -> NSImage {
        img.size = NSSize(width: 19, height: 19)
        img.isTemplate = false
        return predecoded(img)
    }

    /// 位图 alpha > 16 的最小外接矩形
    private static func visibleBox(_ cg: CGImage) -> CGRect? {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var minX = w, minY = h, maxX = 0, maxY = 0
        for y in 0..<h {
            for x in 0..<w where ptr[(y * w + x) * 4 + 3] > 16 {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if y < minY { minY = y }; if y > maxY { maxY = y }
            }
        }
        guard minX <= maxX, minY <= maxY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// 把 PNG 帧预解码成位图。
    /// 30fps 下每帧都要重新解码 PNG（采样里能看到 PNGReadPlugin::decodeImage 出现在
    /// 每帧的绘制路径上），纯粹浪费 CPU。加载时解一次，之后直接贴位图。
    private static func predecoded(_ img: NSImage, scale: CGFloat = 2) -> NSImage {
        let pxW = Int((img.size.width * scale).rounded())
        let pxH = Int((img.size.height * scale).rounded())
        guard pxW > 0, pxH > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return img }
        rep.size = img.size
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            img.draw(in: NSRect(x: 0, y: 0, width: img.size.width, height: img.size.height))
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: img.size)
        out.addRepresentation(rep)
        out.isTemplate = false
        return out
    }

    static let flameFrames = loadFlameFrames("menubar_flame_", tier: .calm)
    static let flameFramesWarm = loadFlameFrames("menubar_flame_warm_", tier: .warm)
    static let flameFramesIntense = loadFlameFrames("menubar_flame_hot_", tier: .hot)
    static let flameFramesIntenseBig = loadFlameFrames("menubar_flame_hot_big_", tier: .hot)
    static let flameFramesInferno = loadFlameFrames("menubar_flame_inferno_", tier: .inferno)
    static let flameFramesInfernoBig = loadFlameFrames("menubar_flame_inferno_big_", tier: .inferno)
    static let flameFramesBlast = loadFlameFrames("menubar_flame_blast_", tier: .blast)
    static let flameFramesBlastBig = loadFlameFrames("menubar_flame_blast_big_", tier: .blast)

    /// 档位阈值：≥4K 微旺，≥15K 旺盛，≥30K 猛燃（多舌），≥50K 爆燃（最高档）
    static let warmRateThreshold: Int64 = 4_000
    static let intenseRateThreshold: Int64 = 15_000
    static let infernoRateThreshold: Int64 = 30_000
    static let blastRateThreshold: Int64 = 50_000

    enum FlameTier {
        case calm, warm, hot, inferno, blast

        var period: TimeInterval {
            switch self {
            case .calm: return 2.65
            case .warm: return 1.72
            case .hot: return 1.12
            case .inferno: return 1.08
            case .blast: return 1.48
            }
        }
    }

    var flameTier: FlameTier {
        // 诊断：TOKENMETER_FLAME_TIER=calm|warm|hot|inferno|blast 强制档位
        switch Self.forcedFlameTier {
        case "calm": return .calm
        case "warm": return .warm
        case "hot": return .hot
        case "inferno": return .inferno
        case "blast": return .blast
        default: break
        }
        let rate = burnRate ?? 0
        if rate >= Self.blastRateThreshold { return .blast }
        if rate >= Self.infernoRateThreshold { return .inferno }
        if rate >= Self.intenseRateThreshold { return .hot }
        if rate >= Self.warmRateThreshold { return .warm }
        // 有 agent 在跑但速率还没算出来（首 10~30 秒）时，也要给个会动的档位，
        // 否则火苗停在 calm 的慢速帧上，看起来像卡住了
        if isBurning { return .warm }
        return .calm
    }

    /// 火苗点尺寸随速率连续变化（12 → 23pt，对数压缩让低速也有变化）
    var flamePointSize: CGFloat {
        if let forced = Self.forcedFlameTier {
            switch forced {
            case "calm": return 13
            case "warm": return 16
            case "hot": return 19
            case "inferno": return 22
            case "blast": return 23
            default: break
            }
        }
        let rate = Double(burnRate ?? 0)
        guard rate > 0 else { return 12 }
        let t = min(1.0, pow(rate / 60_000.0, 0.45))
        // 15K → 40K 之间把「爆燃加成」线性引入（0 → 2pt），
        // 这样跨档瞬间尺寸连续，不会突然弹一下；仅形状切换。
        let ramp = min(1.0, max(0.0, (rate - Double(Self.intenseRateThreshold))
                                       / (Double(Self.infernoRateThreshold) - Double(Self.intenseRateThreshold))))
        // 爆燃档再加一段，封顶 23pt（菜单栏高度有限，再大就会被裁）
        let ramp2 = min(1.0, max(0.0, (rate - Double(Self.infernoRateThreshold))
                                        / (Double(Self.blastRateThreshold) - Double(Self.infernoRateThreshold))))
        return min(23, 12 + 10 * t + 2 * CGFloat(ramp) + 1.5 * CGFloat(ramp2))
    }

    var currentFlameFrames: [NSImage] {
        flameFrames(for: flamePointSize)
    }

    func flameFrames(for pointSize: CGFloat) -> [NSImage] {
        let big = pointSize >= 18
        switch flameTier {
        case .blast:
            let set = big && !Self.flameFramesBlastBig.isEmpty ? Self.flameFramesBlastBig : Self.flameFramesBlast
            return set.isEmpty ? Self.flameFramesInferno : set
        case .inferno:
            let set = big && !Self.flameFramesInfernoBig.isEmpty ? Self.flameFramesInfernoBig : Self.flameFramesInferno
            return set.isEmpty ? Self.flameFramesIntense : set
        case .hot:
            let set = big && !Self.flameFramesIntenseBig.isEmpty ? Self.flameFramesIntenseBig : Self.flameFramesIntense
            return set.isEmpty ? Self.flameFrames : set
        case .warm:
            return Self.flameFramesWarm.isEmpty ? Self.flameFrames : Self.flameFramesWarm
        case .calm:
            return Self.flameFrames
        }
    }

    /// 三处火焰共享一个相位，动画帧只通知图标视图。
    let flame = FlameTicker()
    private var lastHeartbeat: TimeInterval = 0

    private var timer: Timer?
    private var activityTimer: Timer?
    private var flameTimer: Timer?
    private var scanProgressTimer: Timer?
    // 诊断计数（TOKENMETER_DEBUG 时每 10 秒输出一次）
    private var dbgWatcherEvents = 0
    private var dbgPollCount = 0
    private var dbgPollSeconds = 0.0
    private var dbgRefreshCount = 0
    private var dbgTimer: Timer?
    private var updateTimer: Timer?
    private var watcher: FolderWatcher?
    private var debouncedRefresh: DispatchWorkItem?
    /// 上次统计刷新时刻（节流用）
    private var lastRefreshAt: Date = .distantPast
    private var panelOpenedAt: Date = .distantPast
    private var lastPollAt: Date = .distantPast
    private var lastRunEndSaveAt: Date = .distantPast
    private var lastPruneAt: Date = .distantPast
    private var dayChangeObserver: NSObjectProtocol?
    private var zoneChangeObserver: NSObjectProtocol?
    /// 上次扫描的文件总数（用作下次进度条分母）
    private var lastFileTotal: Int = 0

    let startServices: Bool

    init(startServices: Bool = true) {
        self.startServices = startServices
        guard startServices else { return }
        loadHarnessIcons()   // 图标随包内置/系统图标，启动即可用，避免坞上出现字母占位
        // 先把上次的汇总结果贴上去：面板立刻有数据，不必等本次扫描
        if let cached = SummaryCache.load(pricing: lastPricing) {
            summariesByRange = cached.summaries
            lastScan = cached.savedAt
        }
        refresh()
        checkForUpdates()
        maybeDailyUpdateCheck()
        pollActivity()
        Self.cleanupOldBackups()
        startWatcher()
        updateBurstTimer()
        startDebugMeter()
        dockController.apply(mode: sideDock, model: self, useSaved: true)
        let resetDates: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastFullScanAt = nil
                self.refreshKey = nil
                self.summariesByRange = [:]
                self.clearRate()
                self.refresh()
            }
        }
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main, using: resetDates)
        zoneChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: resetDates)
        updateTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.maybeDailyUpdateCheck() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        activityTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 面板展开时 5 秒一次，收起活跃时 20 秒，空闲时 45 秒。
                // 单次活动检测约 0.11s CPU，5s 一次等于白白吃掉 2%+ 单核。
                let now = Date()
                let minGap: TimeInterval = self.panelOpen ? 0 : (self.isBurning ? 20 : 45)
                if now.timeIntervalSince(self.lastPollAt) < minGap { return }
                self.pollActivity()
            }
        }
        updateFlameTimer()
    }

    private func updateFlameTimer() {
        guard isBurning else {
            flameTimer?.invalidate()
            flameTimer = nil
            return
        }
        guard flameTimer == nil else { return }
        let interval = Self.heartbeatOverride ?? (1 / Self.flameFPS)
        lastHeartbeat = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.flame.advance(elapsed: now - self.lastHeartbeat, period: self.flameTier.period,
                                   count: self.currentFlameFrames.count)
                self.lastHeartbeat = now
            }
        }
        t.tolerance = interval * 0.05
        RunLoop.main.add(t, forMode: .common)
        flameTimer = t
    }

    /// 扫描进度沿用较低的刷新频率，独立于火焰播放。
    private func updateScanProgressTimer() {
        guard scanning else {
            scanProgressTimer?.invalidate()
            scanProgressTimer = nil
            return
        }
        let interval: TimeInterval = panelOpen || sideDock != "off" ? 0.30 : 0.75
        if scanProgressTimer?.timeInterval == interval { return }
        scanProgressTimer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.scanProgress else { return }
                let next = ScanProgressSnapshot(fraction: p.fraction, done: p.done, total: p.total)
                if self.scanLabel != p.label { self.scanLabel = p.label }
                // 值没变就不发布，避免无谓的整树重绘
                if self.scanSnapshot != next { self.scanSnapshot = next }
            }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        scanProgressTimer = t
    }

    private func startDebugMeter() {
        guard ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil else { return }
        dbgTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let line = String(format: "DBG 10s: watcher=%d refresh=%d poll=%d pollCPU=%.2fs open=%d\n",
                                  self.dbgWatcherEvents, self.dbgRefreshCount,
                                  self.dbgPollCount, self.dbgPollSeconds, self.panelOpen ? 1 : 0)
                FileHandle.standardError.write(Data(line.utf8))
                self.dbgWatcherEvents = 0; self.dbgRefreshCount = 0
                self.dbgPollCount = 0; self.dbgPollSeconds = 0
            }
        }
        dbgTimer.map { RunLoop.main.add($0, forMode: .common) }
    }

    private func startWatcher() {
        if ProcessInfo.processInfo.environment["TOKENMETER_NO_WATCH"] != nil { return }
        let hermes = SourcePaths.expand("~/.hermes")
        let roots = (WorkBuddySource.logDirectories + [
            "~/.claude/projects", "~/.codex/sessions", "~/.codex/archived_sessions",
            "~/.dsh/sessions", "~/.local/share/opencode",
            "~/.hermes", "~/.zcode/cli/db",
            "~/.openmausbot/usage", "~/.reasonix", "~/.factory/sessions",
            "~/Library/Application Support/KiroUser/globalStorage/kiro.kiroagent/dev_data",
            "~/.copilot", "~/.minimax",
            "~/.gemini/antigravity/brain", "~/.gemini/antigravity-ide/brain", "~/.gemini/antigravity-cli/brain",
        ]).map { SourcePaths.expand($0) }
        watcher = FolderWatcher(paths: roots, hermesRoot: hermes) { [weak self] in
            self?.dbgWatcherEvents += 1
            self?.scheduleDebouncedRefresh()
        }
        watcher?.start()
    }

    /// 有新事件时的扫描间隔。打开面板时待执行的请求会提前。
    private var refreshInterval: TimeInterval {
        if panelOpen { return 20 }          // 面板打开：数据要新
        return isBurning ? 60 : 180
    }

    /// macOS 可能到写入方关闭文件才发送 FSEvents。复用活动探测读到的 mtime，不额外遍历目录。
    func observeLogWrites(_ activities: [ActivityDetector.SourceActivity], now: Date) {
        guard let newest = activities.compactMap(\.lastLogWrite).filter({ $0 <= now }).max(),
              newest > lastRefreshAt else { return }
        if panelOpen && lastRefreshAt < panelOpenedAt {
            refresh()
        } else {
            scheduleDebouncedRefresh()
        }
    }

    /// 节流式刷新：持续写入时也保证按间隔最多扫一次（旧防抖会无限推迟直到日志静止）
    func scheduleDebouncedRefresh() {
        let minInterval = refreshInterval
        let elapsed = Date().timeIntervalSince(lastRefreshAt)
        if elapsed >= minInterval {
            refresh()
            return
        }
        guard debouncedRefresh == nil else { return }   // 已有待执行任务，合并本次事件
        let delay = minInterval - elapsed
        let work = DispatchWorkItem { [weak self] in
            self?.debouncedRefresh = nil
            self?.refresh()
        }
        debouncedRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 已读闩锁：记录每个源「已查看到的完成时间」，避免切走后绿灯又亮
    func markRead(name: String, completedAt: Date) {
        let key = "readUpTo-\(name)"
        let value = completedAt.timeIntervalSince1970
        if abs(UserDefaults.standard.double(forKey: key) - value) > 1 {
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    /// 手动把所有源当前的结果标记为已读（CLI 类工具没有宿主 App，只能手动消灯）
    func markAllRead() {
        // 用当前时间作为已读水位：此刻之前的完成结果全部视为已读
        let now = Date()
        for (name, _) in sourceStates {
            markRead(name: name, completedAt: now)
        }
        // 立即刷新三态，让灯马上变灰
        pollActivity()
    }

    func isRead(name: String, completedAt: Date) -> Bool {
        let stored = UserDefaults.standard.double(forKey: "readUpTo-\(name)")
        return stored > 0 && completedAt.timeIntervalSince1970 <= stored + 1
    }

    /// 速率 = 今日总量在滑动窗口内的平均增速（采样来自统计刷新，无额外扫描开销）
    ///
    /// 窗口必须覆盖至少两轮刷新，否则算不出速率：
    /// 面板打开时 20s 一轮、燃烧中 60s、空闲 180s。之前窗口只有 25s，
    /// 于是「面板收起 + 正在跑 agent」时旧的采样点刚加进来就被清掉，
    /// burnRate 永远是 0，菜单栏和坞里都看不到速度。
    func updateRate(todayTotal: Int64, at now: Date) {
        burnRate = rateSampler.push(total: todayTotal, at: now)
        if burnRate == 0 && !isBurning { burnRate = nil }
        if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
            FileHandle.standardError.write(Data("DBG rate=\(burnRate ?? -1) samples=\(rateSampler.sampleCount) total=\(todayTotal) burning=\(isBurning)\n".utf8))
        }
    }

    /// 停止燃烧时清空速率
    func clearRate() {
        rateSampler.reset()
        burnRate = nil
    }

    func pollActivity() {
        guard startServices, !pollingActivity, ProcessInfo.processInfo.environment["TOKENMETER_NO_POLL"] == nil else { return }
        pollingActivity = true
        let pollWall = Date()
        lastPollAt = pollWall
        // 持续刷新「本次运行到过的时间」，供下次启动判断「关机前就已完成」的任务（最多每 60 秒落盘一次）
        if pollWall.timeIntervalSince(lastRunEndSaveAt) >= 60 {
            lastRunEndSaveAt = pollWall
            UserDefaults.standard.set(pollWall.timeIntervalSince1970, forKey: "lastRunEndAt")
        }
        dbgPollCount += 1
        let dbgT0 = Date()
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontName = frontApp?.localizedName
        let frontBundle = frontApp?.bundleIdentifier
        Task.detached(priority: .utility) { [weak self] in
            // 单次合并遍历：各源最后活动 + 顶层活动 + codexTurnState（不再重复打开 SQLite）
            let details = ActivityDetector.activitySnapshotWithDetails()
            let snapshot = details.activities
            let codexTurn = details.codexTurn
            let now = Date()
            // 精确状态信号（放在后台线程，避免阻塞 UI）
            let dshRunning = snapshot.first(where: { $0.name == "DSH" })?.taskRunning(now: now)
            let wbState = ActivityDetector.workBuddyState(now: now)
            let ombState = ActivityDetector.openMausBotState(now: now)
            let claudeHook = ActivityDetector.claudeHookState(now: now)
            let claudeRunning = claudeHook == nil
                ? snapshot.first(where: { $0.name == "Claude Code" })?.taskRunning(now: now) : nil
            let frontSource = ActivityDetector.sourceName(matching: frontName, bundleID: frontBundle)
            let claudeInObsidian = ActivityDetector.claudeViewedInObsidian(
                frontName: frontName, frontBundle: frontBundle)
            var lastActiveMap: [String: Date] = [:]
            for item in snapshot {
                if let d = item.lastActive { lastActiveMap[item.name] = d }
            }

            let dbgElapsed = Date().timeIntervalSince(dbgT0)
            await MainActor.run { [weak self] in self?.dbgPollSeconds += dbgElapsed }
            let states: [(name: String, st: Int, done: Date?, signal: DockSignal)] = snapshot.compactMap { item in
                guard let last = item.lastActive else { return nil }   // 无日志 = 未安装
                let top = item.topLevel ?? last
                let age = now.timeIntervalSince(top)
                let fresh = now.timeIntervalSince(last) <= ActivityDetector.defaultWindow
                // 能判断「是否正在看」的源给 3 分钟；其余（如通过 Obsidian 插件驱动的
                // Claude Code，前台永远是 Obsidian）无法感知已读，绿灯只保留 90 秒。
                let readWindow: TimeInterval = ActivityDetector.hasHostAppSignal(for: item.name) ? 180 : 90
                var st = fresh ? 0 : (age < readWindow ? 1 : 2)
                var done: Date? = top
                var signal = DockSignal.timestamp

                switch item.name {
                case "DSH":
                    // 长工具执行时日志可能几分钟不 flush：看日志尾部事件是否仍在推进
                    if let running = dshRunning {
                        signal = .sessionLock
                        st = running ? 0 : (age < readWindow ? 1 : 2)
                    }
                case "Codex":
                    // 以 thread_history sqlite 的 turn 状态为准（被继续的会话写在旧日期目录里）
                    if let cs = codexTurn {
                        if cs.running {
                            signal = .turnDatabase
                            st = 0
                        } else if let cdone = cs.lastCompleted {
                            done = cdone
                            if now.timeIntervalSince(cdone) < 180 {
                                signal = .turnDatabase
                                st = max(st, 1)
                            }
                        }
                    }
                case "Claude Code":
                    // ① 装了 hooks ⇒ 用事件精确判定（Stop 一触发就是结束）
                    // ② 否则回退日志尾部 stop_reason：
                    //    end_turn ⇒ 立刻熄灭；tool_use ⇒ 长工具期间保持亮灯
                    if let hook = claudeHook {
                        signal = .hook
                        if hook.running { st = 0 } else if st == 0 { st = 1 }
                    } else if let running = claudeRunning {
                        signal = .sessionEvent
                        if running { st = 0 } else if st == 0 { st = 1 }
                    }
                case "WorkBuddy":
                    if let wb = wbState { st = wb; signal = .workBuddy }
                case "OpenMausBot":
                    // 有真实已读回执，别用 mtime 推断（否则读完还要绿 3 分钟）
                    if let omb = ombState { st = omb; signal = .bot }
                default:
                    break
                }
                return (item.name, st, done, signal)
            }

            // 「燃烧中」直接由三态推导：状态准确，菜单栏火苗就不会在大任务中途熄灭
            let active = states.filter { $0.st == 0 }.map { $0.name }

            let finalLastActive = lastActiveMap
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.pollingActivity = false
                let signals = Dictionary(uniqueKeysWithValues: states.map { ($0.name, $0.signal) })
                if self.sourceSignals != signals { self.sourceSignals = signals }
                if self.sourceLastActive != finalLastActive {
                    self.sourceLastActive = finalLastActive
                }
                if active != self.burningSources {
                    self.burningSources = active
                    if active.isEmpty { self.clearRate() }
                }
                self.observeLogWrites(snapshot, now: now)
                // 用轮询节奏（约 10–30s）采样一次，而不是只等统计刷新（60s/180s）。
                // 这样 agent 一开跑，火苗档位和速率能在半分钟内动起来。
                if !active.isEmpty {
                    self.updateRate(todayTotal: self.summariesByRange[.today]?.counts.total ?? 0, at: now)
                }
                if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
                    FileHandle.standardError.write(Data(String(format: "DBG pollWall=%.2fs\n", Date().timeIntervalSince(pollWall)).utf8))
                    let desc = snapshot.map { "\($0.name):last=\($0.lastActive.map { String(format: "%.0fs", now.timeIntervalSince($0)) } ?? "-")" }.joined(separator: " ")
                    FileHandle.standardError.write(Data("DBG snapshot \(desc)\n".utf8))
                    FileHandle.standardError.write(Data("DBG active=\(active) states=\(states.map { "\($0.name)=\($0.st)" })\n".utf8))
                }
                // 已读闩锁：只要「正在看着某个工具」时它有待阅读任务，就把该完成时间记为已读，
                // 之后即使切走也不再亮绿（此前只在当前台时抑制，一离开就绿回来）
                let adjusted = states.map { item -> (String, Int) in
                    guard item.st == 1 else { return (item.name, item.st) }
                    // 上次退出之前就完成的 → 直接视为已读（重启后不会再骗我们「刚完成」）
                    if let prev = self.previousExitAt, let done = item.done, done <= prev {
                        return (item.name, 2)
                    }
                    // WorkBuddy 有自己的真实已读回执，不用我们猜
                    if item.name == "WorkBuddy" {
                        return (item.name, ActivityDetector.sourceBundleIDs[item.name] == frontBundle ? 2 : item.st)
                    }
                    let isFrontHost = frontSource == item.name
                        || (ActivityDetector.sourceBundleIDs[item.name].map { $0 == frontBundle } ?? false)
                        || (item.name == "Claude Code" && claudeInObsidian)
                    guard isFrontHost || item.done != nil else { return (item.name, item.st) }
                    if isFrontHost, let done = item.done {
                        self.markRead(name: item.name, completedAt: done)
                        return (item.name, 2)
                    }
                    if let done = item.done, self.isRead(name: item.name, completedAt: done) {
                        return (item.name, 2)
                    }
                    return (item.name, item.st)
                }
                // 状态没变就不要赋值：@Published 每次赋值都会让坞整树重绘
                var statesChanged = adjusted.count != self.sourceStates.count
                if !statesChanged {
                    for i in adjusted.indices {
                        if adjusted[i].0 != self.sourceStates[i].0
                            || adjusted[i].1 != self.sourceStates[i].1 {
                            statesChanged = true
                            break
                        }
                    }
                }
                let installedChanged = adjusted.map { $0.0 } != self.sourceStates.map { $0.0 }
                if statesChanged { self.sourceStates = adjusted }
                if installedChanged {
                    self.dockController.apply(mode: self.sideDock, model: self, useSaved: true)
                }
            }
        }
    }

    /// 悬浮坞回到默认位置（右键菜单用，等价于双击坞）
    func resetDockPosition() {
        dockController.resetPosition(mode: sideDock == "left" ? "left" : "right")
    }

    /// 隐藏坞里的某个工具（右键该工具行）
    func hideDockSource(_ name: String) {
        hiddenDockSources.insert(name)
    }

    /// 语言变化：同步数字单位并重建界面（面板标题、菜单栏文案都受影响）
    func languageChanged() {
        Fmt.english = L10n.isEnglish
        objectWillChange.send()
        refresh()
    }

    /// 退出时记录时间，供下次启动判断「关机前已完成」
    func noteRunEnd() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastRunEndAt")
    }

    func refresh() {
        if ProcessInfo.processInfo.environment["TOKENMETER_NO_SCAN"] != nil { return }
        debouncedRefresh?.cancel()
        debouncedRefresh = nil
        guard !scanning else {
            // 手动刷新、改价或跨日恰好发生在扫描中，待本轮结束后合并补扫一次。
            refreshRequested = true
            return
        }
        dbgRefreshCount += 1
        scanning = true
        scanStartedAt = Date()
        scanSnapshot = ScanProgressSnapshot()
        scanLabel = ""
        let progress = ScanProgress()
        progress.start(total: lastFileTotal)
        scanProgress = progress
        lastRefreshAt = Date()
        let previous = refreshKey
        let needsPreview = summariesByRange.isEmpty
        let shouldPrune = lastRefreshAt.timeIntervalSince(lastPruneAt) > 3600
        let english = L10n.isEnglish
        Task.detached(priority: panelOpen ? .userInitiated : .utility) { [weak self] in
            guard let self else { return }
            let zone = TimeZone.current.identifier
            let pricing = PricingTable.load()
            var cache = CacheStore.take()
            let t0 = Date()
            // 仅首次冷启动预览近期用量。预览没有历史范围、不可分享、不参与提醒或持久化。
            if needsPreview, cache.entries.isEmpty {
                let cutoff = Calendar.current.date(byAdding: .day, value: -2, to: t0)
                let quick = Aggregator.scan(cache: &cache, recentOnlySince: cutoff)
                if !quick.buckets.isEmpty {
                    let preview = Aggregator.summarizeAll(buckets: quick.buckets, ranges: [.today, .yesterday],
                                                          pricing: pricing, statuses: quick.statuses, now: t0, series: false)
                    await MainActor.run {
                        if Calendar.current.isDateInToday(t0), zone == TimeZone.current.identifier {
                            self.summariesByRange = preview
                        }
                    }
                }
            }

            let scanned = Aggregator.scan(cache: &cache, progress: progress)
            if shouldPrune { cache.pruneMissingEntries() }
            let now = Date()
            let beforeSave = cache.snapshotID
            var key = RefreshKey(cacheID: cache.revision, usage: cache.usageSignature(scanned.buckets),
                                 prices: pricing.prices, statuses: scanned.statuses,
                                 hour: Calendar.current.dateInterval(of: .hour, for: now)?.start,
                                 zone: zone, english: english)
            let complete = !scanned.statuses.contains(where: \.hasReadFailure)
            let unchanged = complete && !cache.dirty && key == previous
            let sessions = unchanged ? nil : SessionIndex(cache: cache)
            // 保存走后台任务，文件级变化与内存结果是否需要更新分开处理。
            if cache.dirty { cache.save() }
            let concurrentWrite = cache.snapshotID != beforeSave
            key.cacheID = cache.revision
            let savedKey = key
            CacheStore.store(cache)
            cache = ScanCache()
            if shouldPrune { malloc_zone_pressure_relief(nil, 0) }
            if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
                FileHandle.standardError.write(Data(String(format: "DBG scan %.3fs unchanged=%d\n",
                    Date().timeIntervalSince(t0), unchanged ? 1 : 0).utf8))
            }
            if unchanged {
                await MainActor.run {
                    self.updateRate(todayTotal: self.summariesByRange[.today]?.counts.total ?? 0, at: now)
                    self.finishRefresh(now, pruned: shouldPrune)
                }
                return
            }
            let all = Aggregator.summarizeAll(buckets: scanned.buckets, pricing: pricing,
                                              statuses: scanned.statuses, now: now)
            let issues = DataCheck.run(buckets: scanned.buckets, statuses: scanned.statuses, now: now)
                + DataCheck.pricingIssues(buckets: scanned.buckets, pricing: pricing)
            await MainActor.run {
                guard !concurrentWrite, L10n.isEnglish == english, Calendar.current.isDateInToday(now),
                      zone == TimeZone.current.identifier else {
                    self.refreshRequested = true
                    self.finishRefresh(now, pruned: shouldPrune)
                    return
                }
                self.lastBuckets = scanned.buckets
                self.lastPricing = pricing
                self.lastSessions = sessions ?? SessionIndex()
                self.lastFullScanAt = now
                self.lastFileTotal = scanned.statuses.reduce(0) { $0 + $1.files }
                self.refreshKey = complete ? savedKey : nil
                self.filteredCache = nil
                self.summariesByRange = all
                self.updateRate(todayTotal: all[.today]?.counts.total ?? 0, at: now)
                if self.dataIssues != issues { self.dataIssues = issues }
                if complete {
                    SummaryCache.save(all, at: now, pricing: pricing)
                } else {
                    self.burstMonitor = UsageBurstMonitor()
                }
                self.finishRefresh(now, pruned: shouldPrune)
            }
        }
    }

    private func finishRefresh(_ now: Date, pruned: Bool) {
        if pruned { lastPruneAt = now }
        if startServices, !refreshRequested, hasCompleteSnapshot {
            evaluateBudget()
            evaluateBurst(at: now)
        }
        lastScan = now
        scanning = false
        scanStartedAt = nil
        scanProgress = nil
        if refreshRequested {
            refreshRequested = false
            refresh()
        }
    }
}

#endif
