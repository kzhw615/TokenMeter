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
    @State private var ranking: SessionRanking?
    @State private var byCost: Bool
    @State private var limitText = ""

    init(request: DetailRequest) {
        self.request = request
        _tab = State(initialValue: request.tab)
        _byCost = State(initialValue: request.byCost)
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
            guard tab == .sessions, ranking?.byCost != byCost else { return }
            let data = snapshot, sort = byCost, index = request.sessions
            let result = await Task.detached(priority: .userInitiated) {
                SessionRanking(index: index, buckets: data.buckets, pricing: data.pricing, range: data.range,
                               scope: data.scope, now: data.asOf, byCost: sort, limit: 30)
            }.value
            if !Task.isCancelled { ranking = result }
        }
        .onAppear { limitText = model.burstLimit == 0 ? "" : String(model.burstLimit) }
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
            Text(name).lineLimit(2).truncationMode(.middle)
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

    @ViewBuilder private var sessions: some View {
        Picker("", selection: $byCost) {
            Text(L10n.t("按用量")).tag(false)
            Text(L10n.t("按费用")).tag(true)
        }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
        if let ranking, ranking.byCost == byCost {
            let coverage = "\(Fmt.tokens(ranking.attributedTokens)) / \(Fmt.tokens(ranking.totalTokens)) tokens"
            note(en ? "\(ranking.sessionCount) sessions · Covered \(coverage)" : "可识别 \(ranking.sessionCount) 个会话 · 覆盖 \(coverage)")
            if !ranking.unattributedTools.isEmpty {
                note((en ? "Partly or fully unassigned · " : "部分或全部用量无法归属会话 · ") + ranking.unattributedTools.joined(separator: "、"))
            }
            ForEach(ranking.sessions, id: \.id) { row in
                Divider()
                HStack {
                    Text(row.tool).fontWeight(.medium)
                    Text(String(row.id.prefix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Spacer(minLength: 5)
                    Text(Fmt.tokens(row.usage.tokens)).monospacedDigit()
                    Text(money(row.usage.cost)).monospacedDigit()
                }.font(.callout)
                note(row.projects.map { $0 == "-" ? L10n.t("未归属") : $0 }.joined(separator: ", ")
                     + " · " + row.models.joined(separator: ", "))
                if row.usage.unpricedRequests > 0 {
                    note(en ? "Contains requests without prices" : "含未定价的请求")
                }
            }
        } else { ProgressView() }
    }

    @ViewBuilder private var alerts: some View {
        Text(en ? "Usage spike per tool" : "单个工具用量突增").font(.headline)
        note(en ? "Notify when new tokens observed in 10 minutes reach this amount. Applies to all projects, including cache. At most once per tool every 20 minutes."
             : "最近 10 分钟内观察到的新增量达到阈值时提醒。覆盖所有项目，包含缓存。每个工具 20 分钟内至多提醒一次。")
        HStack {
            TextField(en ? "Enter tokens" : "输入 token 数", text: $limitText)
                .textFieldStyle(.roundedBorder)
            Text("tokens").font(.caption).foregroundStyle(.secondary)
            let value = Int64(limitText.trimmingCharacters(in: .whitespaces)) ?? 0
            Button(model.burstLimit == 0 ? (en ? "Enable" : "开启") : L10n.t("保存")) {
                model.setBurstLimit(value)
            }
            .disabled(value <= 0 || value == model.burstLimit)
        }
        if model.burstLimit > 0 {
            HStack {
                Text((en ? "Active · " : "已开启 · ") + "\(model.burstLimit) tokens").font(.caption)
                Spacer()
                Button(en ? "Turn off" : "关闭提醒") { model.setBurstLimit(0); limitText = "" }
            }
        } else { note(en ? "Off" : "当前已关闭") }
        if let notice = model.notificationNotice { note(notice) }
        note(en ? "This uses changes between complete scans. A new baseline is taken on start and after long pauses."
             : "根据相邻完整统计的差值判断。启动和长时间暂停后，从首次完整统计重新开始观察。")
    }
}
#endif
