#if os(macOS)
import Foundation

/// 一条「路径前缀 → 项目」归类规则。
/// 例：`/private/tmp/ledger-` → `记账`：在临时目录（如 QA 隔离工作区）跑的会话也能算回项目。
public struct ProjectPathRule: Codable, Equatable, Sendable {
    public var prefix: String
    public var project: String
    public init(prefix: String, project: String) {
        self.prefix = prefix
        self.project = project
    }
}

/// 用户维护的项目归类规则：`~/Library/Application Support/TokenMeter/project-rules.json`
/// ```json
/// {"version": 1, "rules": [{"prefix": "/private/tmp/ledger-", "project": "记账"}]}
/// ```
/// - 只影响项目归属解析（最长前缀优先）；规则命中的用量会标成「规则归类」。
/// - 规则文件变更后，下一次扫描只重解析临时目录与已按规则归类的缓存条目，不做全量重扫。
public enum ProjectPathRules {
    private struct File: Codable {
        var version: Int?
        var rules: [ProjectPathRule]
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: [ProjectPathRule]?

    public static var fileURL: URL {
        PricingTable.supportDir.appendingPathComponent("project-rules.json")
    }

    /// 读取当前生效的规则（文件缺失或损坏时返回空数组）。
    public static func load() -> [ProjectPathRule] {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let rules = (try? Data(contentsOf: fileURL)).map(parse) ?? []
        cached = rules
        return rules
    }

    /// 丢弃内存缓存并从磁盘重读（扫描开始时调用，让手改的规则文件生效）。
    public static func reload() {
        lock.lock(); cached = nil; lock.unlock()
        _ = load()
    }

    /// 解析规则 JSON（支持 `{rules:[...]}` 或直接数组）；剔除非法/重复条目。
    public static func parse(_ data: Data) -> [ProjectPathRule] {
        if let file = try? JSONDecoder().decode(File.self, from: data) { return valid(file.rules) }
        if let arr = try? JSONDecoder().decode([ProjectPathRule].self, from: data) { return valid(arr) }
        return []
    }

    /// 去掉空/相对路径/非法项目名与重复条目。前缀必须以 "/" 开头，项目名不能是 "-"。
    public static func valid(_ rules: [ProjectPathRule]) -> [ProjectPathRule] {
        var seen = Set<String>()
        var out: [ProjectPathRule] = []
        for r in rules {
            let prefix = r.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            let project = r.project.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty, prefix.hasPrefix("/"), !project.isEmpty, project != "-" else { continue }
            let key = prefix + "\u{0}" + project
            guard seen.insert(key).inserted else { continue }
            out.append(ProjectPathRule(prefix: prefix, project: project))
        }
        return out
    }

    /// 最长前缀优先。`path == prefix` 或以 prefix 开头都算命中（调用方已规范化路径）。
    public static func match(path: String, rules: [ProjectPathRule]) -> ProjectPathRule? {
        var best: ProjectPathRule?
        for r in rules where path == r.prefix || path.hasPrefix(r.prefix) {
            if let b = best {
                if r.prefix.count > b.prefix.count { best = r }
            } else {
                best = r
            }
        }
        return best
    }

    public static func match(path: String) -> ProjectPathRule? {
        match(path: path, rules: load())
    }

    /// 规则集签名（跨启动稳定）：排序后的「前缀→项目」串。用来判断规则是否变化。
    public static func signature() -> String {
        load().map { $0.prefix + "\u{1f}" + $0.project }.sorted().joined(separator: "\n")
    }

    /// 保存规则文件（校验后落盘并刷新内存缓存）。返回是否成功。
    @discardableResult
    public static func save(_ rules: [ProjectPathRule]) -> Bool {
        let clean = valid(rules)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(File(version: 1, rules: clean)) else { return false }
        do {
            try FileManager.default.createDirectory(at: PricingTable.supportDir, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch { return false }
        lock.lock(); cached = clean; lock.unlock()
        return true
    }
}
#endif
