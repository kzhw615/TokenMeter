#if os(macOS)
import Foundation
import Network
import TokenMeterCore

// MARK: - DTO

struct UsageEntryPayload: Codable, Sendable {
    let name: String
    let tokens: Int64
    let cost: Double
    let requests: Int
    let share: Double
    let tools: [String]?
}

struct UsagePayload: Codable, Sendable {
    let range: String
    let rangeLabel: String
    let includeCache: Bool
    let generatedAt: Date
    let counts: TokenCounts
    let shownTokens: Int64
    let cost: Double
    let requests: Int
    let cacheHitRate: Double
    let tools: [UsageEntryPayload]
    let models: [UsageEntryPayload]
    let projects: [UsageEntryPayload]
    let days: [DayStat]
    let previousCost: Double?
    let previousLabel: String?
    let comparableCost: Double?
    let forecastCost: Double?
    let cacheNetSaving: Double?
    let unpricedModels: [String]
    let issues: [String]
}

struct BudgetPayload: Codable, Sendable {
    let generatedAt: Date
    let currency: String
    let dailyBudget: Double
    let monthlyBudget: Double
    let dailyCost: Double
    let monthlyCost: Double
    let dailyRemaining: Double?
    let monthlyRemaining: Double?
    let dailyPercent: Double?
    let monthlyPercent: Double?
    let excludeSubscriptionFromBudget: Bool
}

struct QuotaPayload: Codable, Sendable {
    let generatedAt: Date
    let source: String
    let providers: [ProviderQuota]
    let advice: [QuotaAdvice]
    let unusedRisks: [QuotaAdvice]
}

struct BridgeStatusPayload: Codable, Sendable {
    let version: String
    let generatedAt: Date
    let usage: UsagePayload
    let live: LiveBoard
    let budget: BudgetPayload
    let quota: QuotaPayload
    let subscriptions: SubscriptionSummary
}

struct BridgeErrorPayload: Codable, Sendable {
    let error: String
}

struct BridgeHealthPayload: Codable, Sendable {
    let ok: Bool
    let name: String
    let version: String
    let endpoints: [String]
}

// MARK: - 查询服务

final class AgentQueryService {
    private var cache: ScanCache

    init() {
        cache = ScanCache.load()
    }

    struct Scanned {
        let buckets: [UsageBucket]
        let statuses: [SourceStatus]
        let pricing: PricingTable
        let now: Date
    }

    func scan() -> Scanned {
        cache = ScanCache.load(reusing: cache)
        let result = Aggregator.scan(cache: &cache)
        if cache.dirty { _ = cache.save() }
        return Scanned(buckets: result.buckets, statuses: result.statuses,
                       pricing: PricingTable.load(), now: Date())
    }

    func usagePayload(range: RangeKind, tool: String?, project: String?,
                      includeCache: Bool, limit: Int, scanned: Scanned? = nil) -> UsagePayload {
        let s = scanned ?? scan()
        let scope = UsageScope(tool: tool, project: project, includeCache: includeCache)
        let buckets = scope.filter(s.buckets)
        let summary = Aggregator.summarize(buckets: buckets, range: range, pricing: s.pricing,
                                           statuses: s.statuses, now: s.now)
        let insights = UsageInsights(buckets: buckets, pricing: s.pricing, range: range,
                                     scope: scope, now: s.now, limit: max(limit, 1))
        let shown = includeCache ? summary.counts.total : summary.counts.input + summary.counts.output
        func entries(_ tools: [ToolStat]) -> [UsageEntryPayload] {
            tools.prefix(limit).map {
                UsageEntryPayload(name: $0.tool, tokens: includeCache ? $0.counts.total : $0.counts.input + $0.counts.output,
                                  cost: $0.cost, requests: $0.requests, share: $0.share, tools: nil)
            }
        }
        let models = summary.models.prefix(limit).map {
            UsageEntryPayload(name: $0.model, tokens: includeCache ? $0.counts.total : $0.counts.input + $0.counts.output,
                              cost: $0.cost, requests: $0.requests, share: $0.share, tools: $0.tools)
        }
        let projects = summary.projects.prefix(limit).map {
            UsageEntryPayload(name: $0.project, tokens: includeCache ? $0.counts.total : $0.counts.input + $0.counts.output,
                              cost: $0.cost, requests: 0, share: $0.share, tools: $0.tools)
        }
        let issues = s.statuses.filter(\.hasReadFailure).map { issue in
            issue.note.map { "\(issue.name): \($0)" } ?? issue.name
        }
        return UsagePayload(
            range: range.rawValue, rangeLabel: summary.range.label, includeCache: includeCache,
            generatedAt: s.now, counts: summary.counts, shownTokens: shown,
            cost: summary.cost, requests: summary.requests, cacheHitRate: summary.cacheHitRate,
            tools: entries(summary.tools), models: models, projects: projects,
            days: Array(summary.days.suffix(14)),
            previousCost: summary.previousCost, previousLabel: summary.previousLabel,
            comparableCost: summary.comparableCost, forecastCost: summary.forecastCost,
            cacheNetSaving: insights.cache.netSaving, unpricedModels: summary.unpricedModels,
            issues: issues)
    }

    func liveBoard(scanned: Scanned? = nil) -> LiveBoard {
        let s = scanned ?? scan()
        let active = ActivityDetector.activeSourcesOnce(now: s.now)
        let snapshot = ActivityDetector.activitySnapshot(now: s.now)
        var lastBy: [String: Date] = [:]
        for item in snapshot {
            if let d = item.lastActive { lastBy[item.name] = max(lastBy[item.name] ?? .distantPast, d) }
        }
        let today = Aggregator.summarize(buckets: s.buckets, range: .today, pricing: s.pricing,
                                         statuses: s.statuses, now: s.now)
        return LiveCommandCenter.snapshot(
            summary: today, index: SessionIndex(cache: cache), activeSources: active,
            lastActiveBySource: lastBy, pricing: s.pricing, titles: [:], now: s.now)
    }

    func budgetPayload(scanned: Scanned? = nil) -> BudgetPayload {
        let s = scanned ?? scan()
        let defaults = UserDefaults(suiteName: SubscriptionPlans.defaultsSuiteName) ?? .standard
        let dailyBudget = defaults.double(forKey: "dailyBudget")
        let monthlyBudget = defaults.double(forKey: "monthlyBudget")
        let excludeSub = defaults.object(forKey: "excludeSubscriptionFromBudget") as? Bool ?? true
        let config = SubscriptionPlans.loadConfiguration(from: defaults)
        func effective(_ summary: Summary) -> Double {
            guard excludeSub, !config.isEmpty else { return summary.cost }
            return SubscriptionAccounting.coverage(for: summary, plans: config.plans,
                                                   subscribedTools: config.subscribedTools).paygCost
        }
        let todaySummary = Aggregator.summarize(buckets: s.buckets, range: .today, pricing: s.pricing,
                                                statuses: s.statuses, now: s.now)
        let monthSummary = Aggregator.summarize(buckets: s.buckets, range: .thisMonth, pricing: s.pricing,
                                                statuses: s.statuses, now: s.now)
        let today = effective(todaySummary)
        let month = effective(monthSummary)
        return BudgetPayload(
            generatedAt: s.now, currency: "USD",
            dailyBudget: dailyBudget, monthlyBudget: monthlyBudget,
            dailyCost: today, monthlyCost: month,
            dailyRemaining: dailyBudget > 0 ? dailyBudget - today : nil,
            monthlyRemaining: monthlyBudget > 0 ? monthlyBudget - month : nil,
            dailyPercent: dailyBudget > 0 ? today / dailyBudget * 100 : nil,
            monthlyPercent: monthlyBudget > 0 ? month / monthlyBudget * 100 : nil,
            excludeSubscriptionFromBudget: excludeSub)
    }

    func subscriptionPayload(scanned: Scanned? = nil) -> SubscriptionSummary {
        let s = scanned ?? scan()
        let month = Aggregator.summarizeAll(buckets: s.buckets, ranges: [.thisMonth], pricing: s.pricing,
                                            statuses: s.statuses, now: s.now, series: false)[.thisMonth]!
        let defaults = UserDefaults(suiteName: SubscriptionPlans.defaultsSuiteName) ?? .standard
        let config = SubscriptionPlans.loadConfiguration(from: defaults)
        return SubscriptionAccounting.report(month: month, plans: config.plans,
                                             subscribedTools: config.subscribedTools, toolFees: config.toolFees)
    }

    func quotaPayload(fresh: Bool = false) -> QuotaPayload {
        let now = Date()
        let cacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter/quota-v1.json")
        var providers: [ProviderQuota] = []
        var source = "cache"
        if !fresh, let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
           let mtime = attrs[.modificationDate] as? Date, now.timeIntervalSince(mtime) <= 180,
           let data = try? Data(contentsOf: cacheURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = obj["providers"] as? [[String: Any]] {
            let decoded = list.compactMap { item -> ProviderQuota? in
                guard let d = try? JSONSerialization.data(withJSONObject: item) else { return nil }
                return try? JSONDecoder().decode(ProviderQuota.self, from: d)
            }
            providers = decoded.filter { $0.status == .ok }
        }
        if providers.isEmpty {
            providers = SubscriptionQuota.fetchAll(now: now)
            source = "live"
        }
        let advice = QuotaAdvisor.advice(for: providers, now: now)
        return QuotaPayload(generatedAt: now, source: source, providers: providers,
                            advice: advice, unusedRisks: QuotaAdvisor.unusedRisks(for: providers, now: now))
    }

    func statusPayload(quotaFresh: Bool = false) -> BridgeStatusPayload {
        let s = scan()
        let usage = usagePayload(range: .today, tool: nil, project: nil, includeCache: true,
                                 limit: 8, scanned: s)
        return BridgeStatusPayload(
            version: bridgeVersion(), generatedAt: s.now, usage: usage,
            live: liveBoard(scanned: s), budget: budgetPayload(scanned: s),
            quota: quotaPayload(fresh: quotaFresh),
            subscriptions: subscriptionPayload(scanned: s))
    }
}

func bridgeVersion() -> String {
    let plist = "/Applications/TokenMeter.app/Contents/Info.plist"
    return (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        ?? (NSDictionary(contentsOfFile: plist)?["CFBundleShortVersionString"] as? String)
        ?? "unknown"
}

private let bridgeEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.sortedKeys]
    return e
}()

func encodeBridgeJSON<T: Encodable>(_ value: T) -> String {
    guard let data = try? bridgeEncoder.encode(value) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
}

func bridgeRange(_ raw: String?) -> RangeKind? {
    switch (raw ?? "today").lowercased() {
    case "today": return .today
    case "yesterday": return .yesterday
    case "7d": return .d7
    case "30d": return .d30
    case "month", "thismonth", "mtd": return .thisMonth
    case "lastmonth": return .lastMonth
    case "all": return .all
    default: return nil
    }
}

// MARK: - HTTP 服务

final class AgentHTTPServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tokenmeter.agent.http")
    private let service = AgentQueryService()
    private let port: UInt16

    init(port: UInt16) throws {
        self.port = port
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "TokenMeter", code: 1, userInfo: [NSLocalizedDescriptionKey: "无效端口"])
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
        listener = try NWListener(using: params)
    }

    func run() {
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.stateUpdateHandler = { [port] state in
            switch state {
            case .ready:
                let text = "TokenMeter API · http://127.0.0.1:\(port) · endpoints: /health /status /usage /quota /live /budget /subscriptions\n"
                FileHandle.standardOutput.write(Data(text.utf8))
            case .failed(let error):
                FileHandle.standardError.write(Data("TokenMeter API 启动失败：\(error.localizedDescription)\n".utf8))
                exit(1)
            default:
                break
            }
        }
        listener.start(queue: queue)
        dispatchMain()
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let headerRange = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<headerRange.lowerBound], as: UTF8.self)
                self.respond(conn, requestHead: head)
                return
            }
            if error != nil || isComplete || buf.count > 65_536 {
                conn.cancel()
                return
            }
            self.receive(conn, buffer: buf)
        }
    }

    private func respond(_ conn: NWConnection, requestHead: String) {
        let lines = requestHead.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ").map(String.init)
        guard parts.count >= 2 else { send(conn, status: 400, body: "{\"error\":\"bad request\"}"); return }
        let method = parts[0].uppercased()
        guard method == "GET" else { send(conn, status: 405, body: "{\"error\":\"method not allowed\"}"); return }
        let comps = URLComponents(string: "http://127.0.0.1" + parts[1])
        let path = comps?.path ?? "/"
        let q = Dictionary((comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, b in b })
        switch path {
        case "/", "/health":
            send(conn, status: 200, body: encodeBridgeJSON(BridgeHealthPayload(
                ok: true, name: "TokenMeter", version: bridgeVersion(),
                endpoints: ["/status", "/usage", "/quota", "/live", "/budget", "/subscriptions"])))
        case "/usage":
            guard let range = bridgeRange(q["range"]) else {
                send(conn, status: 400, body: encodeBridgeJSON(BridgeErrorPayload(error: "invalid range")))
                return
            }
            let include = !["0", "false", "no"].contains((q["include_cache"] ?? "1").lowercased())
            let limit = min(50, max(1, Int(q["limit"] ?? "") ?? 8))
            let payload = service.usagePayload(
                range: range, tool: q["tool"].flatMap { $0.isEmpty ? nil : $0 },
                project: q["project"].flatMap { $0.isEmpty ? nil : $0 },
                includeCache: include, limit: limit)
            send(conn, status: 200, body: encodeBridgeJSON(payload))
        case "/live":
            send(conn, status: 200, body: encodeBridgeJSON(service.liveBoard()))
        case "/budget":
            send(conn, status: 200, body: encodeBridgeJSON(service.budgetPayload()))
        case "/subscriptions":
            send(conn, status: 200, body: encodeBridgeJSON(service.subscriptionPayload()))
        case "/quota":
            let fresh = ["1", "true", "yes"].contains((q["fresh"] ?? "0").lowercased())
            send(conn, status: 200, body: encodeBridgeJSON(service.quotaPayload(fresh: fresh)))
        case "/status":
            let fresh = ["1", "true", "yes"].contains((q["fresh"] ?? "0").lowercased())
            send(conn, status: 200, body: encodeBridgeJSON(service.statusPayload(quotaFresh: fresh)))
        default:
            send(conn, status: 404, body: encodeBridgeJSON(BridgeErrorPayload(error: "not found")))
        }
    }

    private func send(_ conn: NWConnection, status: Int, body: String) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        default: reason = "Error"
        }
        let data = Data(body.utf8)
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(data)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}

// MARK: - MCP stdio server

enum AgentMCP {
    static func run() {
        FileHandle.standardError.write(Data("TokenMeter MCP · stdio · 工具：tokenmeter_usage / tokenmeter_live / tokenmeter_quota / tokenmeter_budget / tokenmeter_status / tokenmeter_subscriptions\n".utf8))
        let service = AgentQueryService()
        while let line = readLine(strippingNewline: true) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let data = line.data(using: .utf8),
                  let req = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let method = req["method"] as? String else { continue }
            if method.hasPrefix("notifications/") { continue }
            let id = req["id"]
            let response: [String: Any]
            switch method {
            case "initialize":
                let params = req["params"] as? [String: Any]
                let protocolVersion = (params?["protocolVersion"] as? String) ?? "2024-11-05"
                response = ["jsonrpc": "2.0", "id": id ?? NSNull(),
                            "result": ["protocolVersion": protocolVersion,
                                       "capabilities": ["tools": [:]],
                                       "serverInfo": ["name": "tokenmeter", "version": bridgeVersion()]]]
            case "ping":
                response = ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": [:]]
            case "tools/list":
                response = ["jsonrpc": "2.0", "id": id ?? NSNull(),
                            "result": ["tools": toolDefinitions()]]
            case "tools/call":
                response = handleToolCall(req, service: service)
            default:
                response = ["jsonrpc": "2.0", "id": id ?? NSNull(),
                            "error": ["code": -32601, "message": "Method not found: \(method)"]]
            }
            if let out = try? JSONSerialization.data(withJSONObject: response, options: []),
               var text = String(data: out, encoding: .utf8) {
                text += "\n"
                FileHandle.standardOutput.write(Data(text.utf8))
            }
        }
    }

    private static func toolDefinitions() -> [[String: Any]] {
        let rangeEnum = ["today", "yesterday", "7d", "30d", "month", "lastmonth", "all"]
        return [
            ["name": "tokenmeter_usage", "description": "Query local TokenMeter usage totals and breakdowns.",
             "inputSchema": ["type": "object", "properties": [
                "range": ["type": "string", "enum": rangeEnum, "description": "Time range, default today"],
                "tool": ["type": "string", "description": "Filter by tool name"],
                "project": ["type": "string", "description": "Filter by project name; use - for unassigned"],
                "include_cache": ["type": "boolean", "description": "Include cached tokens, default true"],
                "limit": ["type": "integer", "description": "Top breakdown limit, default 8"],
             ]]],
            ["name": "tokenmeter_live", "description": "Real-time command center: running tools, recent sessions, warnings.",
             "inputSchema": ["type": "object", "properties": [:]]],
            ["name": "tokenmeter_quota", "description": "Subscription quota status with pace / expiry advice.",
             "inputSchema": ["type": "object", "properties": [
                "fresh": ["type": "boolean", "description": "Force live query instead of recent cache"],
             ]]],
            ["name": "tokenmeter_budget", "description": "Daily/monthly budget status and remaining budget.",
             "inputSchema": ["type": "object", "properties": [:]]],
            ["name": "tokenmeter_status", "description": "Combined status: today usage, live tasks, budget and quota.",
             "inputSchema": ["type": "object", "properties": [
                "fresh": ["type": "boolean", "description": "Force fresh quota query"],
             ]]],
            ["name": "tokenmeter_subscriptions", "description": "Monthly subscription ROI: cross-tool plans matched by provider and per-tool subscriptions.",
             "inputSchema": ["type": "object", "properties": [:]]],
        ]
    }

    private static func handleToolCall(_ req: [String: Any], service: AgentQueryService) -> [String: Any] {
        let id = req["id"] ?? NSNull()
        let params = req["params"] as? [String: Any] ?? [:]
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        func ok(_ text: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id,
             "result": ["content": [["type": "text", "text": text]], "isError": false]]
        }
        func fail(_ message: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id,
             "result": ["content": [["type": "text", "text": message]], "isError": true]]
        }
        switch name {
        case "tokenmeter_usage":
            let rawRange = args["range"] as? String ?? "today"
            guard let range = bridgeRange(rawRange) else { return fail("invalid range: \(rawRange)") }
            let include = (args["include_cache"] as? Bool) ?? true
            let limit = min(50, max(1, (args["limit"] as? Int) ?? 8))
            let payload = service.usagePayload(
                range: range, tool: args["tool"] as? String, project: args["project"] as? String,
                includeCache: include, limit: limit)
            return ok(encodeBridgeJSON(payload))
        case "tokenmeter_live":
            return ok(encodeBridgeJSON(service.liveBoard()))
        case "tokenmeter_quota":
            return ok(encodeBridgeJSON(service.quotaPayload(fresh: (args["fresh"] as? Bool) ?? false)))
        case "tokenmeter_budget":
            return ok(encodeBridgeJSON(service.budgetPayload()))
        case "tokenmeter_status":
            return ok(encodeBridgeJSON(service.statusPayload(quotaFresh: (args["fresh"] as? Bool) ?? false)))
        case "tokenmeter_subscriptions":
            return ok(encodeBridgeJSON(service.subscriptionPayload()))
        default:
            return fail("unknown tool: \(name)")
        }
    }
}
#endif
