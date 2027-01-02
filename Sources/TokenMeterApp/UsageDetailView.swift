#if os(macOS)
import SwiftUI
import TokenMeterCore

enum DetailTab: CaseIterable {
    case sessions, changes, cache, alerts

    var title: String {
        let en = L10n.isEnglish
        switch self {
        case .sessions: return en ? "Sessions" : "会话排行"
        case .changes: return en ? "Changes" : "费用变化"
        case .cache: return en ? "Savings" : "缓存节省"
        case .alerts: return en ? "Alerts" : "异常提醒"
        }
    }
}

struct DetailRequest: Identifiable {
    let id = UUID()
    let tab: DetailTab
    let snapshot: ReportSnapshot
    let sessions: SessionIndex
    let byCost: Bool
}

/// 点击原有数字卡片时才查询明细。整个弹窗使用打开时的同一快照。
struct UsageDetailView: View {
    enum Grouping: CaseIterable {
        case project, tool, model, combination
        var label: String {
            switch self {
            case .project: return L10n.t("按项目")
            case .tool: return L10n.t("按工具")
            case .model: return L10n.t("按模型")
            case .combination: return L10n.isEnglish ? "Together" : "组合"
            }
        }
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: DetailRequest
    @State private var tab: DetailTab
    @State private var grouping: Grouping = .project
    @State private var insights: UsageInsights?
    @State private var ranked: (ranking: SessionRanking, paths: SessionIndex.LocalPaths)?
    @State private var sessionIndex: SessionIndex
    @State private var snippets: [String: String] = [:]
    @State private var copiedSessionID: String?
    @State private var byCost: Bool
    @State private var limitText = ""
    @State private var costLimitText = ""

    init(request: DetailRequest) {
        self.request = request
        _tab = State(initialValue: request.tab)
        _byCost = State(initialValue: request.byCost)
        _sessionIndex = State(initialValue: request.sessions)
    }

    private var en: Bool { L10n.isEnglish }
    private var snapshot: ReportSnapshot { request.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tab == .alerts ? (en ? "All tools · Including cache" : "全部工具 · 含缓存")
                     : "\(snapshot.range.label) · \(snapshot.label)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(en ? "Close" : "关闭")
            }
            Picker("", selection: $tab) {
                ForEach(DetailTab.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch tab {
                    case .changes:
                        if let insights { changes(insights) } else { ProgressView() }
                    case .cache:
                        if let insights { savings(insights) } else { ProgressView() }
                    case .sessions: sessions
                    case .alerts: alerts
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(width: 388, height: 418)
        .task(id: tab == .changes || tab == .cache) {
            guard insights == nil, tab == .changes || tab == .cache else { return }
            let data = snapshot
            let result = await Task.detached(priority: .userInitiated) {
                UsageInsights(buckets: data.buckets, pricing: data.pricing, range: data.range,
                              scope: data.scope, now: data.asOf, limit: 30)
            }.value
            if !Task.isCancelled { insights = result }
        }
        .task(id: tab == .sessions ? byCost : nil) {
            guard tab == .sessions, ranked?.ranking.byCost != byCost else { return }
            let idx: SessionIndex
            if sessionIndex.isEmpty {
                let loaded = await model.loadSessionsIfNeeded()
                guard !Task.isCancelled else { return }
                sessionIndex = loaded
                idx = loaded
            } else {
                idx = sessionIndex
            }
            let data = snapshot, sort = byCost
            let result = await Task.detached(priority: .userInitiated) {
                let ranking = SessionRanking(index: idx, buckets: data.buckets, pricing: data.pricing, range: data.range,
                                             scope: data.scope, now: data.asOf, byCost: sort, limit: 30)
                return (ranking: ranking, paths: idx.localPaths(for: ranking.sessions))
            }.value
            if !Task.isCancelled {
                ranked = result
                loadSnippets(for: result.ranking.sessions, paths: result.paths)
            }
        }
        .onAppear {
            limitText = model.burstLimit == 0 ? "" : String(model.burstLimit)
            costLimitText = model.burstCostLimit == 0 ? "" : String(format: "%g", model.burstCostLimit)
        }
    }

    private func money(_ value: Double, signed: Bool = false) -> String {
        let sign = value < 0 ? "−" : (signed && value > 0 ? "+" : "")
        let amount = abs(value)
        if amount > 0 && amount < 0.000001 { return sign + "<$0.000001" }
        return sign + (amount > 0 && amount < 0.01 ? String(format: "$%.6f", amount) : Fmt.cost(amount))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func amountRow(_ name: String, _ amount: Double, emphasize: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).lineLimit(2).truncationMode(.middle).help(name)
            Spacer(minLength: 8)
            Text(money(amount, signed: true)).monospacedDigit().fixedSize()
        }
        .font(emphasize ? .headline : .callout)
    }

    @ViewBuilder private func changes(_ data: UsageInsights) -> some View {
        if let comparison = data.comparison {
            let a = comparison.previous, b = comparison.current
            amountRow(en ? "Estimated change" : "预估费用变化", comparison.delta, emphasize: true)
            let from = data.previousStart ?? "", to = data.previousEnd ?? ""
            let previous = from == to ? from : "\(from) – \(to)"
            note("\(previous) · \(money(a.cost)) → \(money(b.cost))")
            if let h = data.completedHours {
                note(en ? "Both days use completed hours only, 00:00–\(h):00." : "今天与昨天只比较已结束的小时，00:00 至 \(h):00。")
            }
            if !data.unpricedModels.isEmpty {
                note((en ? "Missing prices · " : "未定价，未计入金额 · ") + data.unpricedModels.joined(separator: "、"))
            }
            Picker("", selection: $grouping) {
                ForEach(Grouping.allCases, id: \.self) { Text($0.label).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
            let rows = rowsForGroup(data)
            if rows.isEmpty { note(en ? "No priced changes" : "已定价部分没有变化") }
            else { note(en ? "Largest changes first. Expand for token counts." : "按增减额绝对值排序，展开查看用量变化。") }
            ForEach(rows, id: \.name) { row in
                DisclosureGroup {
                    let before = row.previous.counts, after = row.current.counts
                    VStack(alignment: .leading, spacing: 3) {
                        note("\(money(row.previous.cost)) → \(money(row.current.cost))")
                        countsRow(L10n.t("输入"), before.input, after.input)
                        countsRow(L10n.t("输出"), before.output, after.output)
                        countsRow(L10n.t("缓存读"), before.cacheRead, after.cacheRead)
                        countsRow(L10n.t("缓存写"), before.cacheWrite, after.cacheWrite)
                    }
                } label: {
                    let name = row.name == "-" ? L10n.t("未归属") : row.name
                    amountRow(name + (row.isNew ? (en ? " · New" : " · 新增") : ""), row.delta)
                }
                Divider()
            }
        } else {
            note(data.completedHours == 0 ? (en ? "No full hour yet" : "暂无完整小时")
                 : (en ? "Select a shorter range to compare periods." : "全部历史没有上一周期，选择其他时间范围可比较费用。"))
        }
    }

    private func rowsForGroup(_ data: UsageInsights) -> [CostChange] {
        switch grouping {
        case .project: return data.projects
        case .tool: return data.tools
        case .model: return data.models
        case .combination: return data.combinations
        }
    }

    private func countsRow(_ label: String, _ before: Int64, _ after: Int64) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(before) → \(after)").monospacedDigit()
        }.font(.caption)
    }

    @ViewBuilder private func savings(_ data: UsageInsights) -> some View {
        let impact = data.cache
        amountRow(en ? "Net savings" : "预计净节省", impact.netSaving, emphasize: true)
        amountRow(en ? "Cache reads" : "缓存读取", impact.readSaving)
        amountRow(en ? "Cache writes" : "缓存写入", impact.writeSaving)
        note(en ? "Compared with billing cached tokens at the regular input rate. Negative means additional cost. Time and long-context rates are included."
             : "假设缓存读写都按普通输入计费，与当前估算相减。已考虑峰谷时段和长上下文，负数表示额外费用。")
        if impact.unpricedTokens > 0 {
            note("\(Fmt.tokens(impact.unpricedTokens)) " + (en ? "unpriced cache tokens excluded" : "个未定价缓存 tokens 未计入"))
        }
        Divider()
        ForEach(data.cacheByModel, id: \.model) { item in
            amountRow(item.model, item.netSaving)
            note(L10n.t("缓存读") + " " + money(item.readSaving, signed: true) + " · " +
                 L10n.t("缓存写") + " " + money(item.writeSaving, signed: true))
        }
    }

    private func daySpan(_ row: SessionRanking.Row) -> String? {
        guard let f = row.firstDay else { return nil }
        func short(_ key: String) -> String {
            let p = key.split(separator: "-")
            guard p.count == 3 else { return key }
            return "\(Int(p[1]) ?? 0)/\(Int(p[2]) ?? 0)"
        }
        if let l = row.lastDay, l != f { return "\(short(f))–\(short(l))" }
        return short(f)
    }

    private func loadSnippets(for rows: [SessionRanking.Row], paths: SessionIndex.LocalPaths) {
        typealias Item = (id: String, tool: SessionPreviewLoader.Format, paths: [String])
        let items = rows.compactMap { row -> Item? in
            guard snippets[row.id] == nil, let format = SessionPreviewLoader.Format(rawValue: row.tool) else {
                return nil
            }
            return (row.id, format, paths[row])
        }
        guard !items.isEmpty else { return }
        Task.detached(priority: .utility) {
            var loaded: [String: String] = [:]
            for item in items where !item.paths.isEmpty {
                if let text = SessionPreviewLoader.snippet(tool: item.tool, paths: item.paths) {
                    loaded[item.id] = text
                }
            }
            guard !loaded.isEmpty else { return }
            let result = loaded
            await MainActor.run {
                snippets.merge(result) { old, _ in old }
            }
        }
    }

    @ViewBuilder private var sessions: some View {
        Picker("", selection: $byCost) {
            Text(L10n.t("按用量")).tag(false)
            Text(L10n.t("按费用")).tag(true)
        }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
        if let ranked, ranked.ranking.byCost == byCost {
            let ranking = ranked.ranking
            let coverage = "\(Fmt.tokens(ranking.attributedTokens)) / \(Fmt.tokens(ranking.totalTokens)) tokens"
            note(en ? "\(ranking.sessionCount) sessions · Covered \(coverage)" : "可识别 \(ranking.sessionCount) 个会话 · 覆盖 \(coverage)")
            if !ranking.unattributedTools.isEmpty {
                note((en ? "Partly or fully unassigned · " : "部分或全部用量无法归属会话 · ") + ranking.unattributedTools.joined(separator: "、"))
            }
            ForEach(ranking.sessions, id: \.id) { row in
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(row.tool).fontWeight(.medium)
                        Text(String(row.id.prefix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                        if let span = daySpan(row) {
                            Text(span).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                        }
                        Spacer(minLength: 4)
                        Text(Fmt.tokens(row.usage.tokens)).monospacedDigit()
                        Text(money(row.usage.cost)).monospacedDigit()
                        let paths = ranked.paths[row]
                        let projectDir = row.projects.contains { $0 != "-" }
                            ? paths.lazy.compactMap { SessionProjectDirectory.resolve(tool: row.tool, logPath: $0, project: row.projects.first ?? "-") }.first
                            : nil
                        if let dir = projectDir {
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: dir, isDirectory: true))
                            } label: {
                                Image(systemName: "folder")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.t("打开项目文件夹") + " · " + dir)
                            .accessibilityLabel(L10n.t("打开项目文件夹"))
                        }
                        if !paths.isEmpty {
                            Button {
                                let urls = paths.prefix(1).map { URL(fileURLWithPath: $0) }
                                NSWorkspace.shared.activateFileViewerSelecting(urls)
                            } label: {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.t("在 Finder 中显示会话日志"))
                            .accessibilityLabel(L10n.t("在 Finder 中显示会话日志"))
                        }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(row.id, forType: .string)
                            copiedSessionID = row.id
                        } label: {
                            Image(systemName: copiedSessionID == row.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                                .foregroundStyle(copiedSessionID == row.id ? Color.green : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(en ? "Copy session ID" : "复制会话标识")
                    }.font(.callout)
                    if let snippet = snippets[row.id] {
                        Text("“\(snippet)”")
                            .font(.caption)
                            .foregroundStyle(.primary.opacity(0.82))
                            .lineLimit(1)
                    }
                    note(UnassignedReasonLabel.sessionProjects(projects: row.projects,
                                                               unassigned: row.unassigned,
                                                               inferred: row.inferred == true)
                         + " · " + row.models.joined(separator: ", "))
                    if row.usage.unpricedRequests > 0 {
                        note(en ? "Contains requests without prices" : "含未定价的请求")
                    }
                }
            }
        } else { ProgressView() }
    }

    private static func parseTokensInput(_ raw: String) -> Int64 {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return 0 }
        if s.hasSuffix("亿"), let v = Double(s.dropLast()) { return Int64(v * 100_000_000) }
        if s.hasSuffix("万"), let v = Double(s.dropLast()) { return Int64(v * 10_000) }
        if s.hasSuffix("m"), let v = Double(s.dropLast()) { return Int64(v * 1_000_000) }
        if s.hasSuffix("b"), let v = Double(s.dropLast()) { return Int64(v * 1_000_000_000) }
        return Int64(s) ?? 0
    }

    @ViewBuilder private var alerts: some View {
        Text(en ? "Usage spike per tool" : "单个工具用量突增").font(.headline)
        note(en ? "Notify when new tokens or estimated cost in 10 minutes reaches a threshold. Applies to all projects, at most once per tool every 20 minutes."
             : "最近 10 分钟内观察到的新增用量或预估费用达到阈值时提醒。覆盖所有项目，每个工具 20 分钟内至多提醒一次。")

        // 按费用阈值（推荐）
        VStack(alignment: .leading, spacing: 5) {
            Text(en ? "10-minute cost spike (USD)" : "10 分钟新增费用阈值（USD）")
                .font(.caption.weight(.medium))
            HStack(spacing: 6) {
                Text("$").font(.caption).foregroundStyle(.secondary)
                TextField(en ? "e.g. 10" : "如 10", text: $costLimitText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                let costVal = Double(costLimitText.trimmingCharacters(in: .whitespaces)) ?? 0
                Button(model.burstCostLimit == 0 ? (en ? "Enable" : "开启") : L10n.t("保存")) {
                    model.setBurstCostLimit(costVal)
                }
                .disabled(!costVal.isFinite || costVal <= 0 || costVal == model.burstCostLimit)
                if model.burstCostLimit > 0 {
                    Button(en ? "Off" : "关闭") { model.setBurstCostLimit(0); costLimitText = "" }
                        .controlSize(.small)
                }
            }
            HStack(spacing: 6) {
                ForEach([5.0, 10.0, 25.0, 50.0], id: \.self) { preset in
                    Button("$\(Int(preset))") {
                        costLimitText = String(Int(preset))
                        model.setBurstCostLimit(preset)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            if model.burstCostLimit > 0 {
                Text((en ? "Active · " : "已开启 · ") + Fmt.cost(model.burstCostLimit))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        Divider()

        // 按 tokens 阈值
        VStack(alignment: .leading, spacing: 5) {
            Text(en ? "10-minute token spike (incl. cache)" : "10 分钟新增 Token 阈值（含缓存）")
                .font(.caption.weight(.medium))
            HStack {
                TextField(en ? "e.g. 50M or 1亿" : "支持 50M / 1亿", text: $limitText)
                    .textFieldStyle(.roundedBorder)
                let value = Self.parseTokensInput(limitText)
                Button(model.burstLimit == 0 ? (en ? "Enable" : "开启") : L10n.t("保存")) {
                    model.setBurstLimit(value)
                }
                .disabled(value <= 0 || value == model.burstLimit)
                if model.burstLimit > 0 {
                    Button(en ? "Off" : "关闭") { model.setBurstLimit(0); limitText = "" }
                        .controlSize(.small)
                }
            }
            HStack(spacing: 6) {
                ForEach([(50_000_000 as Int64, "50M"), (100_000_000, en ? "100M" : "1亿"), (300_000_000, en ? "300M" : "3亿")], id: \.0) { val, label in
                    Button(label) {
                        limitText = String(val)
                        model.setBurstLimit(val)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            if model.burstLimit > 0 {
                Text((en ? "Active · " : "已开启 · ") + "\(Fmt.tokens(model.burstLimit)) tokens")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        Divider()
        HStack {
            Button(en ? "Send test notification" : "发送测试通知") {
                model.sendTestNotification()
            }
            .controlSize(.small)
            Spacer()
        }
        if let notice = model.notificationNotice { note(notice) }
        note(en ? "This uses changes between complete scans. A new baseline is taken on start and after long pauses."
             : "根据相邻完整统计的差值判断。启动和长时间暂停后，从首次完整统计重新开始观察。")
    }
}
#endif
