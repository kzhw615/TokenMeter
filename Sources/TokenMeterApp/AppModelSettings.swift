#if os(macOS)
import Foundation
import Darwin
import AppKit
@preconcurrency import TokenMeterCore

/// `AppModel` 的设置读写、过滤缓存、图标加载、已读水位、速率及闲置内存治理辅助模块
extension AppModel {
    static let harnessAppPaths: [String: String] = [
        "WorkBuddy": "/Applications/WorkBuddy.app",
    ]
    static let harnessBundledIcons: [String: String] = [
        "Claude Code": "claude",
        "Codex": "codex",
        "DSH": "deepseek",
        "OpenCode": "opencode",
        "Hermes": "hermes",
        "ZCode": "zcode",
        "Reasonix": "reasonix",
        "Droid": "droid",
        "Kiro": "kiro",
        "Copilot CLI": "copilot",
        "MiniMax Code": "minimax",
        "Qoder": "qoder",
        "OpenMausBot": "openmausbot",
        "Antigravity": "antigravity",
        "Oh My Pi": "ohmy_pi",
        "CodeBuddy": "codebuddy",
    ]

    struct FilterKey: Equatable {
        let tool: String?
        let project: String?
        let range: RangeKind
        let scanAt: Date?
    }

    // MARK: - 订阅制工具估算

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

    func subscriptionResetAnchor(for tool: String) -> SubscriptionResetAnchor {
        subscriptionResetAnchors[tool] ?? .naturalMonth
    }

    func setSubscriptionResetAnchor(_ anchor: SubscriptionResetAnchor, for tool: String) {
        let normalized = SubscriptionResetAnchor(day: anchor.day, hour: anchor.hour, minute: anchor.minute)
        if normalized == .naturalMonth { subscriptionResetAnchors.removeValue(forKey: tool) }
        else { subscriptionResetAnchors[tool] = normalized }
    }

    func costBreakdown(for s: Summary) -> (payg: Double, subscription: Double) {
        guard !subscriptionTools.isEmpty || !subscriptionPlans.isEmpty else { return (s.cost, 0) }
        let coverage = SubscriptionAccounting.coverage(for: s, plans: subscriptionPlans,
                                                       subscribedTools: subscriptionTools)
        return (coverage.paygCost, coverage.coveredCost)
    }

    /// 当前扣费周期的订阅回本报表（每个套餐/单工具订阅按各自起始日，已去重）。
    func subscriptionSummary() -> SubscriptionSummary? {
        guard lastFullScanAt != nil else { return nil }
        return SubscriptionAccounting.report(
            buckets: lastBuckets, pricing: lastPricing,
            plans: subscriptionPlans, subscribedTools: subscriptionTools,
            toolFees: subscriptionFees, toolResetAnchors: subscriptionResetAnchors,
            now: Date())
    }

    /// 本月日志中能识别到 provider 的用量，供套餐编辑器推荐与预览。
    func availableSubscriptionProviders() -> [ProviderStat] {
        (summariesByRange[.thisMonth]?.providers ?? []).filter { !$0.tools.isEmpty }
    }

    func effectiveCost(for s: Summary) -> Double {
        excludeSubscriptionFromBudget ? costBreakdown(for: s).payg : s.cost
    }

    // MARK: - 过滤聚合记忆化

    func filteredSummary(tool: String?, project: String?) -> Summary? {
        guard tool != nil || project != nil else { return summary }
        guard lastFullScanAt != nil else { return nil }
        let key = FilterKey(tool: tool, project: project, range: range, scanAt: lastFullScanAt)
        if let hit = filteredCache, hit.key == key { return hit.value }
        let filtered = UsageScope(tool: tool, project: project).filter(lastBuckets)
        let statuses = summary?.sourceStatuses ?? []
        let value = Aggregator.summarize(buckets: filtered, range: range, pricing: lastPricing, statuses: statuses,
                                         now: summary?.generatedAt ?? Date())
        filteredCache = (key, value)
        return value
    }

    // MARK: - 图标与菜单栏文本

    func loadHarnessIcons() {
        guard !harnessIconsLoaded else { return }
        harnessIconsLoaded = true
        var icons: [String: NSImage] = [:]
        for (name, res) in Self.harnessBundledIcons {
            if let url = Bundle.module.url(forResource: res, withExtension: "png", subdirectory: "harness"),
               let img = NSImage(contentsOf: url), img.size.width > 0 {
                // 统一裁掉透明边距并按同一占比缩放：各 PNG 自带 padding 不同（81%–100%）
                icons[name] = HarnessIconNormalizer.normalize(img) ?? img
            }
        }
        for (name, path) in Self.harnessAppPaths where FileManager.default.fileExists(atPath: path) {
            let img = NSWorkspace.shared.icon(forFile: path)
            // App 图标（WorkBuddy）内容只占 ~84%，归一化后才和 CodeBuddy 等内置图标一样大
            if img.size.width > 0 { icons[name] = HarnessIconNormalizer.normalize(img) ?? img }
        }
        if let hide = ProcessInfo.processInfo.environment["TOKENMETER_HIDE_ICON"] {
            icons[hide] = nil
        }
        harnessIcons = icons
    }

    func menuBarText(_ s: Summary, includeRate: Bool = true) -> String {
        let shown = includeCache ? s.counts.total : s.counts.input + s.counts.output
        let value = burnRate ?? (Self.forceBurn ? 29_500 : 0)
        let wantsRate = includeRate && isBurning && (rateDisplayMode == "always" || Self.forceBurn || value > 0)
        let rate = wantsRate ? "\(Fmt.compactTokens(value))/s · " : ""
        switch menuBarStyle {
        case "tokens": return rate + Fmt.tokens(shown)
        case "cost": return rate + Fmt.cost(s.cost)
        case "icon": return ""
        default: return rate + "\(Fmt.tokens(shown)) · \(Fmt.cost(s.cost))"
        }
    }

    func setRange(_ r: RangeKind) {
        guard r != range else { return }
        range = r
    }

    // MARK: - 已读水位 / 速率 / 悬浮坞与语言

    func markRead(name: String, completedAt: Date) {
        let key = "readUpTo-\(name)"
        let value = completedAt.timeIntervalSince1970
        if abs(UserDefaults.standard.double(forKey: key) - value) > 1 {
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    func markAllRead() {
        let now = Date()
        for (name, _) in sourceStates {
            markRead(name: name, completedAt: now)
        }
        pollActivity()
    }

    func isRead(name: String, completedAt: Date) -> Bool {
        let stored = UserDefaults.standard.double(forKey: "readUpTo-\(name)")
        return stored > 0 && completedAt.timeIntervalSince1970 <= stored + 1
    }

    func updateRate(todayTotal: Int64, at now: Date) {
        let rate = rateSampler.push(total: todayTotal, at: now)
        let displayed = rate == 0 && !isBurning ? nil : rate
        if burnRate != displayed { burnRate = displayed }
        if ProcessInfo.processInfo.environment["TOKENMETER_DEBUG"] != nil {
            FileHandle.standardError.write(Data("DBG rate=\(burnRate ?? -1) samples=\(rateSampler.sampleCount) total=\(todayTotal) burning=\(isBurning)\n".utf8))
        }
    }

    func clearRate() {
        rateSampler.reset()
        if burnRate != nil { burnRate = nil }
    }

    func resetDockPosition() {
        dockController.resetPosition(mode: sideDock == "left" ? "left" : "right")
    }

    func hideDockSource(_ name: String) {
        hiddenDockSources.insert(name)
    }

    // MARK: - 悬浮坞工具排序

    /// 上移 / 下移一格（delta = -1 / +1）：与相邻的可见项交换，跳过隐藏项。
    func moveDockSource(_ name: String, by delta: Int) {
        guard let next = DockSourceOrder.moving(orderedDockSourceNames, name: name, by: delta,
                                                isHidden: { hiddenDockSources.contains($0) }) else { return }
        if next != dockSourceOrder { dockSourceOrder = next }
    }

    /// 该工具在可见序列里还能否上移 / 下移（右键菜单禁用态）
    func canMoveDockSource(_ name: String, by delta: Int) -> Bool {
        DockSourceOrder.moving(orderedDockSourceNames, name: name, by: delta,
                               isHidden: { hiddenDockSources.contains($0) }) != nil
    }

    /// 设置页拖动排序：把 name 放到 target 所在位置（向下拖落在 target 之后，向上拖落在之前）。
    func moveDockSource(_ name: String, to target: String) {
        guard let next = DockSourceOrder.moving(orderedDockSourceNames, name: name, to: target),
              next != orderedDockSourceNames else { return }
        dockSourceOrder = next
    }

    /// 清掉自定义排序，回到默认扫描顺序
    func resetDockSourceOrder() {
        dockSourceOrder = []
    }

    func languageChanged() {
        Fmt.english = L10n.isEnglish
        objectWillChange.send()
        refresh()
    }

    func noteRunEnd() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastRunEndAt")
    }

    // MARK: - 闲置常驻内存治理 & 会话索引按需恢复

    func cancelIdleSessionTrim() {
        idleTrimWorkItem?.cancel()
        idleTrimWorkItem = nil
    }

    func scheduleIdleSessionTrimIfNeeded() {
        guard startServices, !panelOpen, !detailSheetOpen, !lastSessions.isEmpty else { return }
        cancelIdleSessionTrim()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.panelOpen, !self.detailSheetOpen else { return }
                self.lastSessions = SessionIndex()
                self.filteredCache = nil
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        idleTrimWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: work)
    }

    func loadSessionsIfNeeded() async -> SessionIndex {
        if !lastSessions.isEmpty { return lastSessions }
        let built = await Task.detached(priority: .userInitiated) {
            SessionIndex(existingEntriesIn: ScanCache.load())
        }.value
        if lastSessions.isEmpty { lastSessions = built }
        return lastSessions
    }
}
#endif
