#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TokenMeterCore

/// 独立设置窗口内容（从状态栏面板拆出）
struct SettingsView: View {
    /// 左侧目录中的设置模块。
    private enum SettingsSection: String, CaseIterable, Identifiable {
        case appearance, dock, budget, quotaAdvisor, ai, subscription, projectRules, pricing, dataHealth, about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .appearance: return "外观"
            case .dock: return "侧边悬浮坞"
            case .budget: return "预算提醒"
            case .quotaAdvisor: return "额度利用助手"
            case .ai: return "AI 复盘与问数"
            case .subscription: return "订阅与回本"
            case .projectRules: return "项目归类规则"
            case .pricing: return "模型价格"
            case .dataHealth: return "数据与体检"
            case .about: return "关于"
            }
        }

        var icon: String {
            switch self {
            case .appearance: return "paintpalette"
            case .dock: return "sidebar.right"
            case .budget: return "banknote"
            case .quotaAdvisor: return "speedometer"
            case .ai: return "sparkles"
            case .subscription: return "creditcard"
            case .projectRules: return "folder"
            case .pricing: return "tag"
            case .dataHealth: return "externaldrive"
            case .about: return "info.circle"
            }
        }
    }

    @State private var section: SettingsSection = .appearance
    @State private var hoveredSection: SettingsSection?
    @State private var strayCopies: [String] = AppModel.findInstalledCopies()
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dockCaptureAllowed = CGPreflightScreenCaptureAccess()
    /// 设置页拖动排序：正在拖的工具名 & 当前悬停的目标工具名
    @State private var draggingDockSource: String?
    @State private var dockDropTarget: String?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ZStack(alignment: .topLeading) {
                ForEach(SettingsSection.allCases) { item in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 16) {
                            sectionContent(item)
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .opacity(section == item ? 1 : 0)
                    .allowsHitTesting(section == item)
                    .accessibilityHidden(section != item)
                    .zIndex(section == item ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 700, height: 590)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            dockCaptureAllowed = CGPreflightScreenCaptureAccess()
        }
    }

    // MARK: - 左侧目录

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsSection.allCases) { item in
                sidebarButton(item)
            }
            Spacer(minLength: 0)
            Text("TokenMeter v\(UpdateKit.currentVersion())")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(width: 170, alignment: .leading)
        .background(Color.primary.opacity(0.035))
    }

    private func sidebarButton(_ item: SettingsSection) -> some View {
        let selected = section == item
        let hovered = hoveredSection == item
        return Button {
            section = item
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(L10n.t(item.title))
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? model.theme.primary : Color.primary.opacity(0.82))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(selected ? model.theme.primary.opacity(0.15)
                      : (hovered ? Color.primary.opacity(0.06) : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredSection = item
            } else if hoveredSection == item {
                hoveredSection = nil
            }
        }
    }

    @ViewBuilder
    private func sectionContent(_ item: SettingsSection) -> some View {
        switch item {
        case .appearance:
            appearanceCard
        case .dock:
            dockCard
            dockSourcesCard
        case .budget:
            budgetCard
        case .quotaAdvisor:
            quotaAdvisorCard
        case .ai:
            aiAnalysisCard
        case .subscription:
            subscriptionCard
            subscriptionPlansCard
        case .projectRules:
            projectRulesCard
        case .pricing:
            pricingCard
        case .dataHealth:
            sourcesCard
            healthCard
        case .about:
            aboutCard
        }
    }

    // MARK: - 外观

    private var appearanceCard: some View {
        card(L10n.t("外观")) {
            row(L10n.t("主题色")) {
                HStack(spacing: 8) {
                    ForEach(AppTheme.all) { t in
                        Button { model.themeID = t.id } label: {
                            Circle()
                                .fill(t.primary)
                                .frame(width: 16, height: 16)
                                .overlay(
                                    Circle().strokeBorder(model.themeID == t.id ? Color.primary.opacity(0.75) : .clear,
                                                          lineWidth: 2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(t.name)
                    }
                    Spacer()
                }
            }
            row(L10n.t("语言")) {
                Picker(L10n.t("语言"), selection: Binding(
                    get: { L10n.mode },
                    set: { v in
                        UserDefaults.standard.set(v, forKey: "appLanguage")
                        model.languageChanged()
                    }
                )) {
                    Text(L10n.t("跟随系统语言")).tag("auto")
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
            }
            row(L10n.t("菜单栏显示")) {
                Picker(L10n.t("菜单栏显示"), selection: Binding(get: { model.menuBarStyle }, set: { model.menuBarStyle = $0 })) {
                    Text(L10n.t("用量 + 费用")).tag("both")
                    Text(L10n.t("仅用量")).tag("tokens")
                    Text(L10n.t("仅费用")).tag("cost")
                    Text(L10n.t("仅图标")).tag("icon")
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
            }
            row(L10n.t("消耗速度")) {
                ratePicker
            }
            row(L10n.t("面板外观")) {
                Picker(L10n.t("面板外观"), selection: Binding(get: { model.panelAppearance }, set: { model.panelAppearance = $0 })) {
                    Text(L10n.t("跟随系统")).tag("auto")
                    Text(L10n.t("深色")).tag("dark")
                    Text(L10n.t("浅色")).tag("light")
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
            }
            HStack(spacing: 9) {
                Text(L10n.t("玻璃不透明度")).font(.caption).foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .leading).lineLimit(1).minimumScaleFactor(0.75)
                Slider(value: $model.glassOpacity, in: 0...1)
                    .controlSize(.small)
                    .tint(model.theme.primary)
                    .accessibilityLabel(Text(L10n.t("玻璃不透明度")))
                Text("\(glassOpacityPercent)%")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            Toggle(L10n.t("登录时自动启动"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
        }
    }

    private var glassOpacityPercent: Int {
        let opacity = model.glassOpacity
        if opacity <= 0 { return 0 }
        if opacity >= 1 { return 100 }
        return min(99, max(1, Int((opacity * 100).rounded())))
    }

    private var ratePicker: some View {
        Picker(L10n.t("消耗速度"), selection: $model.rateDisplayMode) {
            Text(L10n.t("自动")).tag("auto")
            Text(L10n.t("总是显示")).tag("always")
            Text(L10n.t("不显示")).tag("never")
        }
        .pickerStyle(.segmented).controlSize(.small).labelsHidden()
        .help(L10n.t("自动：菜单栏拥挤时只显示用量，腾出宽度"))
    }

    /// 左侧标签 + 右侧控件，一行一个；英文文案不会和其他控件挤在一行
    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 9) {
            Text(label).font(.caption).foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.7)
            content()
        }
    }



    // MARK: - 预算

    private var dockCard: some View {
        card(L10n.t("侧边悬浮坞")) {
            row(L10n.t("位置")) {
                Picker(L10n.t("位置"), selection: Binding(get: { model.sideDock }, set: { model.sideDock = $0 })) {
                    Text(L10n.t("关闭")).tag("off")
                    Text(L10n.t("左侧")).tag("left")
                    Text(L10n.t("右侧")).tag("right")
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
                Spacer()
            }
            row(L10n.t("材质")) {
                Picker(L10n.t("材质"), selection: dockMaterial) {
                    Text(L10n.t("黑色")).tag("ink")
                    Text(L10n.t("液态玻璃")).tag("glass")
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
                Spacer()
            }
            Text(L10n.t("开启后可从屏幕边缘拖出，松手自动吸附；双击回到默认位置，单击展开面板。"))
                .font(.caption2).foregroundStyle(.tertiary)
            if model.dockStyle == "glass" && !dockCaptureAllowed {
                Divider()
                Button(L10n.t("允许背景折射与自动字色…")) {
                    model.enableDockGlassEffects()
                    dockCaptureAllowed = CGPreflightScreenCaptureAccess()
                }
                .font(.caption).controlSize(.small)
                Text(L10n.t("需要屏幕录制权限。坞后方的小块画面仅在本机内存中处理。"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var dockMaterial: Binding<String> {
        Binding(get: { model.dockStyle == "glass" ? "glass" : "ink" }, set: { model.dockStyle = $0 })
    }

    private var budgetCard: some View {
        let todayCost = model.summariesByRange[.today].map { model.effectiveCost(for: $0) }
        let monthCost = model.summariesByRange[.thisMonth].map { model.effectiveCost(for: $0) }
        return card(L10n.t("预算提醒")) {
            budgetRow(label: L10n.t("每日"), emptyPrefix: L10n.t("今日"),
                      value: Binding(get: { model.dailyBudget }, set: { model.dailyBudget = $0 }),
                      cost: todayCost)
            budgetRow(label: L10n.t("每月"), emptyPrefix: L10n.t("本月"),
                      value: Binding(get: { model.monthlyBudget }, set: { model.monthlyBudget = $0 }),
                      cost: monthCost)
            Text(model.notificationNotice ?? L10n.t("达到 80% 和 100% 时发送系统通知；填 0 表示不提醒。"))
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func budgetRow(label: String, emptyPrefix: String, value: Binding<Double>, cost: Double?) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).frame(width: 46, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.7)
            TextField("0", value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .font(.caption)
            Text("USD").font(.caption2).foregroundStyle(.secondary)
            Spacer()
            if let cost, value.wrappedValue > 0 {
                let over = cost >= value.wrappedValue
                Text("\(Fmt.cost(cost)) / \(Fmt.cost(value.wrappedValue))")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(over ? Color.red : Color.secondary)
                ProgressView(value: min(1, cost / value.wrappedValue))
                    .progressViewStyle(.linear)
                    .frame(width: 90)
                    .tint(over ? Color.red : model.theme.primary)
            } else {
                Text(emptyPrefix + " \(Fmt.cost(cost ?? 0))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - 额度利用助手

    private var quotaAdvisorCard: some View {
        let risks = QuotaAdvisor.unusedRisks(for: model.quota.providers, now: Date())
        return card(L10n.t("额度利用助手")) {
            Toggle(L10n.t("额度到期系统通知"), isOn: $model.quotaAdvisorAlerts)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
            Text(L10n.t("窗口最后 20% 时间内还剩 40% 以上额度时提醒；面板与悬浮坞始终显示额度节奏。首次触发时会请求通知权限。"))
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if risks.isEmpty {
                Text(L10n.t("当前没有即将过期的额度"))
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                ForEach(risks.prefix(2)) { advice in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "hourglass").font(.system(size: 9, weight: .semibold))
                        Text(QuotaText.expiryNotice(advice))
                            .font(.caption2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Color.orange)
                }
            }
            if let notice = model.notificationNotice {
                Text(notice).font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - AI 复盘与问数

    private var aiAnalysisCard: some View {
        let available = AppModel.aiAvailableProviders()
        return card(L10n.t("AI 复盘与问数")) {
            row(L10n.t("AI 分析工具")) {
                Picker(L10n.t("AI 分析工具"), selection: $model.aiProviderPreference) {
                    Text(L10n.t("自动（推荐）")).tag("auto")
                    ForEach(AIProvider.allCases, id: \.rawValue) { provider in
                        Text(provider.displayName).tag(provider.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .labelsHidden()
                Spacer()
            }
            Text(available.isEmpty
                 ? L10n.t("未检测到可用的本机 AI CLI（需要 codex、claude 或 opencode）")
                 : L10n.t("已检测到：") + available.map(\.displayName).joined(separator: "、"))
                .font(.caption2)
                .foregroundStyle(available.isEmpty ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(L10n.t("分析时包含会话短标题（前 30 字）"), isOn: $model.aiIncludeSessionTitles)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
            Text(L10n.t("只在点击面板的 ✨ AI 复盘/问数时调用所选 CLI；只发送汇总数字、额度提示和最多 12 条短标题，不发送完整对话，也不保存分析结果。"))
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 订阅制工具

    private var availableToolsForSubscription: [String] {
        var names = Set<String>()
        if let allTools = model.summariesByRange[.all]?.tools {
            for t in allTools { names.insert(t.tool) }
        }
        for (name, _) in model.sourceStates { names.insert(name) }
        names.formUnion(model.subscriptionTools)
        return names.sorted()
    }

    private var subscriptionCard: some View {
        let tools = availableToolsForSubscription
        let subscriptionReport = model.subscriptionSummary()
        return card(L10n.t("订阅制工具")) {
            Text(L10n.t("只用于单工具包月（如 ChatGPT 里的 Codex、Claude 里的 Claude Code）。标记后填写月费，并选择每月重置的日与时刻（默认每月 1 日 00:00，遇短月取月末）；每月固定重复，按各自扣费周期评估回本倍率；跨多个工具的套餐请用下方「跨工具订阅套餐」。"))
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if !tools.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 6) {
                    ForEach(tools, id: \.self) { name in
                        subscriptionChip(name)
                    }
                }
            }
            let selected = tools.filter { model.isSubscription($0) }
            if !selected.isEmpty {
                Divider()
                ForEach(selected, id: \.self) { name in
                    subscriptionToolRow(name, usage: subscriptionReport?.tools.first { $0.tool == name })
                }
            }
            Toggle(L10n.t("预算告警排除订阅（工具与套餐）"), isOn: $model.excludeSubscriptionFromBudget)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
        }
    }

    private func subscriptionToolRow(_ name: String, usage: SubscriptionToolUsage?) -> some View {
        let fee = model.subscriptionFee(for: name)
        let anchor = model.subscriptionResetAnchor(for: name)
        let cycle = usage?.cycle ?? SubscriptionAccounting.currentCycle(anchor: anchor)
        let cycleVal = usage?.equivalentCost ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(name).font(.caption).frame(width: 88, alignment: .leading).lineLimit(1)
                TextField("0", value: Binding(
                    get: { model.subscriptionFee(for: name) },
                    set: { model.setSubscriptionFee($0, for: name) }
                ), format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 68)
                .font(.caption)
                Text(L10n.t("USD/月")).font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if fee > 0 {
                    let ratio = cycleVal / fee
                    Text(L10n.t("本周期等效") + " \(Fmt.cost(cycleVal)) (\(String(format: "%.1f×", ratio)))")
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(ratio >= 1 ? Color.green : Color.secondary)
                } else {
                    Text(L10n.t("本周期等效") + " \(Fmt.cost(cycleVal))")
                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 6) {
                Text(L10n.t("重置时间"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 88, alignment: .leading)
                SubscriptionResetAnchorEditor(anchor: Binding(
                    get: { model.subscriptionResetAnchor(for: name) },
                    set: { model.setSubscriptionResetAnchor($0, for: name) }
                ))
                Spacer(minLength: 0)
            }
            Text(L10n.t("当前周期") + " " + cycle.rangeLabel)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 88)
                .help(SubscriptionResetUI.resetLabel(cycle))
            Text(L10n.t("下次重置") + " " + SubscriptionResetUI.nextResetText(for: anchor) + " · " + L10n.t("距下次重置") + " " + SubscriptionResetUI.countdown(until: cycle.endAt))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 88)
        }
        .padding(.vertical, 2)
    }

    private var subscriptionPlansCard: some View {
        card(L10n.t("跨工具订阅套餐")) {
            SubscriptionPlansEditorView()
        }
    }

    private func subscriptionChip(_ name: String) -> some View {
        let on = model.isSubscription(name)
        return Button {
            model.toggleSubscription(name)
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(on ? model.theme.primary : Color.secondary.opacity(0.35))
                    .frame(width: 5, height: 5)
                Text(name).font(.caption2).lineLimit(1)
                    .foregroundStyle(on ? Color.primary.opacity(0.9) : Color.secondary.opacity(0.65))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(on ? model.theme.primary.opacity(0.14) : Color.primary.opacity(0.04))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 坞内展示源

    private var dockSourcesCard: some View {
        card(L10n.t("悬浮坞显示的工具")) {
            Toggle(L10n.t("显示工具状态"), isOn: Binding(get: { model.dockShowHarness }, set: { model.dockShowHarness = $0 }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
            if model.dockShowHarness {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.t("拖动排序，点名称隐藏（灰色为当前不显示）；坞内长按图标也可拖动排序。"))
                        .font(.caption2).foregroundStyle(.tertiary)
                    Spacer(minLength: 4)
                    if !model.dockSourceOrder.isEmpty {
                        Button(L10n.t("恢复默认顺序")) { model.resetDockSourceOrder() }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(model.theme.primary)
                            .help(L10n.t("恢复默认顺序"))
                    }
                }
                // 顺序与坞内一致：拖动任意一项经过另一项时实时换位
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 6) {
                    ForEach(model.orderedDockSourceNames, id: \.self) { name in
                        sourceChip(name)
                    }
                }
            }
        }
    }

    private func sourceChip(_ name: String) -> some View {
        let hidden = model.hiddenDockSources.contains(name)
        let isDropTarget = draggingDockSource != nil && draggingDockSource != name && dockDropTarget == name
        // 不用 Button：macOS 上 Button 会吞掉拖动（onDrag 不触发），
        // 改成普通视图 + onTapGesture（点按隐藏/显示）+ onDrag/onDrop（拖动排序）。
        return HStack(spacing: 4) {
            Circle()
                .fill(hidden ? Color.secondary.opacity(0.35) : model.theme.primary)
                .frame(width: 5, height: 5)
            Text(name).font(.caption2).lineLimit(1)
                .foregroundStyle(hidden ? Color.secondary.opacity(0.6) : Color.primary.opacity(0.85))
            Spacer(minLength: 0)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary.opacity(0.75))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isDropTarget ? model.theme.primary.opacity(0.26)
                      : (hidden ? Color.primary.opacity(0.04) : model.theme.primary.opacity(0.12)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(model.theme.primary.opacity(isDropTarget ? 0.7 : 0), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .help(L10n.t(hidden ? "点击显示" : "点击隐藏"))
        .onTapGesture {
            if hidden { model.hiddenDockSources.remove(name) }
            else { model.hiddenDockSources.insert(name) }
        }
        .onDrag {
            draggingDockSource = name
            return NSItemProvider(object: name as NSString)
        }
        .onDrop(of: [UTType.plainText], delegate: DockSourceDropDelegate(
            target: name, model: model, dragging: $draggingDockSource, dropTarget: $dockDropTarget))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(name))
        .accessibilityAction {
            if hidden { model.hiddenDockSources.remove(name) }
            else { model.hiddenDockSources.insert(name) }
        }
        .accessibilityAction(named: Text(L10n.t("上移"))) { model.moveDockSource(name, by: -1) }
        .accessibilityAction(named: Text(L10n.t("下移"))) { model.moveDockSource(name, by: 1) }
    }

    // MARK: - 价格

    private var projectRulesCard: some View {
        card(L10n.t("项目归类规则")) {
            ProjectRulesEditorView()
        }
    }

    private var pricingCard: some View {
        card(L10n.t("模型价格")) {
            PriceEditorView()
        }
    }

    // MARK: - 数据来源健康度

    /// 每行：数据源名、今日用量、扫描文件数、最后写入时间、备注
    private var sourceRows: [(name: String, tokens: Int64, files: Int?, last: Date?, note: String?)] {
        let today = model.summariesByRange[.today]
        let statuses = today?.sourceStatuses ?? []
        let toolTokens: [String: Int64] = Dictionary(
            (today?.tools ?? []).map { ($0.tool, model.includeCache ? $0.counts.total : $0.counts.input + $0.counts.output) },
            uniquingKeysWith: +)
        let lastActive = model.sourceLastActive
        var rows: [(String, Int64, Int?, Date?, String?)] = []
        for st in statuses where st.enabled {
            rows.append((st.name,
                         toolTokens[st.name] ?? 0,
                         st.files,
                         lastActive[st.name],
                         st.note))
        }
        return rows.sorted { $0.1 > $1.1 }
    }

    private var sourcesCard: some View {
        card(L10n.t("数据来源")) {
            let rows = sourceRows
            if rows.isEmpty {
                Text(L10n.t("还没有扫描结果")).font(.caption2).foregroundStyle(.secondary)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(r.name).font(.caption2.weight(.medium))
                                .frame(width: 92, alignment: .leading)
                            Text(r.tokens > 0 ? Fmt.tokens(r.tokens) : "—")
                                .font(.caption2).monospacedDigit()
                                .frame(width: 70, alignment: .trailing)
                            Text(r.files.map { "\($0)" + L10n.t(" 文件") } ?? "")
                                .font(.caption2).foregroundStyle(.tertiary)
                                .frame(width: 62, alignment: .trailing)
                            Spacer()
                            Text(r.last.map { Self.lastSeenFormatter.string(from: $0) } ?? L10n.t("无记录"))
                                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if let note = r.note, !note.isEmpty {
                            Text(note).font(.caption2).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text(L10n.t("用量为当前口径（") + L10n.t(model.includeCache ? "含缓存" : "不含缓存") + L10n.t("）今日合计；时间是该工具日志最后写入时间"))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static let lastSeenFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    // MARK: - 数据体检 + 状态判定说明

    private var healthCard: some View {
        card(L10n.t("数据体检")) {
            let issues = model.dataIssues
            let hasAlert = issues.contains { $0.level != .info }
            HStack(spacing: 6) {
                Image(systemName: issues.isEmpty ? "checkmark.seal.fill"
                                                 : (hasAlert ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                    .foregroundStyle(issues.isEmpty ? Color.green : (hasAlert ? Color.orange : Color.accentColor))
                Text(issues.isEmpty ? L10n.t("未发现异常") : "\(issues.count)" + L10n.t(" 项需要留意"))
                    .font(.caption.weight(.medium))
                Spacer()
            }
            if !issues.isEmpty {
                ForEach(Array(issues.enumerated()), id: \.offset) { _, i in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("[\(i.level.rawValue)] \(i.title)").font(.caption2.weight(.medium))
                        Text(i.detail).font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
            Text(L10n.t("各工具状态是怎么判断的")).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            ForEach(["Codex", "DSH", "WorkBuddy"], id: \.self) { name in
                HStack(spacing: 6) {
                    Text(name).font(.caption2).frame(width: 76, alignment: .leading)
                    Text(ActivityDetector.stateBasis(for: name)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(L10n.t("其余工具：依据日志写入时间推断（这些工具没有提供真实状态）"))
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 关于

    private var aboutCard: some View {
        card(L10n.t("关于")) {
            HStack(spacing: 8) {
                Text("TokenMeter v\(UpdateKit.currentVersion())").font(.caption)
                Spacer()
                Button(L10n.t("检查更新")) { model.checkForUpdates(force: true) }
                    .font(.caption)
                if let notice = model.updateNotice {
                    Text(notice)
                        .font(.caption2)
                        .foregroundStyle(notice.contains("失败") ? Color.red : Color.secondary)
                }
                Button(L10n.t("打开数据目录")) {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: ScanCache.cacheDir.path)
                }
                .font(.caption)
            }
            Text(L10n.t("所有数据均来自本机日志，不会上传到任何服务器。"))
                .font(.caption2).foregroundStyle(.tertiary)
            Divider()
            // 清理历史更新留下的多余副本：旧实现把备份写在临时目录按时间戳累加，
            // 会被 Launchpad 当成多个 TokenMeter.app。
            HStack(spacing: 8) {
                Button(L10n.t("清理多余副本")) {
                    let n = AppModel.cleanupStrayCopies()
                    model.settingsMessage = n > 0
                        ? L10n.t("已清理") + " \(n) " + L10n.t("个残留副本")
                        : L10n.t("没有发现多余副本")
                    strayCopies = AppModel.findInstalledCopies()
                }
                .font(.caption)
                if let msg = model.settingsMessage {
                    Text(msg).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if !strayCopies.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("检测到这些位置有 TokenMeter.app："))
                        .font(.caption2).foregroundStyle(.secondary)
                    ForEach(strayCopies, id: \.self) { p in
                        Text(p).font(.caption2).foregroundStyle(.tertiary).textSelection(.enabled)
                    }
                    Text(L10n.t("只保留「应用程序」文件夹里的那一份即可。"))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: - 卡片容器

    @ViewBuilder
    private func card<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

/// 设置页「悬浮坞显示的工具」拖动排序：拖到另一项上时实时换位（松手即生效）。
private struct DockSourceDropDelegate: DropDelegate {
    let target: String
    let model: AppModel
    @Binding var dragging: String?
    @Binding var dropTarget: String?

    func validateDrop(info: DropInfo) -> Bool {
        guard let from = dragging else { return false }
        return from != target
    }
    func dropEntered(info: DropInfo) {
        guard let from = dragging, from != target else { return }
        dropTarget = target
        model.moveDockSource(from, to: target)
    }
    func dropExited(info: DropInfo) {
        if dropTarget == target { dropTarget = nil }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        dropTarget = nil
        return true
    }
}

/// 独立设置窗口
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func close() { window?.close() }

    func show(model: AppModel) {
        if window == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 590),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false)
            win.title = L10n.t("TokenMeter 设置")
            win.contentView = NSHostingView(rootView: SettingsView().environmentObject(model))
            win.isReleasedWhenClosed = false
            win.center()
            window = win
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif
