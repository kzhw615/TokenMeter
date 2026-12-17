import Foundation

/// 仅对连续完整快照之间实际观察到的增量计数。小时分桶无法给出每次调用的分钟数。
public struct UsageBurstMonitor: Sendable {
    public struct Alert: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable { case tokens, cost }
        public let tool: String
        public let tokens: Int64
        public let cost: Double
        public let kind: Kind

        public init(tool: String, tokens: Int64, cost: Double = 0, kind: Kind = .tokens) {
            self.tool = tool
            self.tokens = tokens
            self.cost = cost
            self.kind = kind
        }
    }
    private struct Sample: Sendable {
        var date: Date
        var zone: String
        var day: String
        var hour: Int
        var totals: [String: Int64]
        var costs: [String: Double]
    }
    private struct Increment: Sendable {
        var since: Date
        var tokens: Int64
        var cost: Double
    }
    public static let window: TimeInterval = 600
    public static let cooldown: TimeInterval = 1200
    private var baseline: Sample?
    private var increments: [String: [Increment]] = [:]

    public init() {}

    public mutating func observe(buckets: [UsageBucket], now: Date, threshold: Int64) -> [Alert] {
        observe(buckets: buckets, pricing: nil, now: now, tokenThreshold: threshold, costThreshold: 0)
    }

    public mutating func observe(buckets: [UsageBucket], pricing: PricingTable?, now: Date,
                                 tokenThreshold: Int64, costThreshold: Double) -> [Alert] {
        guard tokenThreshold > 0 || costThreshold > 0 else { self = Self(); return [] }
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let day = DayKey.key(for: now)
        let zone = calendar.timeZone.identifier
        let prior = baseline
        let crossedHour = prior?.day != day || prior?.hour != hour
        var values: [String: Int64] = [:], previousHour: [String: Int64] = [:]
        var valueCosts: [String: Double] = [:], previousHourCosts: [String: Double] = [:]
        var priceCtx = pricing.map { BucketPricing($0) }
        for b in buckets {
            if b.day == day, b.hour == hour {
                values[b.tool, default: 0] += b.counts.total
                if priceCtx != nil {
                    valueCosts[b.tool, default: 0] += priceCtx!.quote(b).cost
                }
            } else if crossedHour, let prior, b.day == prior.day, b.hour == prior.hour {
                previousHour[b.tool, default: 0] += b.counts.total
                if priceCtx != nil {
                    previousHourCosts[b.tool, default: 0] += priceCtx!.quote(b).cost
                }
            }
        }
        baseline = Sample(date: now, zone: zone, day: day, hour: hour, totals: values, costs: valueCosts)
        guard let previous = prior, previous.zone == zone, now >= previous.date,
              now.timeIntervalSince(previous.date) <= Self.window else {
            increments.removeAll()
            return []
        }
        var alerts: [Alert] = []
        for tool in Set(values.keys).union(previousHour.keys).union(increments.keys) {
            var recent = (increments[tool] ?? []).filter { now.timeIntervalSince($0.since) <= Self.window }
            // 跨整点或午夜时只累计上次所在小时的尾差和新小时，排除其余历史回填。
            let old = previous.totals[tool] ?? 0
            let current = values[tool] ?? 0
            let retained = crossedHour ? (previousHour[tool] ?? 0) : current
            let corrected = retained < old
            let delta = retained - old + (crossedHour ? current : 0)

            let oldCost = previous.costs[tool] ?? 0
            let curCost = valueCosts[tool] ?? 0
            let retCost = crossedHour ? (previousHourCosts[tool] ?? 0) : curCost
            let deltaCost = max(0, retCost - oldCost + (crossedHour ? curCost : 0))

            if corrected {
                recent.removeAll()
            } else if delta > 0 || deltaCost > 0 {
                recent.append(Increment(since: previous.date, tokens: max(0, delta), cost: deltaCost))
            }
            increments[tool] = recent.isEmpty ? nil : recent
            let sumTokens = recent.reduce(Int64(0)) { $0 + $1.tokens }
            let sumCost = recent.reduce(0.0) { $0 + $1.cost }
            if tokenThreshold > 0 && sumTokens >= tokenThreshold {
                alerts.append(Alert(tool: tool, tokens: sumTokens, cost: sumCost, kind: .tokens))
            }
            if costThreshold > 0 && sumCost >= costThreshold {
                alerts.append(Alert(tool: tool, tokens: sumTokens, cost: sumCost, kind: .cost))
            }
        }
        return alerts.sorted { ($0.tool, $0.kind.rawValue) < ($1.tool, $1.kind.rawValue) }
    }
}
