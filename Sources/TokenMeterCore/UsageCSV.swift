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
        var priceCache: [String: ModelPrice?] = [:]
        var dateCache: [String: Date?] = [:]
        let cal = Calendar.current
        func costFor(_ b: UsageBucket, model: String) -> Double {
            let price: ModelPrice?
            if let hit = priceCache[model] {
                price = hit
            } else {
                let p = pricing.price(for: model)
                priceCache[model] = p
                price = p
            }
            guard let p = price else { return 0 }
            let date: Date?
            if PricingTable.hasDeepSeekOffPeak(model) {
                let dk = b.day + "|" + String(b.hour)
                if let hit = dateCache[dk] {
                    date = hit
                } else {
                    let d = Aggregator.bucketDate(day: b.day, hour: b.hour, calendar: cal)
                    dateCache[dk] = d
                    date = d
                }
            } else {
                date = nil
            }
            return pricing.cost(for: b.counts, price: p, model: model, at: date, longContext: b.longContext)
        }
        var grouped: [Key: (counts: TokenCounts, cost: Double, requests: Int)] = [:]
        for b in buckets {
            if let start, b.day < start { continue }
            if let end, b.day > end { continue }
            let model = Aggregator.normalizedModel(b.model)
            let project = b.project == "-" ? "" : b.project
            let key = Key(day: b.day, tool: b.tool, model: model, project: project)
            var cur = grouped[key] ?? (TokenCounts(), 0, 0)
            cur.counts += b.counts
            cur.cost += costFor(b, model: model)
            cur.requests += b.requests
            grouped[key] = cur
        }
        let sorted = grouped.sorted {
            ($0.key.day, $0.key.tool, $0.key.model, $0.key.project)
            < ($1.key.day, $1.key.tool, $1.key.model, $1.key.project)
        }
        var lines = ["日期,工具,模型,项目,输入,输出,缓存读,缓存写,合计,费用(USD),请求数"]
        for (key, value) in sorted {
            let c = value.counts
            let total = includeCache ? c.total : (c.input + c.output)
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
                String(format: "%.4f", value.cost),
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
