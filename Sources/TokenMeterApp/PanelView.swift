#if os(macOS)
import SwiftUI
import TokenMeterCore

extension Notification.Name {
    /// 自测用：让面板自动打开小票预览
    static let tokenMeterOpenReceipt = Notification.Name("TokenMeterOpenReceipt")
}

struct PanelView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var actions: AppActions
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var hoveredDay: String?
    /// 小票预览弹窗
    @State var receiptOpen = false
    @State private var receiptSnapshot: ReportSnapshot?
    @State private var detailRequest: DetailRequest?
    @State private var quotaSelection = PanelQuotaSelection.load()
    @State private var showingMoreQuotas = false
    @State private var showingAIReview = false

    private func openDetail(_ tab: DetailTab) {
        guard let snapshot = ReportSnapshot(model: model, range: model.range, tool: filterTool, project: filterProject) else { return }
        detailRequest = DetailRequest(tab: tab, snapshot: snapshot, sessions: model.lastSessions, byCost: sortByCost)
    }

    private func openReceipt() {
        receiptSnapshot = ReportSnapshot(model: model, range: model.range, tool: filterTool, project: filterProject)
        receiptOpen = receiptSnapshot != nil
    }
    /// 每日用量图的堆叠维度：tool / model
    // 注意：以下用 @State 而不是 @AppStorage。@AppStorage 的写入不进入 withAnimation
    // 事务，切换会变成瞬切。持久化在 setter 里单独做。
    @State var trendStackMode: String =
        UserDefaults.standard.string(forKey: "trendStackMode") ?? "model"
    /// 每日用量的展示形式：趋势柱状 / 日历热力图
    @State var trendViewMode: String =
        UserDefaults.standard.string(forKey: "trendViewMode") ?? "bars"
    /// 各分区是否收起（逗号分隔的 key 列表）
    @State var collapsedSections: String =
        UserDefaults.standard.string(forKey: "collapsedSections") ?? ""
    /// 排行榜排序口径：tokens / cost
    @State var rankSortBy: String =
        UserDefaults.standard.string(forKey: "rankSortBy") ?? "tokens"
    /// 全局筛选：仅看某工具或某项目
    @State var filterTool: String?
    @State var filterProject: String?
    /// 鼠标悬停的分区（用来显示可点击的选中态）
    @State var hoveredSection: String?
    /// 日历里点选的那一天（看当天明细）
    @State var selectedDay: String?
    /// 展开查看模型构成的项目（点一下展开/收起）
    @State var expandedProject: String?
    /// 展开查看模型构成的工具
    @State var expandedTool: String?
    /// 折叠/切换动画时长（可用 TOKENMETER_ANIM_DURATION 放大，便于逐帧验证）
    var animDuration: Double {
        ProcessInfo.processInfo.environment["TOKENMETER_ANIM_DURATION"].flatMap(Double.init) ?? 0.22
    }

    var collapsedKeys: Set<String> {
        Set(collapsedSections.split(separator: ",").map(String.init))
    }
    func isCollapsed(_ key: String) -> Bool { collapsedKeys.contains(key) }
    func toggleSection(_ key: String) {
        var keys = collapsedKeys
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        let next = keys.sorted().joined(separator: ",")
        withAnimation(.easeInOut(duration: animDuration)) { collapsedSections = next }
        UserDefaults.standard.set(next, forKey: "collapsedSections")
    }

    /// 可折叠标题：箭头 + 文字
    func collapsibleTitle(_ title: String, key: String, fill: Bool = true,
                          selfHighlight: Bool = true) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 8)
                .rotationEffect(.degrees(isCollapsed(key) ? -90 : 0))
            Text(title).font(.headline).padding(.top, 2).fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
        .padding(.vertical, 3)
        .padding(.horizontal, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(selfHighlight ? Color.primary.opacity(hoveredSection == key ? 0.13 : 0) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredSection = key } else if hoveredSection == key { hoveredSection = nil }
        }
        .onTapGesture { toggleSection(key) }
        .animation(.easeOut(duration: 0.12), value: hoveredSection)
        .help(L10n.t(isCollapsed(key) ? "展开" : "收起"))
    }

    /// 图表行的点击层：铺在整行背景上，空白处点一下就能折叠
    func rowTapLayer(_ key: String) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(hoveredSection == key ? 0.09 : 0))
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hoveredSection = key } else if hoveredSection == key { hoveredSection = nil }
            }
            .onTapGesture { toggleSection(key) }
    }
    @State var hoveredHour: Int?
    @State var hoveredRow: String?

    @Environment(\.colorScheme) var colorScheme

    var palette: [Color] { model.theme.palette }

    var body: some View {
        let activeSummary = model.filteredSummary(tool: filterTool, project: filterProject)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                header
                if model.updateVisible, let v = model.latestVersion {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("新版本 v") + v + L10n.t("可用")).font(.caption)
                            switch model.updatePhase {
                            case .downloading:
                                HStack(spacing: 4) {
                                    ProgressView().controlSize(.mini)
                                    Text(L10n.t("正在下载更新…")).font(.caption2).foregroundStyle(.secondary)
                                }
                            case .verifying:
                                Text(L10n.t("正在校验 sha256…")).font(.caption2).foregroundStyle(.secondary)
                            case .installing:
                                Text(L10n.t("正在替换应用…")).font(.caption2).foregroundStyle(.secondary)
                            case .restarting:
                                Text(L10n.t("即将重启…")).font(.caption2).foregroundStyle(.secondary)
                            case .failed(let m):
                                Text(m).font(.caption2).foregroundStyle(.red)
                            case .idle:
                                EmptyView()
                            }
                        }
                        Spacer()
                        if model.canAutoUpdate {
                            Button(model.updateButtonTitle) { model.startUpdate() }
                                .buttonStyle(.borderless).font(.caption)
                                .disabled(model.updatePhase.busy)
                        } else {
                            // 说明为什么不能一键更新，而不是静默只留「下载页」
                            Text(model.autoUpdateUnavailableReason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Button(L10n.t("下载页")) {
                            if let u = model.releaseURL { NSWorkspace.shared.open(u) }
                        }
                        .buttonStyle(.borderless).font(.caption)
                        Button(action: { model.dismissUpdate() }) {
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                }
                if let s = activeSummary {
                    Group {
                        if filterTool != nil || filterProject != nil {
                            filterBanner
                        }
                        summaryCards(s)
                        deltaNotes(s)
                        SubscriptionSummaryView()
                        quotaSection()
                        LiveCommandCenterView()
                        toolsSection(s)
                        modelsSection(s)
                        projectsSection(s)
                        trendSection(s)
                        hoursSection(s)
                        habitSection(s)
                        footnotes(s)
                    }
                    .transition(.opacity)
                } else {
                    skeletonView
                }
                footer
            }
            .frame(width: 390, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(ScrollOffsetSaver())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: activeSummary == nil)
        }
        .frame(width: 430, height: 560)
        .onExitCommand { actions.closePanel() }
        .onReceive(NotificationCenter.default.publisher(for: .tokenMeterOpenReceipt)) { _ in
            openReceipt()
        }
    }

    private var filterBanner: some View {
        let label: String = {
            var parts: [String] = []
            if let t = filterTool { parts.append(t) }
            if let p = filterProject { parts.append(p == "-" ? L10n.t("非项目会话") : p) }
            return parts.joined(separator: " · ")
        }()
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.caption)
                .foregroundStyle(model.theme.primary)
            Text(L10n.t("已筛选：") + label)
                .font(.caption)
                .lineLimit(1)
                .help(label)
            Spacer()
            Button(L10n.t("清除")) {
                withAnimation(.easeInOut(duration: animDuration)) {
                    filterTool = nil
                    filterProject = nil
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(model.theme.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(model.theme.primary.opacity(0.12)))
    }

    /// 剩余时间估算：按已用时间 / 已完成文件数推算
    private var scanETA: String? {
        guard let start = model.scanStartedAt,
              model.scanDone > 50, model.scanTotal > model.scanDone else { return nil }
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed > 3 else { return nil }
        let remaining = elapsed / Double(model.scanDone) * Double(model.scanTotal - model.scanDone)
        if remaining < 5 { return nil }
        if remaining < 60 { return "\(Int(remaining.rounded())) 秒" }
        return "\(Int((remaining / 60).rounded())) 分钟"
    }

    /// 扫描中的骨架屏
    private var skeletonView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.scanLabel.isEmpty
                         ? "正在统计历史用量…"
                         : "正在统计历史用量 · \(model.scanLabel)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if model.scanTotal > 0 {
                        if let eta = scanETA {
                            Text(L10n.t("剩约") + " " + eta).font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                        }
                        Text("\(model.scanDone) / \(model.scanTotal)")
                            .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                    } else if let t = model.scanStartedAt {
                        Text("\(Int(Date().timeIntervalSince(t)))" + L10n.t("秒前"))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                ProgressView(value: model.scanFraction)
                    .progressViewStyle(.linear)
                    .tint(model.theme.primary)
                Text(L10n.t("首次运行或日志有大量变动时需要几分钟；已完成的文件会被缓存，之后是秒级增量。"))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.06))
                .frame(height: 92)
            ForEach(0..<3, id: \.self) { i in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 60 + CGFloat(i * 12), height: 9)
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.primary.opacity(0.05))
                            .frame(height: 12)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(model.scanStartedAt == nil ? 0.5 : 1)
        .allowsHitTesting(false)
    }

    // MARK: - 区块

    private var header: some View {
        HStack(spacing: 8) {
            Text("TokenMeter").font(.title3.bold())
            if model.isBurning {
                HStack(spacing: 3) {
                    FlameIcon(ticker: model.flame, sheet: model.flameSheet(for: 12), size: 12)
                    Text(L10n.t("燃烧中") + " " + model.burningSources.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
            }
            Spacer()
            if model.scanning {
                HStack(spacing: 3) {
                    ProgressView().controlSize(.small)
                    if model.scanFraction > 0.02 {
                        Text("\(Int(model.scanFraction * 100))%")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            if model.updateVisible, let v = model.latestVersion {
                Button(action: {
                    if model.canAutoUpdate {
                        model.startUpdate()
                    } else if let u = model.releaseURL {
                        NSWorkspace.shared.open(u)
                    }
                }) {
                    Image(systemName: "arrow.down.circle.badge.exclamationmark")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.borderless)
                .help(L10n.t("新版本 v") + v + L10n.t("可用，点击一键更新"))
            }
            Button {
                showingAIReview.toggle()
            } label: {
                Image(systemName: "sparkles")
                    .font(.callout)
                    .foregroundStyle(model.theme.primary)
            }
            .buttonStyle(.borderless)
            .help(L10n.t("AI 复盘与问数"))
            .popover(isPresented: $showingAIReview) {
                AIReviewView(tool: filterTool, project: filterProject)
                    .environmentObject(model)
            }
            Text("v\(UpdateKit.currentVersion())")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .help(model.updateNotice ?? "")
            Button(action: { model.checkForUpdates(force: true) }) {
                if model.updateChecking {
                    HStack(spacing: 3) {
                        ProgressView().controlSize(.mini).frame(width: 10, height: 10)
                        Text(L10n.t("检查中…")).font(.caption2)
                    }
                } else {
                    Text(L10n.t("检查更新")).font(.caption2)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(model.updateChecking)
            .help(L10n.t("立即检查是否有新版本"))
            if let notice = model.updateNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(notice.contains("失败") ? Color.red : Color.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            Button(action: { confirmQuit() }) {
                Text(L10n.t("退出")).font(.caption2)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(L10n.t("退出 TokenMeter"))
        }
    }

    private func confirmQuit() {
        let alert = NSAlert()
        alert.messageText = L10n.t("退出 TokenMeter？")
        alert.informativeText = L10n.t("退出后菜单栏的用量显示与燃烧状态会停止更新；重新打开 App 即可恢复。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("退出"))
        alert.addButton(withTitle: L10n.t("取消"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSApplication.shared.terminate(nil)
        }
    }

    private func summaryCards(_ s: Summary) -> some View {
        let breakdown = model.costBreakdown(for: s)
        let costSub: String = {
            if breakdown.subscription > 0 {
                return L10n.t("按量") + " \(Fmt.cost(breakdown.payg))\n" + L10n.t("订阅") + " \(Fmt.cost(breakdown.subscription))"
            }
            return L10n.t("缓存读") + " \(Fmt.tokens(s.counts.cacheRead))\n" + L10n.t("缓存写") + " \(Fmt.tokens(s.counts.cacheWrite))"
        }()
        return VStack(alignment: .leading, spacing: 8) {
            SlidingTabs(
                options: RangeKind.allCases.map { (option: $0, label: $0.tabLabel) },
                selection: Binding(get: { model.range }, set: { model.setRange($0) })
            )

            HStack(spacing: 8) {
                SlidingTabs(
                    options: [(option: true, label: L10n.t("含缓存")), (option: false, label: L10n.t("不含缓存"))],
                    selection: Binding(get: { model.includeCache }, set: { model.includeCache = $0 })
                )
                SlidingTabs(
                    options: [(option: "tokens", label: L10n.t("按用量")), (option: "cost", label: L10n.t("按费用"))],
                    selection: Binding(
                        get: { rankSortBy },
                        set: { v in
                            withAnimation(.easeInOut(duration: animDuration)) { rankSortBy = v }
                            UserDefaults.standard.set(v, forKey: "rankSortBy")
                        }
                    )
                )
                .frame(width: 126)
            }

            HStack(spacing: 0) {
                card(.sessions, title: L10n.t(model.includeCache ? "用量（含缓存）" : "用量（不含缓存）"),
                     value: Fmt.tokens(disp(s.counts)), unit: "tokens",
                     sub: L10n.t("输入") + " \(Fmt.tokens(s.counts.input))\n" + L10n.t("输出") + " \(Fmt.tokens(s.counts.output))")
                Divider()
                card(.changes, title: L10n.t("预估费用"), value: Fmt.cost(s.cost), unit: "", sub: costSub)
                Divider()
                card(.cache, title: L10n.t("缓存命中率"), value: Fmt.percent(s.cacheHitRate), unit: "",
                     sub: "\(s.requests) " + L10n.t("次调用"))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(model.theme.cardTint))
            .popover(item: $detailRequest) { request in
                UsageDetailView(request: request).environmentObject(model)
            }
            .onChange(of: detailRequest == nil) { _, closed in
                model.detailSheetOpen = !closed
                if closed { model.scheduleIdleSessionTrimIfNeeded() }
            }
            .animation(.easeInOut(duration: 0.3), value: s.counts.total)
        }
    }

    private func card(_ tab: DetailTab, title: String, value: String, unit: String, sub: String) -> some View {
        SummaryCard(title: title, value: value, unit: unit, sub: sub)
            .onTapGesture { openDetail(tab) }
            .help((L10n.isEnglish ? "View " : "查看") + tab.title)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text(tab.title))
            .accessibilityAction { openDetail(tab) }
            .contextMenu {
                ForEach(DetailTab.allCases, id: \.self) { item in
                    Button(item.title) { openDetail(item) }.disabled(!model.canReport(tool: filterTool))
                }
            }
    }

    @ViewBuilder
    func rowBackground(_ key: String) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.primary.opacity(hoveredRow == key ? 0.05 : 0))
            .padding(.horizontal, -6)
            .padding(.vertical, -2)
    }

    private var sortByCost: Bool { rankSortBy == "cost" }

    private func metricShare(counts: TokenCounts, cost: Double, totalTokens: Int64, totalCost: Double) -> Double {
        if sortByCost {
            return totalCost > 0 ? cost / totalCost : 0
        }
        return dispShare(counts, total: totalTokens)
    }

    // MARK: 订阅额度

    private func quotaSection() -> some View {
        let rows = quotaSelection.rows(in: model.quota.providers)
        let collapsed = isCollapsed("quota")
        let risks = QuotaAdvisor.unusedRisks(for: rows.inline + rows.more, now: Date())
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                collapsibleTitle(L10n.t("订阅额度"), key: "quota", fill: false)
                    .help(L10n.t("用本机已登录的订阅账号向官方接口查询剩余额度；只显示结果，不保存登录凭据。"))
                if model.quota.refreshing {
                    ProgressView().controlSize(.mini).scaleEffect(0.65).frame(width: 12, height: 12)
                }
                Spacer(minLength: 0)
                if !collapsed {
                    if !rows.more.isEmpty {
                        moreQuotas(rows.more)
                        Divider().frame(height: 12)
                    } else if rows.inline.isEmpty {
                        let empty = quotaSelection == .manual([]) ? "已全部隐藏"
                            : (model.quota.refreshing ? "读取中…" : "暂无额度")
                        Text(L10n.t(empty)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                PanelQuotaPicker(selection: Binding(
                    get: { quotaSelection },
                    set: { next in
                        quotaSelection = next
                        next.save()
                    }
                ))
            }
            if !collapsed && !rows.inline.isEmpty {
                ViewThatFits(in: .horizontal) {
                    quotaRow(rows.inline, fitNames: true)
                    quotaRow(rows.inline, fitNames: true, compact: true)
                    quotaRow(rows.inline, fitNames: false, compact: true)
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.055)))
            }
            if !collapsed && !risks.isEmpty {
                quotaAdvisorStrip(risks)
            }
        }
    }

    /// 额度助手：仅在临近重置且余额较多时出现在订阅额度下方，提醒尽快使用避免作废。
    private func quotaAdvisorStrip(_ risks: [QuotaAdvice]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(risks.prefix(2)) { advice in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 9, weight: .semibold))
                    Text(QuotaText.expiryNotice(advice))
                        .font(.caption2.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .help(QuotaText.advisorHelp(advice))
                .accessibilityElement(children: .combine)
            }
            if risks.count > 2 {
                Text(L10n.isEnglish ? "+\(risks.count - 2) more" : "另有 \(risks.count - 2) 个窗口即将重置")
                    .font(.caption2).foregroundStyle(.orange.opacity(0.85))
            }
        }
        .foregroundStyle(Color.orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.10)))
        .accessibilityElement(children: .contain)
    }

    private func quotaRow(_ providers: [ProviderQuota], fitNames: Bool, compact: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(providers) { provider in
                if provider.id != providers.first?.id {
                    Divider().frame(height: 14)
                }
                PanelQuotaButton(provider: provider, tint: model.theme.primary, fitNames: fitNames, compact: compact) {
                    quotaCard(provider)
                }
            }
        }
    }

    private func moreQuotas(_ providers: [ProviderQuota]) -> some View {
        Button {
            showingMoreQuotas.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(L10n.t("更多") + " +\(providers.count)")
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }
            .font(.caption.weight(.medium))
            .frame(minHeight: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .help(L10n.t("查看其余订阅的额度和重置时间"))
        .popover(isPresented: $showingMoreQuotas) {
            PanelQuotaList {
                VStack(spacing: 0) {
                    ForEach(providers) { provider in
                        if provider.id != providers.first?.id { Divider() }
                        quotaCard(provider)
                    }
                }
            }
            .frame(width: 384)
            .onExitCommand { showingMoreQuotas = false }
        }
    }

    private func quotaIcon(_ id: String) -> String {
        switch id {
        case SubscriptionQuota.codexProviderID: return "chevron.left.forwardslash.chevron.right"
        case SubscriptionQuota.openCodeGoProviderID: return "terminal"
        case SubscriptionQuota.claudeProviderID: return "sun.max"
        case SubscriptionQuota.copilotProviderID: return "chevron.left.slash.chevron.right"
        default: return "sparkle"
        }
    }

    /// 非项目会话的按工具拆分明细（拆成独立函数，避免 ViewBuilder 内类型推断过载）
    private func toolBreakdownText(_ counts: [String: Int64]) -> String {
        let parts: [(key: String, value: Int64)] = counts.sorted { a, b in
            a.value == b.value ? a.key < b.key : a.value > b.value
        }
        let items: [String] = parts.map { $0.key + " " + Fmt.tokens($0.value) }
        return items.joined(separator: " · ")
    }

    private func quotaCard(_ p: ProviderQuota) -> some View {
        let advices = QuotaAdvisor.advice(for: p, now: Date())
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: quotaIcon(p.providerID))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(model.theme.primary)
                Text(p.displayName).font(.callout.weight(.semibold))
                if let plan = p.plan {
                    Text(plan).font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(model.theme.primary.opacity(0.16)))
                        .foregroundStyle(model.theme.primary)
                }
                Spacer()
                Text(QuotaText.updatedText(p.updatedAt))
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
            if p.status == .ok, !p.groups.isEmpty {
                ForEach(Array(QuotaText.orderedGroups(p).enumerated()), id: \.offset) { i, g in
                    if let heading = QuotaText.heading(g, provider: p, position: i) {
                        Text(heading).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.top, 1)
                            .help(g.note ?? "")
                    }
                    ForEach(g.windows) { w in
                        quotaWindowRow(w, advice: advices.first { $0.groupID == g.id && $0.window.id == w.id })
                    }
                }
            } else {
                Text(p.status == .ok ? L10n.t("订阅接口没有返回额度窗口")
                                     : L10n.t(p.message ?? "暂时无法读取额度"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = p.warning {
                Text(L10n.t("刷新失败，显示上次结果：") + L10n.t(warning))
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func quotaWindowRow(_ w: QuotaWindow, advice: QuotaAdvice?) -> some View {
        let remaining = w.remainingPercent
        let frac = max(0, min(1, (remaining ?? 0) / 100))
        let low = remaining.map { $0 <= 10 } ?? false
        let warn = remaining.map { $0 <= 30 } ?? false
        let tint: Color = remaining == nil ? .secondary : (low ? .red : (warn ? .orange : model.theme.primary))
        let reset = QuotaText.resetLine(w.resetAt, remaining: remaining)
        let helpText = [QuotaText.help(window: w, resetLine: reset),
                        advice.map { QuotaText.advisorHelp($0) }].compactMap { $0 }.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(QuotaText.windowTitle(w)).font(.caption).foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .leading).lineLimit(1)
                if remaining != nil {
                    bar(share: frac, color: tint)
                } else {
                    Spacer(minLength: 0)
                }
                Text(QuotaText.remainingText(remaining))
                    .font(.caption.weight(.medium)).monospacedDigit()
                    .foregroundStyle(low ? Color.red : (remaining == nil ? Color.secondary : Color.primary))
                    .frame(width: 72, alignment: .trailing).lineLimit(1)
            }
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 8))
                Text(reset).font(.caption2).foregroundStyle(warn ? Color.orange : Color.secondary.opacity(0.85))
                    .monospacedDigit().lineLimit(1)
            }
            .padding(.leading, 80)
            if let advice, let line = QuotaText.advisorLine(advice) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: advice.unusedRisk ? "hourglass"
                          : (advice.pace == .tight ? "exclamationmark.triangle" : "speedometer"))
                        .font(.system(size: 8, weight: .semibold))
                    Text(line)
                        .font(.caption2).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 80)
                .foregroundStyle(advice.unusedRisk || advice.pace == .tight ? Color.orange : Color.secondary)
            }
        }
        .help(helpText)
        .accessibilityElement(children: .combine)
    }

    private func toolsSection(_ s: Summary) -> some View {
        let totalDisp = s.tools.reduce(Int64(0)) { $0 + disp($1.counts) }
        let totalCost = s.tools.reduce(0.0) { $0 + $1.cost }
        let list = sortByCost
            ? s.tools.sorted { ($0.cost, disp($0.counts)) > ($1.cost, disp($1.counts)) }
            : s.tools.sorted { disp($0.counts) > disp($1.counts) }
        let monthTools = model.summariesByRange[.thisMonth]?.tools ?? []
        let subscriptionReport = model.subscriptionSummary()
        return VStack(alignment: .leading, spacing: 8) {
            collapsibleTitle(L10n.t("按工具"), key: "tools")
            if !isCollapsed("tools") {
                if list.isEmpty { emptyNote }
                ForEach(Array(list.enumerated()), id: \.element.tool) { idx, t in
                    let isSub = model.isSubscription(t.tool)
                    let planCovered = subscriptionReport?.planCoveredCost(forTool: t.tool) ?? 0
                    let planNames = subscriptionReport?.planNames(coveringTool: t.tool) ?? []
                    let share = metricShare(counts: t.counts, cost: t.cost, totalTokens: totalDisp, totalCost: totalCost)
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Text(t.tool).font(.callout).lineLimit(1).help(t.tool)
                            if planCovered > 0 || isSub {
                                Text(L10n.t(planCovered > 0 ? "套餐" : "订阅"))
                                    .font(.system(size: 8, weight: .medium))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(model.theme.primary.opacity(0.18)))
                                    .foregroundStyle(model.theme.primary)
                                    .help(planCovered > 0 ? planNames.joined(separator: " / ") : L10n.t("订阅"))
                            }
                        }
                        .frame(width: 96, alignment: .leading)
                        bar(share: share, color: palette[idx % palette.count])
                        Text(Fmt.tokens(disp(t.counts))).font(.callout).monospacedDigit()
                            .rolling(Fmt.tokens(disp(t.counts)))
                            .frame(width: 60, alignment: .trailing)
                        Text(Fmt.percent(share)).font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(width: 44, alignment: .trailing)
                        Text(Fmt.cost(t.cost)).font(.callout).monospacedDigit().frame(width: 54, alignment: .trailing)
                    }
                    .background(rowBackground("tool-\(t.tool)"))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: animDuration)) {
                            expandedTool = (expandedTool == t.tool) ? nil : t.tool
                        }
                    }
                    .onHover { hoveredRow = $0 ? "tool-\(t.tool)" : nil }
                    if expandedTool == t.tool {
                        let tm = s.toolModels?.first(where: { $0.tool == t.tool })
                        let fee = isSub ? model.subscriptionFee(for: t.tool) : 0
                        let subscriptionUsage = subscriptionReport?.tools.first(where: { $0.tool == t.tool })
                        let monthVal = subscriptionUsage?.equivalentCost
                            ?? (monthTools.first(where: { $0.tool == t.tool })?.cost ?? t.cost)
                        let roiText: String? = (isSub && fee > 0)
                            ? (L10n.t("回本") + " \(String(format: "%.1f×", monthVal / fee))")
                            : nil
                        let planCoveredText = planCovered > 0
                            ? planCoverageText(planNames: planNames, cost: planCovered, isSub: isSub)
                            : nil
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                if let roiText {
                                    Text(roiText)
                                        .font(.caption2)
                                        .foregroundStyle(monthVal >= fee ? Color.green : Color.secondary)
                                }
                                Spacer()
                                Button(filterTool == t.tool ? L10n.t("清除") : L10n.t("仅看此工具")) {
                                    withAnimation(.easeInOut(duration: animDuration)) {
                                        filterTool = (filterTool == t.tool) ? nil : t.tool
                                    }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption2)
                                .foregroundStyle(model.theme.primary)
                            }
                            if let planCoveredText {
                                Text(planCoveredText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let tm, !tm.parts.isEmpty {
                                modelBreakdown(tm.parts, total: disp(t.counts), totalCost: t.cost)
                            }
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                        .transition(.opacity)
                    }
                }
            }
        }
    }

    private func planCoverageText(planNames: [String], cost: Double, isSub: Bool) -> String {
        var text = L10n.t("套餐") + " " + planNames.joined(separator: "、")
        text += " · " + L10n.t("等效") + " " + Fmt.cost(cost)
        if isSub { text += " · " + L10n.t("已从单工具回本中扣除") }
        return text
    }

    private func modelsSection(_ s: Summary) -> some View {
        let totalDisp = s.models.reduce(Int64(0)) { $0 + disp($1.counts) }
        let totalCost = s.models.reduce(0.0) { $0 + $1.cost }
        let sorted = sortByCost
            ? s.models.sorted { ($0.cost, disp($0.counts)) > ($1.cost, disp($1.counts)) }
            : s.models.sorted { disp($0.counts) > disp($1.counts) }
        return VStack(alignment: .leading, spacing: 8) {
            collapsibleTitle(L10n.t("按模型"), key: "models")
            if !isCollapsed("models") {
                if sorted.isEmpty { emptyNote }
                let modelColors = seriesColors(sorted.map(\.model), globalOrder: s.models.map(\.model))
                ForEach(Array(sorted.prefix(10).enumerated()), id: \.element.model) { _, m in
                    let share = metricShare(counts: m.counts, cost: m.cost, totalTokens: totalDisp, totalCost: totalCost)
                    let priceHint = model.lastPricing.price(for: m.model).map {
                        (L10n.isEnglish ? "Matched rule · " : "命中价格规则 · ") + $0.pattern
                    } ?? (L10n.isEnglish ? "No matching price" : "未命中价格规则")
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(m.model).font(.callout).lineLimit(1).truncationMode(.middle)
                                .help(m.model + "\n" + priceHint)
                            Spacer()
                            Text(Fmt.tokens(disp(m.counts))).font(.callout).monospacedDigit()
                                .rolling(Fmt.tokens(disp(m.counts)))
                            Text(Fmt.percent(share)).font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(width: 46, alignment: .trailing)
                            Text(Fmt.cost(m.cost)).font(.callout).monospacedDigit().frame(width: 58, alignment: .trailing)
                        }
                        bar(share: share, color: modelColors[m.model] ?? palette[0])
                            .frame(height: 3)
                        Text(m.tools.joined(separator: " · ")).font(.caption2).foregroundStyle(.tertiary)
                    }
                    .background(rowBackground("model-\(m.model)"))
                    .onHover { hoveredRow = $0 ? "model-\(m.model)" : nil }
                }
            }
        }
    }

    private func projectsSection(_ s: Summary) -> some View {
        let totalDisp = s.projects.reduce(Int64(0)) { $0 + disp($1.counts) }
        let totalCost = s.projects.reduce(0.0) { $0 + $1.cost }
        // 真实项目：不把 "-" 混进项目榜
        let realProjects = s.projects.filter { $0.project != "-" }
        let sorted = sortByCost
            ? realProjects.sorted { ($0.cost, disp($0.counts)) > ($1.cost, disp($1.counts)) }
            : realProjects.sorted { disp($0.counts) > disp($1.counts) }
        let list = Array(sorted.prefix(8))
        let inferred = Set(s.inferredProjects ?? [])
        // 非项目会话：按原因拆分（临时目录 / 家目录 / 工具任务目录 / 未知项目）；
        // 旧缓存没有 nonProject 时，把 "-" 汇总退回为「未知项目」一行。
        let reasons: [NonProjectStat] = {
            if let np = s.nonProject, !np.isEmpty {
                return np.sorted {
                    sortByCost ? ($0.cost, disp($0.counts)) > ($1.cost, disp($1.counts))
                               : disp($0.counts) > disp($1.counts)
                }
            }
            guard let row = s.projects.first(where: { $0.project == "-" }) else { return [] }
            return [NonProjectStat(reason: .unknown, counts: row.counts, cost: row.cost,
                                   share: row.share, toolCounts: [:])]
        }()
        return VStack(alignment: .leading, spacing: 8) {
            collapsibleTitle(L10n.t("按项目"), key: "projects")
            if !isCollapsed("projects") {
                if list.isEmpty && reasons.isEmpty { emptyNote }
                let projColors = seriesColors(list.map(\.project), globalOrder: list.map(\.project))
                ForEach(Array(list.enumerated()), id: \.element.project) { _, p in
                    let share = metricShare(counts: p.counts, cost: p.cost, totalTokens: totalDisp, totalCost: totalCost)
                    let isInferred = inferred.contains(p.project)
                    let isRule = (s.ruleProjects ?? []).contains(p.project)
                    let projectHint: String = {
                        var parts: [String] = [p.project]
                        if isInferred { parts.append("≈ " + L10n.t("项目名由会话内工具调用推断得出，不是日志里的启动目录")) }
                        if isRule { parts.append(L10n.t("含按路径规则归类的会话")) }
                        return parts.joined(separator: "\n")
                    }()
                    HStack(spacing: 10) {
                        HStack(spacing: 3) {
                            Text((isInferred ? "≈ " : "") + p.project).font(.callout)
                                .lineLimit(1).truncationMode(.middle)
                            if isRule {
                                Text(L10n.t("规则")).font(.system(size: 8, weight: .medium))
                                    .padding(.horizontal, 3).padding(.vertical, 1)
                                    .background(Capsule().fill(model.theme.primary.opacity(0.16)))
                                    .foregroundStyle(model.theme.primary)
                                    .fixedSize()
                                    .help(L10n.t("含按路径规则归类的会话"))
                            }
                        }.frame(width: 110, alignment: .leading)
                        bar(share: share, color: projColors[p.project] ?? palette[0])
                        Text(Fmt.tokens(disp(p.counts))).font(.callout).monospacedDigit()
                            .rolling(Fmt.tokens(disp(p.counts))).frame(width: 62, alignment: .trailing)
                        Text(Fmt.percent(share)).font(.caption)
                            .foregroundStyle(.secondary).monospacedDigit().frame(width: 46, alignment: .trailing)
                        Text(Fmt.cost(p.cost)).font(.callout).monospacedDigit().frame(width: 58, alignment: .trailing)
                    }
                    .background(rowBackground("proj-\(p.project)"))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: animDuration)) {
                            expandedProject = (expandedProject == p.project) ? nil : p.project
                        }
                    }
                    .onHover { hoveredRow = $0 ? "proj-\(p.project)" : nil }
                    .help(projectHint)
                    if expandedProject == p.project {
                        let pm = s.projectModels?.first(where: { $0.project == p.project })
                        VStack(alignment: .leading, spacing: 5) {
                            if isInferred {
                                Text(L10n.t("推断归属：项目名来自该会话工具调用的实际工作目录，不是日志里的启动目录"))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if isRule {
                                Text(L10n.t("含按路径规则归类的会话：project-rules.json 的路径前缀规则命中的用量记到本项目"))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            HStack {
                                Spacer()
                                Button(filterProject == p.project ? L10n.t("清除") : L10n.t("仅看此项目")) {
                                    withAnimation(.easeInOut(duration: animDuration)) {
                                        filterProject = (filterProject == p.project) ? nil : p.project
                                    }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption2)
                                .foregroundStyle(model.theme.primary)
                            }
                            if let pm, !pm.parts.isEmpty {
                                modelBreakdown(pm.parts, total: disp(p.counts), totalCost: p.cost)
                            }
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                        .transition(.opacity)
                    }
                }
                // 非项目会话（原「未归属」）：按原因拆分，放在真实项目下方
                if !reasons.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "tray").font(.system(size: 10, weight: .semibold))
                            Text(L10n.t("非项目会话")).font(.caption.weight(.semibold))
                            Spacer()
                            Text(Fmt.tokens(reasons.reduce(Int64(0)) { $0 + disp($1.counts) }))
                                .font(.caption).monospacedDigit()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                        .help(L10n.t("不在任何项目目录里启动的会话：按原因分为临时目录、家目录、工具/任务目录和未知项目"))
                        ForEach(Array(reasons.enumerated()), id: \.element.reason) { i, np in
                            let share = metricShare(counts: np.counts, cost: np.cost,
                                                    totalTokens: totalDisp, totalCost: totalCost)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 10) {
                                    Text(UnassignedReasonLabel.title(np.reason)).font(.callout)
                                        .frame(width: 110, alignment: .leading)
                                        .lineLimit(1).truncationMode(.middle)
                                    bar(share: share, color: palette[(i + 1) % palette.count].opacity(0.75))
                                    Text(Fmt.tokens(disp(np.counts))).font(.callout).monospacedDigit()
                                        .rolling(Fmt.tokens(disp(np.counts))).frame(width: 62, alignment: .trailing)
                                    Text(Fmt.percent(share)).font(.caption)
                                        .foregroundStyle(.secondary).monospacedDigit().frame(width: 46, alignment: .trailing)
                                    Text(Fmt.cost(np.cost)).font(.callout).monospacedDigit().frame(width: 58, alignment: .trailing)
                                }
                                .help(UnassignedReasonLabel.help(np.reason))
                                if !np.toolCounts.isEmpty {
                                    Text(toolBreakdownText(np.toolCounts))
                                        .font(.caption2).foregroundStyle(.tertiary)
                                        .lineLimit(2)
                                        .padding(.leading, 120)
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    /// 通用的「构成明细」：模型色点 + 名称 + 用量 + 占比 + 费用（工具与项目共用）
    @ViewBuilder
    private func modelBreakdown(_ parts: [StackPart], total: Int64, totalCost: Double) -> some View {
        let sorted = sortByCost
            ? parts.sorted { ($0.cost, disp($0.counts)) > ($1.cost, disp($1.counts)) }
            : parts.sorted { disp($0.counts) > disp($1.counts) }
        let denomTokens = max(1, total)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(sorted.prefix(5).enumerated()), id: \.offset) { i, part in
                let share = sortByCost
                    ? (totalCost > 0 ? part.cost / totalCost : 0)
                    : Double(disp(part.counts)) / Double(denomTokens)
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(palette[i % palette.count])
                        .frame(width: 8, height: 8)
                    Text(part.name).font(.caption2).lineLimit(1).help(part.name)
                    Spacer(minLength: 6)
                    Text(Fmt.tokens(disp(part.counts))).font(.caption2).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(Fmt.percent(share))
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, alignment: .trailing)
                    Text(Fmt.cost(part.cost))
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder private func changeLabel(_ name: String, current: Double, previous: Double) -> some View {
        if previous > 0 {
            let change = (current - previous) / previous
            Text(name + " \(change >= 0 ? "+" : "−")\(Fmt.percent(abs(change)))")
                .font(.caption.weight(.medium))
                .foregroundStyle(change == 0 ? Color.secondary : (change > 0 ? Color.orange : Color.green))
        } else if current > 0 {
            Text(name + (L10n.isEnglish ? " New" : " 新增"))
                .font(.caption.weight(.medium)).foregroundStyle(Color.orange)
        }
    }

    private func deltaNotes(_ s: Summary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let prev = s.previousCounts {
                let current = s.comparableCounts ?? s.counts
                let curCost = s.comparableCost ?? s.cost
                if disp(prev) > 0 || disp(current) > 0 || (s.previousCost ?? 0) > 0 || curCost > 0 {
                    HStack(spacing: 6) {
                        changeLabel(L10n.t("用量"), current: Double(disp(current)), previous: Double(disp(prev)))
                        if s.comparisonMissingPrices == true {
                            Text(L10n.isEnglish ? "Missing prices" : "费用缺价").font(.caption2).foregroundStyle(.secondary)
                        } else if let pc = s.previousCost {
                            changeLabel(L10n.t("费用"), current: curCost, previous: pc)
                        }
                        Text(L10n.t("对比") + (s.previousLabel ?? L10n.t("上一周期")))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else if s.range == .today, let label = s.previousLabel {
                Text(label).font(.caption2).foregroundStyle(.secondary)
            }
            if let fc = s.forecastCost, fc > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "chart.line.uptrend.xyaxis").font(.caption2)
                    Text(L10n.t("按当前速度预计本月") + " " + Fmt.cost(fc)).font(.caption)
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private func footnotes(_ s: Summary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !s.unpricedModels.isEmpty {
                Text("未定价模型（费用记 0）：\(s.unpricedModels.joined(separator: ", "))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !model.hasCompleteSnapshot && model.scanning {
                Text(L10n.isEnglish ? "Loading history…" : "正在补齐历史…").font(.caption2).foregroundStyle(.secondary)
            } else if !model.canReport(tool: filterTool), model.summary?.sourceStatuses.contains(where: \.hasReadFailure) == true {
                Text(L10n.isEnglish ? "Partial data · retry" : "数据不完整，请刷新").font(.caption2).foregroundStyle(.orange)
            } else if let t = model.lastScan {
                Text(L10n.t("上次统计") + " " + timeFormatter.string(from: t)).font(.caption2).foregroundStyle(.secondary)
            }
            if let m = model.settingsMessage {
                Text(m).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.t("刷新")) {
                model.refresh()
                model.quota.refreshNow()
            }
                .buttonStyle(.borderless)
                .keyboardShortcut("r", modifiers: .command)
            Button(L10n.t("导出")) {
                CSVExport.present(model: model, range: model.range, tool: filterTool, project: filterProject)
            }
                .disabled(!model.canReport(tool: filterTool))
                .buttonStyle(.borderless)
                .help(L10n.t("把当前范围的明细导出成 CSV"))
            Button(L10n.t("小票")) { openReceipt() }
                .buttonStyle(.borderless)
                .help(L10n.t("把当前范围生成一张小票图片"))
                .disabled(!model.canReport(tool: filterTool))
                .popover(isPresented: $receiptOpen, arrowEdge: .top) {
                    if let receiptSnapshot {
                        ReceiptPreview(snapshot: receiptSnapshot).environmentObject(model)
                    }
                }
                .onChange(of: receiptOpen) { _, open in if !open { receiptSnapshot = nil } }
            Button(L10n.t("设置")) { actions.openSettings() }
                .buttonStyle(.borderless)
        }
        .padding(.top, 4)
    }

    // MARK: - 小组件

    /// 当前口径下的展示总量
    func disp(_ c: TokenCounts) -> Int64 {
        model.includeCache ? c.total : c.input + c.output
    }

    func dispShare(_ c: TokenCounts, total: Int64) -> Double {
        total > 0 ? Double(disp(c)) / Double(total) : 0
    }

    static func hourKey(_ hour: Int) -> String { String(format: "%02d", hour) }

    var emptyNote: some View {
        Text(L10n.t("该范围内暂无数据")).font(.caption).foregroundStyle(.secondary)
    }

    func bar(share: Double, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(color).frame(width: max(2, geo.size.width * share))
            }
        }
        .frame(height: 6)
    }

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// 悬停状态留在单个指标内，避免移入移出时重新计算面板汇总。
private struct SummaryCard: View {
    let title: String
    let value: String
    let unit: String
    let sub: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.caption)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(isHovered ? 1 : 0.75))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title3.bold()).monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .allowsTightening(true)
                    .rolling(value)
                    .layoutPriority(1)
                if !unit.isEmpty {
                    Text(unit).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(0)
                }
            }
            Text(sub).font(.caption2)
                .foregroundStyle(colorScheme == .light ? Color.secondary : Color.secondary.opacity(0.92))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .clipped()
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.10 : 0.07) : 0))
                .padding(.horizontal, 1)
                .padding(.vertical, -4)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                isHovered = inside
            }
        }
    }
}
#endif
