import Foundation

/// 把某范围的用量明细导出成 CSV（一行 = 某天 × 工具 × 模型 × 项目）。
/// App 与 CLI 共用：对账时表格比界面上看更可靠。
public enum UsageCSV {
    public static func make(buckets: [UsageBucket],
                            range: RangeKind,
                            pricing: PricingTable,
                            includeCache: Bool = true,
                            now: Date = Date()) -> String {
        let start = range.startDayKey(now: now)
        let end = range.endDayKey(now: now)
        struct Key: Hashable {
            let day: String
            let tool: String
            let model: String
            let project: String
        }
        var grouped: [Key: (counts: TokenCounts, requests: Int)] = [:]
        for b in buckets {
            if let start, b.day < start { continue }
            if let end, b.day > end { continue }
            let model = Aggregator.normalizedModel(b.model)
            let project = b.project == "-" ? "" : b.project
            let key = Key(day: b.day, tool: b.tool, model: model, project: project)
            var cur = grouped[key] ?? (TokenCounts(), 0)
            cur.counts += b.counts
            cur.requests += b.requests
            grouped[key] = cur
        }
        var priceCache: [String: ModelPrice?] = [:]
        func costFor(_ counts: TokenCounts, model: String) -> Double {
            let price: ModelPrice?
            if let hit = priceCache[model] {
                price = hit
            } else {
                let p = pricing.price(for: model)
                priceCache[model] = p
                price = p
            }
            guard let p = price else { return 0 }
            var c = Double(counts.input) / 1e6 * p.input
            c += Double(counts.output) / 1e6 * p.output
            c += Double(counts.cacheRead) / 1e6 * (p.cacheRead ?? p.input * 0.1)
            c += Double(counts.cacheWrite) / 1e6 * (p.cacheWrite ?? p.input * 1.25)
            return c
        }
        let sorted = grouped.sorted {
            ($0.key.day, $0.key.tool, $0.key.model, $0.key.project)
            < ($1.key.day, $1.key.tool, $1.key.model, $1.key.project)
        }
        var lines = ["日期,工具,模型,项目,输入,输出,缓存读,缓存写,合计,费用(USD),请求数"]
        for (key, value) in sorted {
            let c = value.counts
            let total = includeCache ? c.total : (c.input + c.output)
            let cost = costFor(c, model: key.model)
            lines.append([
                key.day,
                escape(key.tool),
                escape(key.model),
                escape(key.project),
                String(c.input),
                String(c.output),
                String(c.cacheRead),
                String(c.cacheWrite),
                String(total),
                String(format: "%.4f", cost),
                String(value.requests),
            ].joined(separator: ","))
        }
        return "\u{FEFF}" + lines.joined(separator: "\n") + "\n"
    }

    private static func escape(_ s: String) -> String {
        guard s.contains(",") || s.contains("\"") || s.contains("\n") else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
