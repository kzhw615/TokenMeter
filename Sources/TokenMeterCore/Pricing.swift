import Foundation

/// 每百万 token 的美元单价
public struct ModelPrice: Codable, Equatable, Sendable {
    public var pattern: String     // 小写子串匹配
    public var input: Double
    public var output: Double
    public var cacheRead: Double?
    public var cacheWrite: Double?
    public var note: String?

    var validRates: Bool {
        [input, output, cacheRead, cacheWrite].compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 }
    }

    /// 是否为仅靠“家族兜底”推算的估算单价（高用量命中时提示补充明细）
    public var isFallbackEstimate: Bool {
        note?.contains("家族兜底") == true
    }

    public init(pattern: String, input: Double, output: Double, cacheRead: Double? = nil, cacheWrite: Double? = nil, note: String? = nil) {
        self.pattern = pattern
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.note = note
    }
}

public struct PricingTable: Codable, Sendable {
    public var prices: [ModelPrice] {
        didSet { loweredPatterns = prices.map { $0.pattern.lowercased() } }
    }
    /// 自动生成的模板版本；内置表更新后据此判断是否需要用新价目覆盖旧模板
    public var templateVersion: Int?
    /// 用户在编辑器里主动修改过的内置型号（小写）；升级内置/在线价目时保留这些覆盖
    public var customizedPatterns: Set<String>?
    private var loweredPatterns: [String]

    private enum CodingKeys: String, CodingKey {
        case prices, templateVersion, customizedPatterns
    }

    public init(prices: [ModelPrice], templateVersion: Int? = nil, customizedPatterns: Set<String>? = nil) {
        self.prices = prices
        self.templateVersion = templateVersion
        self.customizedPatterns = customizedPatterns
        self.loweredPatterns = prices.map { $0.pattern.lowercased() }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPrices = try c.decode([ModelPrice].self, forKey: .prices)
        self.prices = decodedPrices
        self.templateVersion = try c.decodeIfPresent(Int.self, forKey: .templateVersion)
        self.customizedPatterns = try c.decodeIfPresent(Set<String>.self, forKey: .customizedPatterns)
        self.loweredPatterns = decodedPrices.map { $0.pattern.lowercased() }
    }

    /// 明细规则优先于包含它的家族兜底。互无包含关系的匹配仍按用户顺序取第一条。
    public func price(for model: String) -> ModelPrice? {
        let m = model.lowercased()
        var best: Int?
        for (i, pattern) in loweredPatterns.enumerated() where !pattern.isEmpty && m.contains(pattern) {
            if let best {
                let previous = loweredPatterns[best]
                guard pattern != previous, pattern.contains(previous) else { continue }
            }
            guard prices[i].validRates else { continue }
            if pattern == m { return prices[i] }
            best = i
        }
        return best.map { prices[$0] }
    }

    /// OpenAI 长上下文阶梯阈值：单次总输入 > 272K 时 input/cache ×2、output ×1.5
    public static let openAILongContextThreshold: Int64 = 272_000

    /// 是否适用 OpenAI >272K 长上下文阶梯加价（luna/mini 等轻量型号不触发）
    public static func supportsOpenAILongContextTier(_ model: String) -> Bool {
        let m = model.lowercased()
        guard !m.contains("luna"), !m.contains("mini") else { return false }
        return m.contains("gpt-6") || m.contains("gpt-5.4") || m.contains("gpt-5-4")
            || m.contains("gpt-5.5") || m.contains("gpt-5-5") || m.contains("gpt-5.6")
    }

    /// 是否适用 DeepSeek 峰谷 5 折计价（flash / v4 等常规型号适用；v4-pro 与 chat 不适用）
    public static func hasDeepSeekOffPeak(_ model: String) -> Bool {
        let m = model.lowercased()
        guard m.contains("deepseek") else { return false }
        return !m.contains("v4-pro") && !m.contains("chat")
    }

    /// DeepSeek 高峰时段判断（按北京时间公历：工作日 9:00-12:00 / 14:00-18:00 为高峰，其余闲时与周末 5 折）
    public static func isDeepSeekPeak(_ date: Date) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let comps = cal.dateComponents([.weekday, .hour], from: date)
        guard let wd = comps.weekday, let h = comps.hour else { return true }
        // Calendar weekday: 1=周日, 2...6=周一至周五, 7=周六
        guard (2...6).contains(wd) else { return false }
        return (9...11).contains(h) || (14...17).contains(h)
    }

    public func cost(for counts: TokenCounts, model: String) -> Double {
        cost(for: counts, model: model, at: nil, longContext: false)
    }

    /// 按官方分段规则计价（OpenAI >272K 长上下文加价 + DeepSeek 闲时 5 折）
    public func cost(for counts: TokenCounts, model: String, at date: Date? = nil, longContext: Bool = false) -> Double {
        guard let p = price(for: model) else { return 0 }
        return cost(for: counts, price: p, model: model, at: date, longContext: longContext)
    }

    /// 基于已匹配单价计价（供 Aggregator/UsageCSV 复用价格缓存）
    public func cost(for counts: TokenCounts, price p: ModelPrice, model: String,
                     at date: Date? = nil, longContext: Bool = false) -> Double {
        var inRate = p.input
        var outRate = p.output
        var crRate = p.cacheRead ?? p.input * 0.1
        var cwRate = p.cacheWrite ?? p.input * 1.25
        if longContext && Self.supportsOpenAILongContextTier(model) {
            inRate *= 2
            crRate *= 2
            cwRate *= 2
            outRate *= 1.5
        }
        var c = Double(counts.input) / 1e6 * inRate
        c += Double(counts.output) / 1e6 * outRate
        c += Double(counts.cacheRead) / 1e6 * crRate
        c += Double(counts.cacheWrite) / 1e6 * cwRate
        if let date, Self.hasDeepSeekOffPeak(model), !Self.isDeepSeekPeak(date) {
            c *= 0.5
        }
        return c
    }

    // MARK: - 加载 / 保存

    public static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenMeter", isDirectory: true)
    }()

    public static var overrideURL: URL { supportDir.appendingPathComponent("pricing.json") }

    /// 内置默认表 + 用户覆盖（~/Library/Application Support/TokenMeter/pricing.json）
    /// 内置价目版本号：更新内置表时递增，用于把旧的自动生成模板升级到新价目
    // v15: 补 Antigravity Orchestrator/Worker 内部角色 ID → Gemini 4 Neon/Carbon/Argon/Hydrogen 精确别名价
    public static let builtinVersion = 15

    private static let legacyPatterns: Set<String> = ["auto-gpt-6-1-sol"]

    /// 按新版内置表刷新旧模板，同时保留用户新增型号与 customizedPatterns 标记的自定义修改
    private static func upgradedTemplate(from decoded: PricingTable) -> PricingTable {
        let builtinMap: [String: ModelPrice] = Dictionary(
            uniqueKeysWithValues: Self.builtin.map { ($0.pattern.lowercased(), $0) }
        )
        let customOverrides = Set((decoded.customizedPatterns ?? []).map { $0.lowercased() })
        var userPricesByKey: [String: ModelPrice] = [:]
        for p in decoded.prices where p.validRates {
            userPricesByKey[p.pattern.lowercased()] = p
        }
        let mergedBuiltin: [ModelPrice] = Self.builtin.map { item in
            let key = item.pattern.lowercased()
            if customOverrides.contains(key), let userCopy = userPricesByKey[key] {
                return userCopy
            }
            return item
        }
        let custom = decoded.prices.filter { p in
            let key = p.pattern.lowercased()
            return builtinMap[key] == nil && !legacyPatterns.contains(key)
        }
        let validOverrides = customOverrides.filter { builtinMap[$0] != nil }
        return PricingTable(
            prices: mergedBuiltin + custom,
            templateVersion: builtinVersion,
            customizedPatterns: validOverrides.isEmpty ? nil : validOverrides
        )
    }

    /// 将在线只读价目目录合并到本地表，跳过 customizedPatterns 中用户手动锁定的型号
    public func applyingCatalog(_ catalog: PricingCatalog) -> (table: PricingTable, added: Int, updated: Int) {
        let validCatalog = catalog.prices.filter {
            !$0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.validRates
        }
        guard !validCatalog.isEmpty else {
            return (self, 0, 0)
        }
        let locked = Set((customizedPatterns ?? []).map { $0.lowercased() })
        var currentByKey: [String: ModelPrice] = [:]
        var orderKeys: [String] = []
        for p in prices {
            let key = p.pattern.lowercased()
            if currentByKey[key] == nil { orderKeys.append(key) }
            currentByKey[key] = p
        }
        var added = 0
        var updated = 0
        var catalogOrder: [String] = []
        var catalogByKey: [String: ModelPrice] = [:]
        for item in validCatalog {
            let key = item.pattern.lowercased()
            if catalogByKey[key] == nil { catalogOrder.append(key) }
            catalogByKey[key] = item
            if let existing = currentByKey[key] {
                if !locked.contains(key) && existing != item {
                    currentByKey[key] = item
                    updated += 1
                }
            } else {
                currentByKey[key] = item
                added += 1
            }
        }
        // 保持目录标准顺序在前，其余用户扩展项在后，避免新加条目落到家族兜底之后
        var seen = Set<String>()
        var merged: [ModelPrice] = []
        for key in catalogOrder + orderKeys where seen.insert(key).inserted {
            if let p = currentByKey[key] { merged.append(p) }
        }
        let nextVersion = max(templateVersion ?? Self.builtinVersion, catalog.catalogVersion)
        let table = PricingTable(prices: merged, templateVersion: nextVersion, customizedPatterns: customizedPatterns)
        return (table, added, updated)
    }

    public static func load() -> PricingTable {
        guard let data = try? Data(contentsOf: overrideURL) else {
            return PricingTable(prices: Self.builtin)
        }
        if let decoded = try? JSONDecoder().decode(PricingTable.self, from: data) {
            // 无版本号 = 用户自己维护的表，完全以它为准
            guard let v = decoded.templateVersion else {
                return decoded
            }
            if v >= builtinVersion { return decoded }
            return upgradedTemplate(from: decoded)
        }
        if let arr = try? JSONDecoder().decode([ModelPrice].self, from: data) {
            return PricingTable(prices: arr)
        }
        return PricingTable(prices: Self.builtin)
    }

    /// 首次运行写出模板；内置表升级后自动刷新旧模板（保留用户自定义型号与覆盖）
    public static func writeTemplateIfMissing() {
        let fm = FileManager.default
        try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: overrideURL.path) else {
            try? save(PricingTable(prices: builtin, templateVersion: builtinVersion))
            return
        }
        guard let data = try? Data(contentsOf: overrideURL),
              let decoded = try? JSONDecoder().decode(PricingTable.self, from: data),
              let v = decoded.templateVersion, v < builtinVersion else { return }
        try? save(upgradedTemplate(from: decoded))
    }

    /// 把价格表写入用户覆盖文件 pricing.json
    public static func save(_ table: PricingTable) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(table).write(to: overrideURL, options: .atomic)
    }

    /// 内置价格表（USD / 1M tokens，2026-11 更新）。
    /// 明细规则优先，同级规则按顺序匹配。
    public static let builtin: [ModelPrice] = [
        // ── Anthropic ──────────────────────────────────────────────
        .init(pattern: "claude-opus-5.5", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 5),
        .init(pattern: "claude-opus-5-5", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 5),
        .init(pattern: "claude-opus-4-8", input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25),
        .init(pattern: "claude-opus-4-7", input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25),
        .init(pattern: "claude-opus-4-6", input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25),
        .init(pattern: "claude-opus-4-5", input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25),
        .init(pattern: "claude-opus-4", input: 15, output: 75, cacheRead: 1.5, cacheWrite: 18.75),
        .init(pattern: "claude-fable-5-1", input: 10, output: 50, cacheRead: 0.25, cacheWrite: 12.5),
        .init(pattern: "claude-fable-5", input: 10, output: 50, cacheRead: 1, cacheWrite: 12.5),
        .init(pattern: "claude-mythos-5-1", input: 10, output: 50, cacheRead: 0.25, cacheWrite: 12.5),
        .init(pattern: "claude-mythos-5", input: 10, output: 50, cacheRead: 0.25, cacheWrite: 12.5),
        .init(pattern: "claude-sonnet-5-5", input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5),
        .init(pattern: "claude-sonnet-5", input: 2, output: 10, cacheRead: 0.2, cacheWrite: 2.5),
        .init(pattern: "claude-sonnet-4-6", input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        .init(pattern: "claude-sonnet-4-5", input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        .init(pattern: "claude-sonnet-4", input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        .init(pattern: "claude-haiku-5-5", input: 0.1, output: 0.5, cacheRead: 0.01, cacheWrite: 0.125),
        .init(pattern: "claude-haiku-4-5", input: 1, output: 5, cacheRead: 0.1, cacheWrite: 1.25),
        .init(pattern: "claude-3-7-sonnet", input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        .init(pattern: "claude-3-5-sonnet", input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75),
        .init(pattern: "claude-3-5-haiku", input: 0.8, output: 4, cacheRead: 0.08, cacheWrite: 1),

        // ── OpenAI ────────────────────────────────────────────────
        // GPT-6.2/6.1 系列（短上下文 ≤272K 为 5% cacheRead；>272K 自动按 2x/1.5x 长上下文阶梯计费）
        // OpenAI 官方价：input $8 / output $40 / cached $0.40 / 30m 缓存写入 $10（与 6.2-astra 同价）
        .init(pattern: "gpt-6.3-astra", input: 8, output: 40, cacheRead: 0.4, cacheWrite: 10),
        .init(pattern: "gpt-6.2-astra", input: 8, output: 40, cacheRead: 0.4, cacheWrite: 10),
        .init(pattern: "gpt-6.2-sol", input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5),
        .init(pattern: "gpt-6-astra", input: 10, output: 50, cacheRead: 1, cacheWrite: 12.5),
        .init(pattern: "gpt-6.1-sol", input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5),
        .init(pattern: "gpt-6.1-terra", input: 1, output: 5, cacheRead: 0.05, cacheWrite: 1.25),
        .init(pattern: "gpt-6-sol", input: 2, output: 10, cacheRead: 0.2, cacheWrite: 2.5),
        .init(pattern: "gpt-6-terra", input: 1, output: 5, cacheRead: 0.1, cacheWrite: 1.25),
        .init(pattern: "gpt-6-luna", input: 0.1, output: 0.5, cacheRead: 0.01, cacheWrite: 0.125),
        .init(pattern: "gpt-5.6-sol", input: 4, output: 20, cacheRead: 0.4, cacheWrite: 5),
        .init(pattern: "gpt-5.6-terra", input: 2, output: 12, cacheRead: 0.2, cacheWrite: 2.5),
        .init(pattern: "gpt-5.6-luna", input: 0.2, output: 1.2, cacheRead: 0.02, cacheWrite: 0.25),
        .init(pattern: "gpt-5.5", input: 5, output: 30, cacheRead: 0.5, cacheWrite: 5),
        .init(pattern: "gpt-5-5", input: 5, output: 30, cacheRead: 0.5, cacheWrite: 5),
        .init(pattern: "gpt-5.4", input: 2.5, output: 15, cacheRead: 0.25, cacheWrite: 2.5),
        .init(pattern: "gpt-5-4", input: 2.5, output: 15, cacheRead: 0.25, cacheWrite: 2.5),
        .init(pattern: "gpt-5-mini", input: 0.25, output: 2, cacheRead: 0.025, cacheWrite: 0.25),
        .init(pattern: "gpt-5.3-codex", input: 1.75, output: 14, cacheRead: 0.175, cacheWrite: 2.1875),
        .init(pattern: "gpt-5.2", input: 1.75, output: 14, cacheRead: 0.175, cacheWrite: 2.1875, note: "estimate"),
        .init(pattern: "gpt-5.1-codex", input: 1.25, output: 10, cacheRead: 0.125, cacheWrite: 1.5625, note: "estimate"),
        .init(pattern: "gpt-5-codex", input: 1.25, output: 10, cacheRead: 0.125, cacheWrite: 1.5625, note: "estimate"),
        .init(pattern: "gpt-5.1", input: 1.25, output: 10, cacheRead: 0.125, cacheWrite: 1.5625, note: "estimate"),
        .init(pattern: "gpt-5", input: 1.25, output: 10, cacheRead: 0.125, cacheWrite: 1.5625, note: "estimate"),
        .init(pattern: "gpt-reserve", input: 2, output: 10, cacheRead: 0.2, cacheWrite: 2.5, note: "estimate"),
        .init(pattern: "codex-auto-review", input: 0.1, output: 0.5, cacheRead: 0.01, cacheWrite: 0.125, note: "estimate: Codex 内部审查模型，按 luna 档"),
        .init(pattern: "fast-model", input: 0.143, output: 0.571, cacheRead: 0.0029, cacheWrite: 0.179, note: "estimate: WorkBuddy 内部别名"),
        // WorkBuddy 内部小模型，只用来给会话自动起标题（3~7 个词），量极小
        .init(pattern: "wb-lite", input: 0.143, output: 0.571, cacheRead: 0.0029, cacheWrite: 0.179,
              note: "WorkBuddy 会话标题生成用的小模型，估算价"),
        // 免费模型：显式标 0，否则会落进「未定价模型」提示里
        .init(pattern: "hy4flash-free", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "hy4flash", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        // 日志里同一个模型有两种写法（实测用量完全相同：in 0.13M / cacheR 0.54M / req 12）
        .init(pattern: "hy4-flash-free", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "hy4-flash", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "agnes-2.5-flash", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "kado", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "subq-savant-1.4-free", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "subq-savant", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费模型"),
        .init(pattern: "o4-mini", input: 1.1, output: 4.4, cacheRead: 0.275),
        .init(pattern: "o3", input: 2, output: 8, cacheRead: 0.5),

        // ── Google Gemini ─────────────────────────────────────────
        .init(pattern: "gemini-4-argon", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4),
        .init(pattern: "gemini-4-neon", input: 3, output: 15, cacheRead: 0.15, cacheWrite: 3),
        .init(pattern: "gemini-4-hydrogen", input: 1.5, output: 7.5, cacheRead: 0.075, cacheWrite: 1.5),
        .init(pattern: "gemini-helium", input: 1.5, output: 7.5, cacheRead: 0.075, cacheWrite: 1.5),
        .init(pattern: "gemini-4-helium", input: 1.5, output: 7.5, cacheRead: 0.075, cacheWrite: 1.5),
        .init(pattern: "gemini-4-carbon", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4),
        // Antigravity Orchestrator 在日志里写内部角色 ID，按 Antigravity 文档与 Gemini 4 官方价映射：
        // Neon 规划 → Gemini 4 Neon；Carbon/Argon 规划 → 对应 Gemini 4；执行 worker → Gemini 4 Hydrogen。
        .init(pattern: "gemini-pro-orchestrator-neon", input: 3, output: 15, cacheRead: 0.15, cacheWrite: 3,
              note: "Antigravity Orchestrator → Gemini 4 Neon"),
        .init(pattern: "gemini-pro-orchestrator", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4,
              note: "Antigravity Orchestrator（旧名 Carbon）→ Gemini 4 Carbon"),
        .init(pattern: "gemini-pro-orchestrator-carbon", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4,
              note: "Antigravity Orchestrator → Gemini 4 Carbon"),
        .init(pattern: "gemini-pro-orchestrator-argon", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4,
              note: "Antigravity Orchestrator → Gemini 4 Argon"),
        .init(pattern: "gemini-pro-orchestrator-g1-pro", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4,
              note: "Antigravity Orchestrator (Argon) → Gemini 4 Argon"),
        .init(pattern: "gemini-flash-worker-agy", input: 1.5, output: 7.5, cacheRead: 0.075, cacheWrite: 1.5,
              note: "Antigravity Orchestrator 执行模型 → Gemini 4 Hydrogen"),
        .init(pattern: "gemini-4", input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2, note: "estimate: 家族兜底"),
        .init(pattern: "gemini-3.8-flash", input: 0.75, output: 3.75, cacheRead: 0.075, cacheWrite: 0.75),
        .init(pattern: "gemini-3.7-flash", input: 0.75, output: 3.75, cacheRead: 0.075, cacheWrite: 0.75),
        .init(pattern: "gemini-3.6-flash", input: 0.75, output: 3.75, cacheRead: 0.075, cacheWrite: 0.75),
        .init(pattern: "gemini-3.5-flash", input: 0.3, output: 2.5, cacheRead: 0.03, cacheWrite: 0.3),
        .init(pattern: "gemini-3.1-pro", input: 2, output: 12, cacheRead: 0.2, cacheWrite: 2),
        .init(pattern: "gemini-3-1-pro", input: 2, output: 12, cacheRead: 0.2, cacheWrite: 2),
        .init(pattern: "gemini-3-pro", input: 2, output: 12, cacheRead: 0.2, cacheWrite: 2),
        .init(pattern: "gemini-3-flash", input: 0.5, output: 3, cacheRead: 0.05, cacheWrite: 0.5),
        .init(pattern: "gemini-2.5-pro", input: 1.25, output: 10, cacheRead: 0.125),
        .init(pattern: "gemini-2.5-flash", input: 0.3, output: 2.5, cacheRead: 0.03),

        // ── 智谱 GLM ──────────────────────────────────────────────
        .init(pattern: "glm-5.3-flashx", input: 0.37, output: 1.25, cacheRead: 0.075, cacheWrite: 0.37),
        .init(pattern: "glm-5-3-flashx", input: 0.37, output: 1.25, cacheRead: 0.075, cacheWrite: 0.37),
        .init(pattern: "glm-5.3-flash", input: 0.15, output: 0.5, cacheRead: 0.03, cacheWrite: 0.15),
        .init(pattern: "glm-5-3-flash", input: 0.15, output: 0.5, cacheRead: 0.03, cacheWrite: 0.15),
        .init(pattern: "glm-5.3", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4),
        .init(pattern: "glm-5-3", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4),
        .init(pattern: "glm-5.2", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4),
        .init(pattern: "glm-5-2", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4),
        .init(pattern: "glm-5.1", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4),
        .init(pattern: "glm-5-1", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4),
        .init(pattern: "glm-5", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4, note: "estimate: 家族兜底"),
        .init(pattern: "glm-4.7-flash", input: 0, output: 0, cacheRead: 0, cacheWrite: 0, note: "免费"),
        .init(pattern: "glm-4", input: 0.4, output: 1.6, cacheRead: 0.08, note: "estimate"),
        .init(pattern: "glm", input: 1.4, output: 4.4, cacheRead: 0.26, cacheWrite: 1.4, note: "estimate: 家族兜底"),

        // ── DeepSeek（存忙时官价；闲时与周末由 cost(at:) 自动按 5 折计算）──────
        .init(pattern: "deepseek-v4-pro", input: 1.32, output: 3.96, cacheRead: 0.044, cacheWrite: 1.32),
        .init(pattern: "deepseek-v4.1-flash", input: 0.3, output: 1.2, cacheRead: 0.006, cacheWrite: 0.3),
        .init(pattern: "deepseek-v4-flash", input: 0.3, output: 1.2, cacheRead: 0.006, cacheWrite: 0.3),
        .init(pattern: "deepseek-v4", input: 0.3, output: 1.2, cacheRead: 0.006, cacheWrite: 0.3, note: "estimate: 同 v4-flash"),
        .init(pattern: "deepseek-chat", input: 0.28, output: 0.42, cacheRead: 0.028, cacheWrite: 0.28),
        .init(pattern: "deepseek", input: 0.3, output: 1.2, cacheRead: 0.006, cacheWrite: 0.3, note: "estimate: 家族兜底"),

        // ── 通义千问（国际站美元官价）────────────────────────────────
        .init(pattern: "qwen4-max", input: 1.5, output: 4.5, cacheRead: 0.075, cacheWrite: 1.875),
        .init(pattern: "qwen3.8-max", input: 2, output: 6, cacheRead: 0.25, cacheWrite: 2.5),
        .init(pattern: "qwen3.7-max", input: 2, output: 6, cacheRead: 0.25, cacheWrite: 2.5),
        .init(pattern: "qwen3-max", input: 2, output: 6, cacheRead: 0.25, cacheWrite: 2.5, note: "estimate: 同 qwen3.8-max"),
        .init(pattern: "omni-flash", input: 0.114, output: 0.386, cacheRead: 0.0114, cacheWrite: 0.143),
        .init(pattern: "qwen-flash", input: 0.114, output: 0.386, cacheRead: 0.0114, cacheWrite: 0.143),
        .init(pattern: "qwen-plus", input: 0.114, output: 0.286, cacheRead: 0.0114, cacheWrite: 0.143),
        .init(pattern: "qwen", input: 0.4, output: 1.2, cacheRead: 0.06, cacheWrite: 0.4, note: "estimate: 家族兜底"),

        // ── Moonshot Kimi ─────────────────────────────────────────
        .init(pattern: "kimi-k3.1-pro-highspeed", input: 4, output: 20, cacheRead: 0.2, cacheWrite: 4),
        .init(pattern: "kimi-k3.1-pro", input: 2, output: 10, cacheRead: 0.2, cacheWrite: 2),
        .init(pattern: "kimi-k3", input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3),
        .init(pattern: "kimi-k2.7-code", input: 0.95, output: 4, cacheRead: 0.19, cacheWrite: 0.95),
        .init(pattern: "kimi-k2.6", input: 0.95, output: 4, cacheRead: 0.16, cacheWrite: 0.95),
        .init(pattern: "kimi-k2", input: 0.95, output: 4, cacheRead: 0.16, cacheWrite: 0.95, note: "estimate: 同 k2.6"),
        .init(pattern: "kimi", input: 0.95, output: 4, cacheRead: 0.16, cacheWrite: 0.95, note: "estimate: 家族兜底"),

        // ── MiniMax ──────────────────────────────────────────────
        .init(pattern: "minimax-m4", input: 0.8, output: 3.1, cacheRead: 0.05, cacheWrite: 0.8),
        .init(pattern: "minimax-m3.1-flash", input: 0.15, output: 0.6, cacheRead: 0.015, cacheWrite: 0.15),
        .init(pattern: "minimax-m3", input: 0.3, output: 1.2, cacheRead: 0.06, cacheWrite: 0.3),
        .init(pattern: "minimax-m2.7-highspeed", input: 0.6, output: 2.4, cacheRead: 0.06, cacheWrite: 0.375),
        .init(pattern: "minimax-m2.7", input: 0.3, output: 1.2, cacheRead: 0.06, cacheWrite: 0.375),
        .init(pattern: "minimax", input: 0.3, output: 1.2, cacheRead: 0.06, cacheWrite: 0.3, note: "estimate: 家族兜底"),

        // ── 小米 MiMo ────────────────────────────────────────────
        .init(pattern: "mimo-v2.6-pro-ultraspeed", input: 4.35, output: 8.7, cacheRead: 0.036, cacheWrite: 4.35),
        .init(pattern: "mimo-v2.6-pro", input: 0.435, output: 0.87, cacheRead: 0.0036, cacheWrite: 0.435),
        .init(pattern: "mimo-v2.6-flash", input: 0.14, output: 0.28, cacheRead: 0.0028, cacheWrite: 0.14),
        .init(pattern: "mimo-v2.5-pro", input: 1, output: 3, cacheRead: 0.2, cacheWrite: 0),
        .init(pattern: "mimo-v2.5", input: 0.4, output: 2, cacheRead: 0.08, cacheWrite: 0),
        .init(pattern: "mimo", input: 0.4, output: 2, cacheRead: 0.06, cacheWrite: 0.4, note: "estimate: 家族兜底"),

        // ── xAI Grok ─────────────────────────────────────────────
        .init(pattern: "grok-4-fast", input: 0.2, output: 0.5, cacheRead: 0.2, cacheWrite: 0.2),
        .init(pattern: "grok-4.7", input: 2, output: 6, cacheRead: 0.5, cacheWrite: 2),
        .init(pattern: "grok-4.6", input: 2, output: 6, cacheRead: 0.5, cacheWrite: 2),
        .init(pattern: "grok-4.5", input: 2, output: 6, cacheRead: 0.3, cacheWrite: 2),
        .init(pattern: "grok-4", input: 2, output: 6, cacheRead: 0.5, cacheWrite: 2),

        // ── 腾讯混元 ──────────────────────────────────────────────
        .init(pattern: "hy4-preview", input: 0.834, output: 2.501, cacheRead: 0.042, cacheWrite: 0.834),
        .init(pattern: "hy3", input: 0.132, output: 0.528, cacheRead: 0.033, cacheWrite: 0.132),
        .init(pattern: "hunyuan", input: 0.15, output: 0.4, cacheRead: 0.0225, cacheWrite: 0.15, note: "estimate: 家族兜底"),

        // ── 阶跃 Step ─────────────────────────────────────────────
        .init(pattern: "step-5-preview", input: 1, output: 2.7, cacheRead: 0.1, cacheWrite: 1),
        .init(pattern: "step-3.7-flash", input: 0.2, output: 1.15, cacheRead: 0.04, cacheWrite: 0.2),
        .init(pattern: "step-", input: 0.5, output: 2, cacheRead: 0.075, cacheWrite: 0.5, note: "estimate: 家族兜底"),

        // ── Cursor Composer ──────────────────────────────────────
        .init(pattern: "composer-2.5-fast", input: 3, output: 15, cacheRead: 0.5, cacheWrite: 3),
        .init(pattern: "composer-2.5", input: 0.5, output: 2, cacheRead: 0.2, cacheWrite: 0.5),
        .init(pattern: "composer", input: 0.5, output: 2, cacheRead: 0.2, cacheWrite: 0.5, note: "estimate"),

        // ── 豆包 / 方舟（家族兜底）────────────────────────────────
        .init(pattern: "doubao", input: 0.11, output: 0.28, cacheRead: 0.0165, cacheWrite: 0.11, note: "家族兜底"),
        .init(pattern: "ark-", input: 0.11, output: 0.28, cacheRead: 0.0165, cacheWrite: 0.11, note: "家族兜底"),

        // ── 美团 LongCat ─────────────────────────────────────────
        .init(pattern: "longcat", input: 0.3, output: 1.2, cacheRead: 0.006, cacheWrite: 0.3),
    ]
}

/// 在线只读价目目录清单（用于免发版同步新增模型官价）
public struct PricingCatalog: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var catalogVersion: Int
    public var updatedAt: String
    public var prices: [ModelPrice]

    public init(schemaVersion: Int = 1, catalogVersion: Int, updatedAt: String, prices: [ModelPrice]) {
        self.schemaVersion = schemaVersion
        self.catalogVersion = catalogVersion
        self.updatedAt = updatedAt
        self.prices = prices
    }
}
