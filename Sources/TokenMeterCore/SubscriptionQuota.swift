#if os(macOS)
import Foundation
import Darwin

/// 订阅型 Agent 的额度窗口类型（周 / 5 小时 / 日 / 小时等）。
public enum QuotaWindowKind: String, Codable, Sendable {
    case fiveHour, weekly, monthly, daily, hourly, other
}

/// 一个额度窗口：剩余百分比、已用百分比、重置时间。
public struct QuotaWindow: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: QuotaWindowKind
    public var windowMinutes: Int?
    public var remainingPercent: Double?
    public var usedPercent: Double?
    public var resetAt: Date?

    public init(id: String, kind: QuotaWindowKind, windowMinutes: Int? = nil,
                remainingPercent: Double? = nil, usedPercent: Double? = nil, resetAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.windowMinutes = windowMinutes
        self.remainingPercent = remainingPercent
        self.usedPercent = usedPercent
        self.resetAt = resetAt
    }
}

/// 一组共享额度的模型（如 Antigravity 的 Gemini 组 / Claude 与 GPT 组）。
public struct QuotaGroup: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var note: String?
    public var windows: [QuotaWindow]

    public init(id: String, title: String, note: String? = nil, windows: [QuotaWindow]) {
        self.id = id
        self.title = title
        self.note = note
        self.windows = windows
    }
}

public enum QuotaStatus: String, Codable, Sendable {
    case ok, needsLogin, unavailable, failed
}

/// 单个订阅服务的额度快照。
/// 仅保存展示所需的额度结果，不保存任何 token、邮箱或账号标识。
public struct ProviderQuota: Codable, Sendable, Equatable, Identifiable {
    public var id: String { providerID }
    public var providerID: String
    public var displayName: String
    public var plan: String?
    public var status: QuotaStatus
    /// 未登录 / 不可用 / 读取失败时的说明
    public var message: String?
    /// 保留上次成功数据时，本次刷新失败的提示
    public var warning: String?
    public var groups: [QuotaGroup]
    public var updatedAt: Date

    public init(providerID: String, displayName: String, plan: String? = nil, status: QuotaStatus = .ok,
                message: String? = nil, warning: String? = nil, groups: [QuotaGroup] = [], updatedAt: Date = Date()) {
        self.providerID = providerID
        self.displayName = displayName
        self.plan = plan
        self.status = status
        self.message = message
        self.warning = warning
        self.groups = groups
        self.updatedAt = updatedAt
    }
}

/// 订阅额度查询：
/// - **Codex**：读本机 `~/.codex/auth.json` 的 ChatGPT 登录态，直连官方
///   `GET https://chatgpt.com/backend-api/wham/usage`（只带 Bearer / account id，不落盘）。
/// - **Antigravity**：后台调用官方 CLI `agy usage --json` 并解析分组（Gemini / Claude 与 GPT 的
///   周额度与 5 小时额度）。`agy` 自己负责 OAuth 与刷新；查询约 10 秒，应低频后台调用并缓存。
/// - **OpenCode Go**：通过官方 CLI 获取当前工作区的 5 小时、每周和每月额度。
/// - **Claude Code**：用户选择接入后，读取 statusLine 最近一次提供的限额。
/// - **Copilot CLI**：通过官方 CLI 的 account.getQuota 读取当前账号的额度。
/// 所有查询都只发生在用户本机，结果不包含登录凭据。
public enum SubscriptionQuota {
    public static let codexProviderID = "codex"
    public static let antigravityProviderID = "antigravity"
    public static let openCodeGoProviderID = "opencode-go"
    public static let claudeProviderID = "claude-code"
    public static let copilotProviderID = "copilot-cli"
    /// 面板与 CLI 的展示顺序
    public static let providerOrder = [codexProviderID, antigravityProviderID, openCodeGoProviderID,
                                       claudeProviderID, copilotProviderID]
    static let codexUsageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    // MARK: - Codex

    struct CodexAuthFile: Decodable {
        struct Tokens: Decodable {
            let access_token: String?
            let refresh_token: String?
            let account_id: String?
        }
        let auth_mode: String?
        let tokens: Tokens?
    }

    /// 读取本地 Codex 登录态并查询 ChatGPT 订阅额度。
    public static func fetchCodex(now: Date = Date()) -> ProviderQuota {
        var out = ProviderQuota(providerID: codexProviderID, displayName: "Codex", updatedAt: now)
        let path = SourcePaths.expand("~/.codex/auth.json")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let auth = try? JSONDecoder().decode(CodexAuthFile.self, from: data) else {
            out.status = .needsLogin
            out.message = "未检测到 Codex 登录（先运行 codex login）"
            return out
        }
        if let mode = auth.auth_mode?.lowercased(), mode != "chatgpt",
           auth.tokens?.access_token?.isEmpty ?? true {
            out.status = .unavailable
            out.message = "当前 Codex 不是 ChatGPT 订阅登录，没有可查询的订阅额度"
            return out
        }
        guard let token = auth.tokens?.access_token, !token.isEmpty else {
            out.status = .needsLogin
            out.message = "未检测到 Codex 登录（先运行 codex login）"
            return out
        }

        var req = URLRequest(url: codexUsageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = "GET"
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let account = auth.tokens?.account_id, !account.isEmpty {
            req.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // 与 Codex CLI 相同的客户端标识，官方额度接口据此返回对应格式。
        req.setValue("codex_cli_rs/0.180.0", forHTTPHeaderField: "User-Agent")

        switch httpSync(req, timeout: 24) {
        case .failure(let reason):
            out.status = .failed
            out.message = "Codex 额度读取失败：\(reason)"
            return out
        case .response(let code, let body):
            if code == 401 || code == 403 {
                out.status = .needsLogin
                out.message = "Codex 登录已过期，请打开 Codex 使用一次以刷新登录状态"
                return out
            }
            guard (200..<300).contains(code) else {
                out.status = .failed
                out.message = "Codex 额度读取失败（HTTP \(code)）"
                return out
            }
            do {
                var parsed = try parseCodex(body, now: now)
                if parsed.groups.isEmpty {
                    parsed.message = "订阅接口没有返回额度窗口"
                }
                return parsed
            } catch {
                out.status = .failed
                out.message = "Codex 额度数据解析失败"
                return out
            }
        }
    }

    /// 解析官方 `wham/usage` 响应。`primary_window` / `secondary_window` 里的
    /// `used_percent` 是已用百分比，`limit_window_seconds` 决定窗口类型，`reset_at` 是重置时间。
    public static func parseCodex(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        struct Usage: Decodable {
            struct Window: Decodable {
                let used_percent: Double?
                let limit_window_seconds: Int?
                let reset_after_seconds: Int?
                let reset_at: Double?
            }
            struct RateLimit: Decodable {
                let allowed: Bool?
                let limit_reached: Bool?
                let primary_window: Window?
                let secondary_window: Window?
            }
            struct Credits: Decodable {
                let has_credits: Bool?
                let unlimited: Bool?
                let balance: String?
            }
            let plan_type: String?
            let rate_limit: RateLimit?
            let credits: Credits?
        }
        let u = try JSONDecoder().decode(Usage.self, from: data)
        func makeWindow(_ id: String, _ w: Usage.Window?) -> QuotaWindow? {
            guard let w, let used = w.used_percent, used.isFinite else { return nil }
            let pct = min(100, max(0, used))
            let seconds = w.limit_window_seconds
            let minutes = seconds.map { max(1, $0 / 60) }
            var kind: QuotaWindowKind = .other
            if let seconds {
                switch seconds {
                case 18000: kind = .fiveHour
                case 604800: kind = .weekly
                case 86400: kind = .daily
                case 3600: kind = .hourly
                default: break
                }
            }
            var reset: Date?
            if let at = w.reset_at, at > 0 {
                reset = Date(timeIntervalSince1970: at)
            } else if let after = w.reset_after_seconds, after > 0 {
                reset = now.addingTimeInterval(TimeInterval(after))
            }
            return QuotaWindow(id: id, kind: kind, windowMinutes: minutes,
                               remainingPercent: 100 - pct, usedPercent: pct, resetAt: reset)
        }
        let windows = [makeWindow("primary", u.rate_limit?.primary_window),
                       makeWindow("secondary", u.rate_limit?.secondary_window)].compactMap { $0 }
        var note: String?
        if let c = u.credits {
            if c.unlimited == true {
                note = "Credits 额度不限量"
            } else if c.has_credits == true, let balance = c.balance, !balance.isEmpty, balance != "0" {
                note = "Credits 余额 " + balance
            }
        }
        let groups = windows.isEmpty ? [] : [QuotaGroup(id: "codex", title: "Codex", note: note, windows: windows)]
        return ProviderQuota(providerID: codexProviderID, displayName: "Codex",
                             plan: planLabel(u.plan_type), status: .ok, groups: groups, updatedAt: now)
    }

    static func planLabel(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "prolite": return "Pro Lite"
        case "pro": return "Pro"
        case "plus": return "Plus"
        case "free": return "Free"
        case "team": return "Team"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        default: return raw
        }
    }

    // MARK: - Antigravity

    /// 找 `agy`（Antigravity CLI）可执行文件。GUI App 的 PATH 很短，所以优先看安装目录。
    /// 只看家目录 `~/.local/bin/agy` 与 Homebrew 标准路径，避免隔离 HOME 测试误用真实登录态。
    public static func agyExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let candidates = [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 调 `agy usage --json` 并解析。`agy` 实测启动约 10 秒，调用方应后台执行并缓存结果。
    public static func fetchAntigravity(now: Date = Date(), executable: String? = nil,
                                        timeout: TimeInterval = 45) -> ProviderQuota {
        var out = ProviderQuota(providerID: antigravityProviderID, displayName: "Antigravity", updatedAt: now)
        guard let exe = executable ?? agyExecutable() else {
            out.status = .unavailable
            out.message = "未检测到 Antigravity CLI（agy），请先安装并登录"
            return out
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["usage", "--json"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in sem.signal() }
        do {
            try process.run()
        } catch {
            out.status = .failed
            out.message = "无法启动 Antigravity CLI（agy）"
            return out
        }
        let data: Data
        do {
            // 包括 CLI 可能附加的诊断前缀，限制异常输出的内存占用。
            data = try QuotaCommandOutput.collect(outPipe, done: sem, timeout: timeout, limit: 8 * 1_048_576)
        } catch {
            if process.isRunning {
                process.terminate()
                if sem.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            out.status = .failed
            if case QuotaCommandOutput.Failure.timeout = error {
                out.message = "Antigravity 额度读取超时"
            } else {
                out.message = "Antigravity 额度读取失败"
            }
            return out
        }
        guard process.terminationStatus == 0 else {
            // 非零退出时看 stdout 有没有可读的 JSON 错误说明
            if let parsed = try? parseAntigravity(data, now: now), parsed.status != .ok {
                var p = parsed; p.updatedAt = now; return p
            }
            out.status = .failed
            out.message = "Antigravity 额度读取失败（agy 退出码 \(process.terminationStatus)）"
            return out
        }
        do {
            return try parseAntigravity(data, now: now)
        } catch {
            out.status = .failed
            out.message = "Antigravity 额度数据解析失败"
            return out
        }
    }

    /// 解析 `agy usage --json`：`command.data.groups[].buckets[]` 带 `remaining_fraction`、`window`、`reset_time`。
    public static func parseAntigravity(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        struct Envelope: Decodable {
            struct Command: Decodable {
                struct DataPart: Decodable {
                    struct Group: Decodable {
                        struct Bucket: Decodable {
                            let id: String?
                            let name: String?
                            let description: String?
                            let window: String?
                            let remaining_fraction: Double?
                            let reset_time: String?
                        }
                        let name: String?
                        let description: String?
                        let buckets: [Bucket]?
                    }
                    let groups: [Group]?
                    let description: String?
                }
                let name: String?
                let data: DataPart?
            }
            let status: String?
            let response: String?
            let command: Command?
        }
        let decoder = JSONDecoder()
        let env: Envelope
        do {
            env = try decoder.decode(Envelope.self, from: data)
        } catch {
            // stdout 若混进日志，取首尾花括号再试一次
            guard let text = String(data: data, encoding: .utf8),
                  let l = text.firstIndex(of: "{"), let r = text.lastIndex(of: "}"), l < r,
                  let recovered = try? decoder.decode(Envelope.self, from: Data(text[l...r].utf8)) else { throw error }
            env = recovered
        }
        let iso = ISO8601DateFormatter()
        if let status = env.status, status != "SUCCESS" {
            let text = (env.response ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            var out = ProviderQuota(providerID: antigravityProviderID, displayName: "Antigravity", updatedAt: now)
            if lower.contains("login") || lower.contains("sign in") || lower.contains("log in") || lower.contains("auth") {
                out.status = .needsLogin
                out.message = "Antigravity 未登录，请先在终端运行 agy login"
            } else {
                out.status = .failed
                out.message = text.isEmpty ? "Antigravity 额度读取失败" : "Antigravity 额度读取失败：" + String(text.prefix(120))
            }
            return out
        }
        var groups: [QuotaGroup] = []
        for g in env.command?.data?.groups ?? [] {
            let name = (g.name ?? "额度").trimmingCharacters(in: .whitespaces)
            let gid: String
            let lower = name.lowercased()
            if lower.contains("gemini") { gid = "gemini" }
            else if lower.contains("claude") || lower.contains("gpt") { gid = "thirdParty" }
            else { gid = lower.replacingOccurrences(of: " ", with: "-") }
            var windows: [QuotaWindow] = []
            for b in g.buckets ?? [] {
                guard let fraction = b.remaining_fraction, fraction.isFinite else { continue }
                let rem = min(100, max(0, fraction * 100))
                let w = (b.window ?? "").lowercased()
                var kind: QuotaWindowKind = .other
                var minutes: Int?
                switch w {
                case "weekly": kind = .weekly; minutes = 10080
                case "5h", "five_hour", "five-hour", "5-hour": kind = .fiveHour; minutes = 300
                case "daily", "day": kind = .daily; minutes = 1440
                case "hourly", "hour", "1h": kind = .hourly; minutes = 60
                default: break
                }
                var reset: Date?
                if let rt = b.reset_time, !rt.isEmpty { reset = iso.date(from: rt) }
                windows.append(QuotaWindow(id: b.id ?? "\(gid)-\(windows.count)", kind: kind,
                                           windowMinutes: minutes, remainingPercent: rem, usedPercent: 100 - rem,
                                           resetAt: reset))
            }
            if !windows.isEmpty {
                groups.append(QuotaGroup(id: gid, title: name, note: g.description, windows: windows))
            }
        }
        return ProviderQuota(providerID: antigravityProviderID, displayName: "Antigravity",
                             plan: nil, status: .ok, groups: groups, updatedAt: now)
    }

    // MARK: - 汇总

    /// App 在后台分开查询，CLI 按相同的来源和顺序汇总。
    public static func fetch(_ id: String, now: Date = Date()) -> ProviderQuota {
        switch id {
        case codexProviderID: return fetchCodex(now: now)
        case antigravityProviderID: return fetchAntigravity(now: now)
        case openCodeGoProviderID: return fetchOpenCodeGo(now: now)
        case claudeProviderID: return ClaudeQuota.read(at: now)
        case copilotProviderID: return fetchCopilot(now: now)
        default: return ProviderQuota(providerID: id, displayName: id, status: .unavailable, updatedAt: now)
        }
    }

    public static func fetchAll(now: Date = Date()) -> [ProviderQuota] {
        providerOrder.map { fetch($0, now: now) }
    }

    // MARK: - 同步 HTTP

    enum HTTPResult {
        case response(Int, Data)
        case failure(String)
    }

    private final class HTTPBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: HTTPResult?
        func set(_ r: HTTPResult) { lock.lock(); value = r; lock.unlock() }
        func get() -> HTTPResult? { lock.lock(); defer { lock.unlock() }; return value }
    }

    static func httpSync(_ request: URLRequest, timeout: TimeInterval) -> HTTPResult {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = min(request.timeoutInterval > 0 ? request.timeoutInterval : 20, timeout)
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let box = HTTPBox()
        let sem = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let error {
                box.set(.failure(error.localizedDescription))
            } else if let http = response as? HTTPURLResponse, let data {
                box.set(.response(http.statusCode, data))
            } else {
                box.set(.failure("无响应"))
            }
            sem.signal()
        }.resume()
        if sem.wait(timeout: .now() + timeout) == .timedOut { return .failure("请求超时") }
        return box.get() ?? .failure("无响应")
    }
}
#endif
