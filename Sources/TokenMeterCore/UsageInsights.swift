import Foundation

/// 单次查询共享的模型与时段价。与面板一致，未定价仍计用量，金额不作猜测。
struct BucketPricing {
    let table: PricingTable
    private var models: [String: (name: String, price: ModelPrice?, hourly: Bool)] = [:]
    private let calendar = Calendar.current
    private var days: [String: Date?] = [:]
    private var dates: [String: Date?] = [:]
    init(_ table: PricingTable) { self.table = table }

    mutating func date(for day: String) -> Date? {
        if let hit = days[day] { return hit }
        let value = DayKey.date(from: day, calendar: calendar)
        days.updateValue(value, forKey: day)
        return value
    }

    struct Quote {
        let model: String
        let cost: Double
        let priced: Bool
        let readSaving: Double
        let writeSaving: Double
    }

    mutating func quote(_ b: UsageBucket, impact: Bool = false) -> Quote {
        if models[b.model] == nil {
            let name = Aggregator.normalizedModel(b.model)
            models[b.model] = (name, table.price(for: name), PricingTable.hasDeepSeekOffPeak(name))
        }
        let (name, price, hourly) = models[b.model]!
        guard let price else { return Quote(model: name, cost: 0, priced: false, readSaving: 0, writeSaving: 0) }
        var date: Date?
        if hourly && (0..<24).contains(b.hour) {
            let key = b.day + "|" + String(b.hour)
            if let hit = dates[key] {
                date = hit
            } else {
                date = self.date(for: b.day).flatMap {
                    calendar.date(bySettingHour: b.hour, minute: 0, second: 0, of: $0)
                }
                dates.updateValue(date, forKey: key)
            }
        }
        func cost(_ c: TokenCounts) -> Double {
            table.cost(for: c, price: price, model: name, at: date, longContext: b.longContext)
        }
        let r = b.counts.cacheRead, w = b.counts.cacheWrite
        let read = impact && r > 0 ? cost(.init(input: r)) - cost(.init(cacheRead: r)) : 0
        let write = impact && w > 0 ? cost(.init(input: w)) - cost(.init(cacheWrite: w)) : 0
        return Quote(model: name, cost: cost(b.counts), priced: true, readSaving: read, writeSaving: write)
    }
}

public struct UsageTotals: Codable, Sendable, Equatable {
    public private(set) var counts = TokenCounts()
    public private(set) var tokens: Int64 = 0
    public private(set) var requests = 0
    public private(set) var cost = 0.0
    public private(set) var unpricedRequests = 0

    mutating func add(_ b: UsageBucket, quote: BucketPricing.Quote, scope: UsageScope) {
        counts += b.counts
        tokens += scope.total(b.counts)
        requests += b.requests
        cost += quote.cost
        if !quote.priced && !Aggregator.ignoredModels.contains(quote.model.lowercased()) {
            unpricedRequests += b.requests
        }
    }
}

public struct CostChange: Codable, Sendable {
    public var name: String
    public var current = UsageTotals()
    public var previous = UsageTotals()
    public private(set) var delta = 0.0
    public var isNew: Bool { previous.requests == 0 && previous.counts.total == 0 && current.cost > 0 }

    mutating func add(_ b: UsageBucket, currentPeriod: Bool, quote: BucketPricing.Quote, scope: UsageScope) {
        if currentPeriod { current.add(b, quote: quote, scope: scope) }
        else { previous.add(b, quote: quote, scope: scope) }
        delta = current.cost - previous.cost
    }
}

public struct CacheImpact: Codable, Sendable {
    public var model: String
    public private(set) var readSaving = 0.0
    public private(set) var writeSaving = 0.0
    public private(set) var netSaving = 0.0
    public private(set) var unpricedTokens: Int64 = 0

    mutating func add(_ b: UsageBucket, quote: BucketPricing.Quote) {
        readSaving += quote.readSaving
        writeSaving += quote.writeSaving
        netSaving = readSaving + writeSaving
        if !quote.priced && !Aggregator.ignoredModels.contains(quote.model.lowercased()) {
            unpricedTokens += b.counts.cacheRead + b.counts.cacheWrite
        }
    }
}

/// 费用变化使用当前价目表回算两个期间。缓存节省使用所选期间的全部记录，包含本小时。
public struct UsageInsights: Codable, Sendable {
    public let range: RangeKind
    public let includeCache: Bool
    public let start: String?
    public let end: String?
    public let previousStart: String?
    public let previousEnd: String?
    public let completedHours: Int?
    public let total: UsageTotals
    public let comparison: CostChange?
    public let projects: [CostChange]
    public let tools: [CostChange]
    public let models: [CostChange]
    public let combinations: [CostChange]
    public let cache: CacheImpact
    public let cacheByModel: [CacheImpact]
    public let unpricedModels: [String]

    public init(buckets: [UsageBucket], pricing: PricingTable, range: RangeKind, scope: UsageScope = UsageScope(),
                now: Date = Date(), limit: Int = 10) {
        self.range = range
        includeCache = scope.includeCache
        let first = range.startDayKey(now: now)
        let last = range.reportEndDay(now: now)
        start = first
        end = last
        let prior = range.previousDayRange(now: now)
        previousStart = prior?.start
        previousEnd = prior?.end
        let cutoff = range == .today ? Calendar.current.component(.hour, from: now) : nil
        completedHours = cutoff
        let comparable = prior != nil && cutoff != 0
        var prices = BucketPricing(pricing)
        var totals = UsageTotals()
        var change = CostChange(name: "total")
        var projects: [String: CostChange] = [:], tools: [String: CostChange] = [:]
        var models: [String: CostChange] = [:], combinations: [String: CostChange] = [:]
        var impact = CacheImpact(model: "total")
        var byModel: [String: CacheImpact] = [:]
        var missing = Set<String>()
        for b in buckets where scope.matches(b) {
            let current = (first.map { b.day >= $0 } ?? true) && b.day <= last
            let previous = prior.map { $0.start <= b.day && b.day <= $0.end } ?? false
            let includeChange = comparable && (cutoff.map { b.hour < $0 } ?? true)
            guard current || (previous && includeChange) else { continue }
            let q = prices.quote(b, impact: current)
            if !q.priced && !Aggregator.ignoredModels.contains(q.model.lowercased()) {
                missing.insert(q.model)
            }
            if current {
                totals.add(b, quote: q, scope: scope)
                if b.counts.cacheRead > 0 || b.counts.cacheWrite > 0 {
                    impact.add(b, quote: q)
                    byModel[q.model, default: .init(model: q.model)].add(b, quote: q)
                }
            }
            guard includeChange else { continue }
            change.add(b, currentPeriod: current, quote: q, scope: scope)
            func record(_ key: String, in group: inout [String: CostChange]) {
                group[key, default: .init(name: key)].add(b, currentPeriod: current, quote: q, scope: scope)
            }
            record(b.project, in: &projects)
            record(b.tool, in: &tools)
            record(q.model, in: &models)
            record("\(b.project) · \(b.tool) · \(q.model)", in: &combinations)
        }
        let cap = max(1, limit)
        func top(_ group: [String: CostChange]) -> [CostChange] {
            let ordered = group.values.filter { abs($0.delta) > 1e-10 }.sorted {
                abs($0.delta) == abs($1.delta) ? $0.name < $1.name : abs($0.delta) > abs($1.delta)
            }
            return Array(ordered.prefix(cap))
        }
        total = totals
        comparison = comparable ? change : nil
        self.projects = top(projects)
        self.tools = top(tools)
        self.models = top(models)
        self.combinations = top(combinations)
        cache = impact
        cacheByModel = Array(byModel.values.sorted {
            abs($0.netSaving) == abs($1.netSaving) ? $0.model < $1.model : abs($0.netSaving) > abs($1.netSaving)
        }.prefix(cap))
        unpricedModels = missing.sorted()
    }
}
