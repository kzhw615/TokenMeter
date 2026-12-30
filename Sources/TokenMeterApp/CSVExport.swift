#if os(macOS)
import AppKit
import TokenMeterCore

/// 点下导出或小票时冻结分桶、价格、日期与筛选。预览期间后台刷新不会改变分享内容。
struct ReportSnapshot: Sendable {
    let buckets: [UsageBucket]
    let scope: UsageScope
    let pricing: PricingTable
    let asOf: Date
    let range: RangeKind
    let earliest: String?

    @MainActor init?(model: AppModel, range: RangeKind, tool: String? = nil, project: String? = nil) {
        guard model.canReport(tool: tool), let summary = model.summariesByRange[range] else { return nil }
        let scope = UsageScope(tool: tool, project: project, includeCache: model.includeCache)
        self.scope = scope
        let selected = scope.filter(model.lastBuckets)
        buckets = selected
        earliest = selected.min(by: { $0.day < $1.day })?.day
        pricing = model.lastPricing
        asOf = summary.generatedAt
        self.range = range
    }

    func summary(start: String, end: String, series: Bool = true) -> Summary {
        // 日历和连续使用天数也只能取所选区间。小票预览只需要区间内的 days。
        Aggregator.summarizeAll(buckets: buckets.filter { $0.day >= start && $0.day <= end },
                                ranges: [.all], pricing: pricing, statuses: [], now: asOf,
                                customWindow: (start, end), series: series)[.all]!
    }

    var label: String {
        let tool = scope.tool ?? (L10n.isEnglish ? "All tools" : "全部工具")
        let project = scope.project.map { $0 == "-" ? L10n.t("未归属") : $0 }
            ?? (L10n.isEnglish ? "All projects" : "全部项目")
        let cache = L10n.t(scope.includeCache ? "含缓存" : "不含缓存")
        return [tool, project, cache].joined(separator: " · ")
    }
}

enum CSVExport {
    @MainActor
    static func makeCSV(model: AppModel, range: RangeKind, tool: String? = nil, project: String? = nil,
                        now: Date? = nil) -> String {
        guard let snapshot = ReportSnapshot(model: model, range: range, tool: tool, project: project) else { return "" }
        return UsageCSV.make(buckets: snapshot.buckets, range: range, pricing: snapshot.pricing,
                             includeCache: snapshot.scope.includeCache, now: now ?? snapshot.asOf)
    }

    @MainActor
    static func present(model: AppModel, range: RangeKind, tool: String? = nil, project: String? = nil) {
        guard let snapshot = ReportSnapshot(model: model, range: range, tool: tool, project: project) else {
            model.settingsMessage = L10n.isEnglish ? "Loading usage…" : "正在统计用量…"
            return
        }
        let report = UsageCSV.report(buckets: snapshot.buckets, range: range, pricing: snapshot.pricing,
                                     includeCache: snapshot.scope.includeCache, now: snapshot.asOf)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TokenMeter-\(range.rawValue)-\(DayKey.key(for: snapshot.asOf)).csv"
        panel.canCreateDirectories = true
        panel.title = L10n.t("导出用量明细")
        let rows = L10n.isEnglish ? "\(report.rows) rows" : "\(report.rows) 行"
        panel.message = "\(range.label) · \(snapshot.label)\n\(rows) · \(report.total) tokens"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try report.csv.write(to: url, atomically: true, encoding: .utf8)
            model.settingsMessage = L10n.t("已导出到") + " \(url.lastPathComponent)"
        } catch {
            model.settingsMessage = L10n.t("导出失败：") + error.localizedDescription
        }
    }
}
#endif
