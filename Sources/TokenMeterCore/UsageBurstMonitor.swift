import Foundation

/// 仅对连续完整快照之间实际观察到的增量计数。小时分桶无法给出每次调用的分钟数。
public struct UsageBurstMonitor: Sendable {
    public struct Alert: Equatable, Sendable {
        public let tool: String
        public let tokens: Int64
    }
    private struct Sample: Sendable {
        var date: Date
        var zone: String
        var day: String
        var hour: Int
        var totals: [String: Int64]
    }
    private struct Increment: Sendable {
        var since: Date
        var tokens: Int64
    }
    public static let window: TimeInterval = 600
    public static let cooldown: TimeInterval = 1200
    private var baseline: Sample?
    private var increments: [String: [Increment]] = [:]

    public init() {}

    public mutating func observe(buckets: [UsageBucket], now: Date, threshold: Int64) -> [Alert] {
        guard threshold > 0 else { self = Self(); return [] }
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let day = DayKey.key(for: now)
        let zone = calendar.timeZone.identifier
        let prior = baseline
        let crossedHour = prior?.day != day || prior?.hour != hour
        var values: [String: Int64] = [:], previousHour: [String: Int64] = [:]
        for b in buckets {
            if b.day == day, b.hour == hour { values[b.tool, default: 0] += b.counts.total }
            else if crossedHour, let prior, b.day == prior.day, b.hour == prior.hour {
                previousHour[b.tool, default: 0] += b.counts.total
            }
        }
        baseline = Sample(date: now, zone: zone, day: day, hour: hour, totals: values)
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
            if corrected { recent.removeAll() }
            else if delta > 0 { recent.append(Increment(since: previous.date, tokens: delta)) }
            increments[tool] = recent.isEmpty ? nil : recent
            let sum = recent.reduce(Int64(0)) { $0 + $1.tokens }
            if sum >= threshold { alerts.append(Alert(tool: tool, tokens: sum)) }
        }
        return alerts.sorted { $0.tool < $1.tool }
    }
}
