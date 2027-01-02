#if os(macOS)
import SwiftUI
import Darwin
import AppKit
import ServiceManagement
import Combine
@preconcurrency import TokenMeterCore

@MainActor
final class AppModel: ObservableObject {
    /// 所有范围的预计算结果：切换范围 = 内存查表，瞬时响应
    @Published private(set) var summariesByRange: [RangeKind: Summary] = [:]
    /// 最近一次扫描的原始分桶与价目表：导出 CSV 用（不参与 UI 渲染）
    var lastBuckets: [UsageBucket] = []
    var lastPricing: PricingTable = .load()
    var lastSessions = SessionIndex()
    var detailSheetOpen = false
    var idleTrimWorkItem: DispatchWorkItem?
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
    var lastFullScanAt: Date?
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
    /// 面板（菜单栏或悬浮坞打开的是同一个窗口）能显示进度，坞图标本身不显示。
    /// detailOpen 保留给既有进度测试与旧状态调用。
    var detailOpen = false {
        didSet {
            if scanning && detailOpen != oldValue { updateScanProgressTimer() }
        }
    }
    @Published var updateChecking = false
    @Published var pricingSyncing = false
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
                cancelIdleSessionTrim()
                panelOpenedAt = Date()
                if debouncedRefresh != nil || (!scanning && Date().timeIntervalSince(lastRefreshAt) >= refreshInterval) {
                    refresh()
                }
                if Date().timeIntervalSince(lastPollAt) >= 5 { pollActivity() }
            } else {
                scheduleIdleSessionTrimIfNeeded()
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
    let dockController = SideDockController()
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
    @Published var burnRate: Int64? {
        didSet {
            if isBurning && burnRate != oldValue { updateFlameTimer() }
        }
    }
    var rateSampler = BurnRateSampler()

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
    static let forceBurn = ProcessInfo.processInfo.environment["TOKENMETER_FORCE_BURN"] != nil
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
    @Published private(set) var burstCostLimit: Double = UserDefaults.standard.double(forKey: "burstCostLimit")
    @Published var notificationNotice: String?
    let notificationSender = NotificationSender()
    var burstMonitor = UsageBurstMonitor()
    private var burstTimer: Timer?

    func setBurstLimit(_ value: Int64) {
        notificationSender.cancel(prefix: "burstAlert-tokens-")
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

    func setBurstCostLimit(_ value: Double) {
        notificationSender.cancel(prefix: "burstAlert-cost-")
        let clean = (value.isFinite && value > 0) ? value : 0
        burstCostLimit = clean
        UserDefaults.standard.set(clean, forKey: "burstCostLimit")
        burstMonitor = UsageBurstMonitor()
        notificationNotice = nil
        updateBurstTimer()
        if clean > 0 && startServices {
            requestNotificationAuth()
            refresh()
        }
    }

    private func updateBurstTimer() {
        burstTimer?.invalidate()
        burstTimer = nil
        guard startServices, (burstLimit > 0 || burstCostLimit > 0) else { return }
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
    /// 单工具订阅的每月重置时间（日/时/分；缺省每月 1 日 00:00）
    @Published var subscriptionResetAnchors: [String: SubscriptionResetAnchor] = {
        if let data = UserDefaults.standard.data(forKey: "subscriptionResetTimes"),
           let map = try? JSONDecoder().decode([String: SubscriptionResetAnchor].self, from: data) {
            return map
        }
        // 0.22.42 保存的仅日期配置自动迁移为 00:00 重置
        if let data = UserDefaults.standard.data(forKey: "subscriptionCycleStartDays"),
           let old = try? JSONDecoder().decode([String: Int].self, from: data) {
            return old.mapValues { SubscriptionResetAnchor(day: $0) }
        }
        return [:]
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(subscriptionResetAnchors) {
                UserDefaults.standard.set(data, forKey: "subscriptionResetTimes")
            }
        }
    }
    /// 跨工具订阅套餐（按 provider 归集，如 OpenCode Go 的 opencode-go）
    @Published var subscriptionPlans: [SubscriptionPlan] = {
        guard let data = UserDefaults.standard.data(forKey: "subscriptionPlans") else { return [] }
        return SubscriptionPlans.decode(data)
    }() {
        didSet {
            if let data = SubscriptionPlans.encode(subscriptionPlans) {
                UserDefaults.standard.set(data, forKey: "subscriptionPlans")
            }
            evaluateBudget()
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

    var filteredCache: (key: FilterKey, value: Summary?)?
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
    var harnessIconsLoaded = false

    /// 侧边坞工具的自定义显示顺序（空 = 默认扫描顺序）。只存名字；
    /// 已不存在的源自动忽略，新装的源补在末尾。排序只影响渲染顺序，高度不变。
    @Published var dockSourceOrder: [String] = UserDefaults.standard.stringArray(forKey: "dockSourceOrder") ?? [] {
        didSet {
            guard dockSourceOrder != oldValue else { return }
            UserDefaults.standard.set(dockSourceOrder, forKey: "dockSourceOrder")
        }
    }
    /// 侧边坞是否展示 harness 状态条（总开关）
    @Published var dockShowHarness: Bool = UserDefaults.standard.object(forKey: "dockShowHarness") == nil ? true : UserDefaults.standard.bool(forKey: "dockShowHarness") {
        didSet {
            UserDefaults.standard.set(dockShowHarness, forKey: "dockShowHarness")
            dockController.apply(mode: sideDock, model: self, useSaved: true)
        }
    }
    /// 已安装数据源的显示顺序：自定义顺序优先，其余按默认扫描顺序补齐。
    /// 隐藏的源也保留在序列里（只是不渲染），上下移动时才不会跟隐藏项错位。
    var orderedDockSourceNames: [String] {
        DockSourceOrder.ordered(installed: sourceStates.map(\.0), saved: dockSourceOrder)
    }
    var visibleDockSources: [(String, Int)] {
        guard dockShowHarness else { return [] }
        var states: [String: Int] = [:]
        for (name, st) in sourceStates where states[name] == nil { states[name] = st }
        return orderedDockSourceNames.compactMap { name in
            guard let st = states[name], !hiddenDockSources.contains(name) else { return nil }
            return (name, st)
        }
    }

    /// 菜单栏是否有空间显示速度。仅在自动模式下决定显隐。
    @Published var menuBarCrowded = false
    /// 菜单栏与悬浮坞共用速度设置，延用原有的持久化键。
    @Published var rateDisplayMode: String = UserDefaults.standard.string(forKey: "menuBarRateMode") ?? "auto" {
        didSet { UserDefaults.standard.set(rateDisplayMode, forKey: "menuBarRateMode") }
    }

    /// 调试：TOKENMETER_HEARTBEAT 覆盖火苗心跳间隔（秒）。只读一次，timer 创建时用。
    private static let heartbeatOverride: TimeInterval? = {
        guard let v = ProcessInfo.processInfo.environment["TOKENMETER_HEARTBEAT"].flatMap(Double.init),
              v.isFinite, v > 0 else { return nil }
        return v
    }()

    // 按需解码。只有带火星的两档需要单独的小尺寸稿。
    private static let calmSheet = FlameSheet(.calm)
    private static let warmSheet = FlameSheet(.warm)
    private static let hotSheet = FlameSheet(.hot)
    private static let infernoSheet = FlameSheet(.inferno)
    private static let infernoBigSheet = FlameSheet(.inferno, big: true)
    private static let blastSheet = FlameSheet(.blast)
    private static let blastBigSheet = FlameSheet(.blast, big: true)

    /// 档位阈值：≥4K 微旺，≥15K 旺盛，≥30K 猛燃（多舌），≥50K 爆燃（最高档）
    static let warmRateThreshold: Int64 = 4_000
    static let intenseRateThreshold: Int64 = 15_000
    static let infernoRateThreshold: Int64 = 30_000
    static let blastRateThreshold: Int64 = 50_000

    enum FlameTier: String {
        case calm, warm, hot, inferno, blast

        var layout: FlameLayout {
            switch self {
            case .calm, .warm: return FlameLayout(columns: 20, rows: 18, period: 6, step: 2, border: 0)
            case .hot, .inferno: return FlameLayout(columns: 20, rows: 18, period: 6, step: 1, border: 0)
            case .blast: return FlameLayout(columns: 9, rows: 5, period: 1.48, step: 1, border: 1)
            }
        }
    }

    var flameTier: FlameTier {
        // 诊断：TOKENMETER_FLAME_TIER=calm|warm|hot|inferno|blast 强制档位
        if let forced = Self.forcedFlameTier.flatMap(FlameTier.init(rawValue:)) { return forced }
        let rate = burnRate ?? 0
        if rate >= Self.blastRateThreshold { return .blast }
        if rate >= Self.infernoRateThreshold { return .inferno }
        if rate >= Self.intenseRateThreshold { return .hot }
        if rate >= Self.warmRateThreshold { return .warm }
        // 启动时暂无有效采样，沿用微旺。测得 1…3999 tokens/s 后回到平稳。
        return isBurning && rate == 0 ? .warm : .calm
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

    func flameSheet(for pointSize: CGFloat) -> FlameSheet? {
        let big = pointSize >= 18
        switch flameTier {
        case .blast:
            return (big ? Self.blastBigSheet : nil) ?? Self.blastSheet ?? Self.infernoSheet
        case .inferno:
            return (big ? Self.infernoBigSheet : nil) ?? Self.infernoSheet ?? Self.hotSheet
        case .hot: return Self.hotSheet ?? Self.calmSheet
        case .warm: return Self.warmSheet ?? Self.calmSheet
        case .calm: return Self.calmSheet
        }
    }

    /// 正常使用由 Core Animation 播放。保留诊断用的时钟覆盖和旧菜单栏路径。
    static let oldBarFlame = ProcessInfo.processInfo.environment["TOKENMETER_OLD_BARFLAME"] != nil
    let flame = FlameTicker(automatic: heartbeatOverride == nil && !oldBarFlame)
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
    /// watcher 报告过写入、等下一次活动轮询（把空闲 45 秒门限降到 5 秒）
    private var activityPollPending = false
    private var lastRunEndSaveAt: Date = .distantPast
    private var lastPruneAt: Date = .distantPast
    private var dayChangeObserver: NSObjectProtocol?
    private var zoneChangeObserver: NSObjectProtocol?
    /// 上次扫描的文件总数（用作下次进度条分母）
    private var lastFileTotal: Int = 0

    let startServices: Bool
    /// 订阅额度：后台低频查询官方额度并缓存，不保存登录凭据
    let quota = QuotaStore()
    private var quotaObservation: AnyCancellable?
    private var quotaAdvisorObservation: AnyCancellable?
    var quotaAdvisorAuthRequested = false
    /// 额度即将重置且剩余较多时发送系统通知；面板与悬浮坞的额度节奏提示不受此开关影响。
    @Published var quotaAdvisorAlerts: Bool = UserDefaults.standard.bool(forKey: "quotaAdvisorAlerts") {
        didSet {
            UserDefaults.standard.set(quotaAdvisorAlerts, forKey: "quotaAdvisorAlerts")
            if quotaAdvisorAlerts {
                quotaAdvisorAuthRequested = false
                evaluateQuotaAdvisor()
            } else {
                notificationSender.cancel(prefix: "quotaAdvisorAlert-")
            }
        }
    }
    /// AI 复盘/问数使用的本机 CLI：auto / codex / claude / opencode
    @Published var aiProviderPreference: String = UserDefaults.standard.string(forKey: "aiProviderPreference") ?? "auto" {
        didSet { UserDefaults.standard.set(aiProviderPreference, forKey: "aiProviderPreference") }
    }
    /// 是否把会话短标题（前 30 字）放进 AI 分析上下文；关闭后只发送汇总数字。
    @Published var aiIncludeSessionTitles: Bool = UserDefaults.standard.object(forKey: "aiIncludeSessionTitles") as? Bool ?? true {
        didSet { UserDefaults.standard.set(aiIncludeSessionTitles, forKey: "aiIncludeSessionTitles") }
    }

    init(startServices: Bool = true) {
        self.startServices = startServices
        guard startServices else { return }
        loadHarnessIcons()   // 图标随包内置/系统图标，启动即可用，避免坞上出现字母占位
        // 嵌套 ObservableObject 的变更转发给 AppModel，面板才能随额度到达而刷新
        quotaObservation = quota.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        quotaAdvisorObservation = quota.$providers.sink { [weak self] providers in
            self?.evaluateQuotaAdvisor(providers: providers)
        }
        quota.start()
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
        SummaryCache.cleanupLegacyFiles()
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
                // 但 watcher 报告过目录写入时要快：pending 时 5 秒即可再查一次，
                // 否则新开的工具会话最长要等 45 秒才亮呼吸灯。
                let now = Date()
                let minGap: TimeInterval = self.panelOpen ? 0 : (self.isBurning ? 20 : 45)
                let gap = self.activityPollPending ? min(5, minGap) : minGap
                if now.timeIntervalSince(self.lastPollAt) < gap { return }
                self.activityPollPending = false
                self.pollActivity()
            }
        }
        updateFlameTimer()
    }

    private func updateFlameTimer() {
        guard flame.animationStart == nil else { return }
        guard isBurning else {
            flameTimer?.invalidate()
            flameTimer = nil
            return
        }
        // 手动时钟可能冻结，切档时也要按当前时刻立即换算为新图集的帧号。
        let layout = flameTier.layout
        flame.advance(elapsed: 0, layout: layout)
        let interval = Self.heartbeatOverride ?? (1 / layout.preferredFPS)
        guard flameTimer?.timeInterval != interval else { return }
        // 换挡只改变采样频率，沿用上次心跳，避免从头播放或吞掉一段时间。
        if flameTimer == nil { lastHeartbeat = ProcessInfo.processInfo.systemUptime }
        flameTimer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.flame.advance(elapsed: now - self.lastHeartbeat, layout: self.flameTier.layout)
                self.lastHeartbeat = now
            }
        }
        t.tolerance = interval * 0.05
        RunLoop.main.add(t, forMode: .common)
        flameTimer = t
    }

    func beginScanProgress() -> ScanProgress {
        scanning = true
        scanStartedAt = Date()
        scanSnapshot = ScanProgressSnapshot()
        scanLabel = ""
        let progress = ScanProgress()
        progress.start(total: lastFileTotal)
        scanProgress = progress
        return progress
    }

    private func sampleScanProgress() {
        guard let p = scanProgress else { return }
        let next = ScanProgressSnapshot(fraction: p.fraction, done: p.done, total: p.total)
        if scanLabel != p.label { scanLabel = p.label }
        if scanSnapshot != next { scanSnapshot = next }
    }

    private func updateScanProgressTimer() {
        guard scanning && (panelOpen || detailOpen) else {
            scanProgressTimer?.invalidate()
            scanProgressTimer = nil
            return
        }
        sampleScanProgress()   // 打开面板即显示最新进度
        let interval: TimeInterval = panelOpen || sideDock != "off" ? 0.30 : 0.75
        if scanProgressTimer?.timeInterval == interval { return }
        scanProgressTimer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleScanProgress() }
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
        let roots = (WorkBuddySource.logDirectories + AgentLogPaths().watchDirectories + [
            "~/.claude/projects", "~/.codex/sessions", "~/.codex/archived_sessions",
            "~/.dsh/sessions", "~/.local/share/opencode",
            "~/.hermes", "~/.zcode/cli/db",
            "~/.openmausbot/usage", "~/.openmausbot/events", "~/.reasonix", "~/.factory/sessions",
            "~/Library/Application Support/KiroUser/globalStorage/kiro.kiroagent/dev_data",
            "~/.copilot", "~/.minimax",
            "~/.omp/agent/sessions", "~/.codebuddy/traces",
        ]).map { SourcePaths.expand($0) }
        watcher = FolderWatcher(paths: roots, hermesRoot: hermes) { [weak self] in
            self?.dbgWatcherEvents += 1
            self?.scheduleDebouncedRefresh()
            // 目录有写入就尽快刷新活动状态（坞呼吸灯）——
            // 以前只能等 5 秒定时器里的空闲 45 秒门限，新开一个工具的会话要近 45 秒才亮灯。
            self?.noteLogWriteEvent()
        }
        watcher?.startIfPathsChanged()
    }

    /// watcher 报告目录有写入：尽快刷新活动状态（坞呼吸灯）。
    /// 节流规则：距上次轮询 ≥5 秒、且没有轮询在跑时立即查；否则记一个待办，
    /// 由 5 秒定时器在满足 5 秒间隔后立刻补查（绕过空闲 45 秒门限）。
    private func noteLogWriteEvent() {
        activityPollPending = true
        if !pollingActivity, Date().timeIntervalSince(lastPollAt) >= 5 {
            activityPollPending = false
            pollActivity()
        }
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

    nonisolated static func hideWorkBuddyUnread(done: Date?, previousExitAt: Date?, frontBundle: String?) -> Bool {
        if let previousExitAt, let done, done <= previousExitAt { return true }
        return ActivityDetector.sourceBundleIDs["WorkBuddy"] == frontBundle
    }

    func pollActivity() {
        guard startServices, !pollingActivity, ProcessInfo.processInfo.environment["TOKENMETER_NO_POLL"] == nil else { return }
        if watcher?.startIfPathsChanged() == true { scheduleDebouncedRefresh() }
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
        Task.detached(priority: .utility) { [weak self, previousExitAt] in
            // 单次合并遍历：各源最后活动 + 顶层活动 + codexTurnState（不再重复打开 SQLite）
            let details = ActivityDetector.activitySnapshotWithDetails()
            let snapshot = details.activities
            let codexTurn = details.codexTurn
            let now = Date()
            var lastActiveMap: [String: Date] = [:]
            for item in snapshot {
                if let d = item.lastActive { lastActiveMap[item.name] = d }
            }
            // 精确状态信号（放在后台线程，避免阻塞 UI）
            let dshRunning = snapshot.first(where: { $0.name == "DSH" })?.taskRunning(now: now)
            // WorkBuddy / OpenMausBot 没有进程兜底；Claude 除 hook 外还有会话事件与
            // 非交互进程兜底。没有日志时间时下方会跳过该来源，有旧日志时仍要检查
            // 数据库、回执和 hook，不能只按日志新鲜度过滤。
            let debug = ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil
            let wb = snapshot.first { $0.name == "WorkBuddy" }
            let hideWBUnread = Self.hideWorkBuddyUnread(done: wb?.topLevel ?? wb?.lastActive,
                                                       previousExitAt: previousExitAt, frontBundle: frontBundle)
            // 即使待阅读不会显示，仍需查询运行态。调试输出保留未经调整的三态。
            let wbState = wb?.lastActive == nil ? nil
                : ActivityDetector.workBuddyState(now: now, includeUnread: debug || !hideWBUnread)
            let ombState = ActivityDetector.openMausBotState(now: now)
            let claudeHook = lastActiveMap["Claude Code"] == nil ? nil : ActivityDetector.claudeHookState(now: now)
            let claudeRunning = claudeHook == nil
                ? snapshot.first(where: { $0.name == "Claude Code" })?.taskRunning(now: now) : nil
            // 非交互 CLI 任务（Antigravity / CodeBuddy / Oh My Pi / Codex exec /
            // Claude -p / OpenCode run）可能整轮结束才落盘、写入间隔超过 60 秒，
            // 甚至完全不写日志（--ephemeral / --no-session-persistence）：
            // 进程还在跑就按「运行中」算。
            let cliProc = ActivityDetector.runningCLIs()
            let frontSource = ActivityDetector.sourceName(matching: frontName, bundleID: frontBundle)
            let claudeInObsidian = ActivityDetector.claudeViewedInObsidian(
                frontName: frontName, frontBundle: frontBundle)

            let dbgElapsed = Date().timeIntervalSince(dbgT0)
            await MainActor.run { [weak self] in self?.dbgPollSeconds += dbgElapsed }
            let states: [(name: String, st: Int, done: Date?, signal: DockSignal)] = snapshot.compactMap { item in
                let procRunning: Bool
                switch item.name {
                case "Antigravity": procRunning = cliProc.antigravity
                case "CodeBuddy": procRunning = cliProc.codebuddy
                case "Oh My Pi": procRunning = cliProc.ohMyPi
                case "Codex": procRunning = cliProc.codexExec
                case "Claude Code": procRunning = cliProc.claudePrint
                case "OpenCode": procRunning = cliProc.openCodeRun
                default: procRunning = false
                }
                let liveOpenMausBot = item.name == "OpenMausBot" && ombState == 0
                guard let last = item.lastActive ?? (procRunning || liveOpenMausBot ? now : nil) else { return nil }   // 无日志且没在跑 = 未安装
                let top = item.topLevel ?? last
                let age = now.timeIntervalSince(top)
                let fresh = now.timeIntervalSince(last) <= ActivityDetector.defaultWindow
                // 能判断「是否正在看」的源给 3 分钟；其余（如通过 Obsidian 插件驱动的
                // Claude Code，前台永远是 Obsidian）无法感知已读，绿灯只保留 90 秒。
                let readWindow: TimeInterval = ActivityDetector.hasHostAppSignal(for: item.name) ? 180 : 90
                var st = procRunning ? 0 : (fresh ? 0 : (age < readWindow ? 1 : 2))
                var done: Date? = top
                var signal: DockSignal = procRunning ? .process : .timestamp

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
                        } else if procRunning {
                            // codex exec --ephemeral 不写任务库也不写会话日志：进程在跑就是运行中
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
                    // ③ 非交互 -p/--print 进程（含 --no-session-persistence）在跑 ⇒ 运行中
                    if procRunning {
                        break
                    } else if let hook = claudeHook {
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
                if debug {
                    FileHandle.standardError.write(Data(String(format: "DBG pollWall=%.2fs\n", Date().timeIntervalSince(pollWall)).utf8))
                    let desc = snapshot.map { "\($0.name):last=\($0.lastActive.map { String(format: "%.0fs", now.timeIntervalSince($0)) } ?? "-")" }.joined(separator: " ")
                    FileHandle.standardError.write(Data("DBG snapshot \(desc)\n".utf8))
                    FileHandle.standardError.write(Data("DBG active=\(active) states=\(states.map { "\($0.name)=\($0.st)" })\n".utf8))
                }
                // 已读闩锁：只要「正在看着某个工具」时它有待阅读任务，就把该完成时间记为已读，
                // 之后即使切走也不再亮绿（此前只在当前台时抑制，一离开就绿回来）
                let adjusted = states.map { item -> (String, Int) in
                    guard item.st == 1 else { return (item.name, item.st) }
                    // 与查询时共享同一轮的前台和退出时间判断，开库失败时的时间戳推断也适用。
                    if item.name == "WorkBuddy" {
                        return (item.name, hideWBUnread ? 2 : item.st)
                    }
                    // 上次退出之前就完成的 → 直接视为已读（重启后不会再骗我们「刚完成」）
                    if let prev = self.previousExitAt, let done = item.done, done <= prev {
                        return (item.name, 2)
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

    /// 字典生成的分桶顺序不固定。文件有变化时，签名只作初筛，还要逐桶核对内容和重复次数。
    nonisolated static func sameUsage(_ lhs: [UsageBucket], _ rhs: [UsageBucket]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        if lhs == rhs { return true }
        var remaining = [UsageBucket: Int](minimumCapacity: lhs.count)
        for bucket in lhs { remaining[bucket, default: 0] += 1 }
        for bucket in rhs {
            guard let count = remaining[bucket], count > 0 else { return false }
            remaining[bucket] = count - 1
        }
        return true
    }

    func refresh() {
        if ProcessInfo.processInfo.environment["TOKENMETER_NO_SCAN"] != nil { return }
        quota.refreshIfStale()
        debouncedRefresh?.cancel()
        debouncedRefresh = nil
        guard !scanning else {
            // 手动刷新、改价或跨日恰好发生在扫描中，待本轮结束后合并补扫一次。
            refreshRequested = true
            return
        }
        dbgRefreshCount += 1
        let progress = beginScanProgress()
        lastRefreshAt = Date()
        let previous = refreshKey
        let previousBuckets = lastBuckets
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
            let matchingKey = complete && key == previous
            let unchanged = matchingKey && !cache.dirty
            // 任务状态等元数据写入也会推进日志偏移。仍需保存扫描缓存并刷新会话归属。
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
            if matchingKey && (unchanged || Self.sameUsage(previousBuckets, scanned.buckets)) {
                await MainActor.run {
                    if !concurrentWrite, self.refreshKey == previous, L10n.isEnglish == english,
                       Calendar.current.isDateInToday(now), zone == TimeZone.current.identifier {
                        if let sessions { self.lastSessions = sessions }
                        self.refreshKey = savedKey
                        self.updateRate(todayTotal: self.summariesByRange[.today]?.counts.total ?? 0, at: now)
                    } else {
                        self.refreshRequested = true
                    }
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
        } else {
            scheduleIdleSessionTrimIfNeeded()
        }
    }
}

#endif
