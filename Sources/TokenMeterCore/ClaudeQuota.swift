#if os(macOS)
import Foundation
import Darwin

/// Claude Code 2.1.80+ 通过 statusLine 的 stdin 提供订阅限额。
/// 只保留两个窗口的数字，忽略会话、项目、提示词、网关预算等其余字段。
public enum ClaudeQuota {
    public static let changed = Notification.Name("local.tokenmeter.claude-quota-changed")
    public static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter/claude-quota-v1.json")
    }

    /// 每次从 App 接入时生成一个新标记。旧会话迟到的回调不能在断开后重新写入，
    /// 也不需要在每次状态栏刷新时读取 Claude 的完整设置。
    public static var connectionURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter/claude-statusline-id")
    }

    static func withConnectionLock<T>(_ file: URL, _ work: () throws -> T) throws -> T {
        let fd = open(file.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ClaudeStatusLine.Failure.write }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw ClaudeStatusLine.Failure.changed }
        return try work()
    }

    public static func receiveConnected(_ data: Data, id: UUID, at now: Date = Date(),
                                        url: URL = cacheURL, connection: URL = connectionURL) throws -> Bool {
        try withConnectionLock(connection) {
            guard (try? Data(contentsOf: connection)) == Data(id.uuidString.utf8) else { return false }
            return try receive(data, at: now, url: url)
        }
    }

    private struct Window: Codable {
        let used_percentage: Double
        let resets_at: Double?

        func value(_ kind: QuotaWindowKind, at now: Date, observed: Date) -> QuotaWindow? {
            guard (0...100).contains(used_percentage) else { return nil }
            let reset = resets_at.map(Date.init(timeIntervalSince1970:))
            if let reset {
                // 文档规定为 Unix 秒。丢弃毫秒、异常未来时间以及已到期的窗口。
                let limit: TimeInterval = kind == .fiveHour ? 5 * 3600 : 7 * 86400
                guard reset > now, reset.timeIntervalSince(observed) <= limit + 300 else { return nil }
            } else if now.timeIntervalSince(observed) > 300 {
                return nil
            }
            return QuotaWindow(id: kind == .fiveHour ? "five_hour" : "seven_day", kind: kind,
                               windowMinutes: kind == .fiveHour ? 300 : 10080,
                               remainingPercent: 100 - used_percentage, usedPercent: used_percentage,
                               resetAt: reset)
        }
    }

    private struct Limits: Codable {
        let five_hour: Window?
        let seven_day: Window?

        enum CodingKeys: String, CodingKey { case five_hour, seven_day }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            five_hour = try? c.decode(Window.self, forKey: .five_hour)
            seven_day = try? c.decode(Window.self, forKey: .seven_day)
        }
    }

    private struct Input: Decodable { let rate_limits: Limits? }
    private struct Snapshot: Codable {
        let observed: Date
        let limits: Limits

        func windows(at now: Date) -> [QuotaWindow] {
            guard observed.timeIntervalSince(now) < 60 else { return [] }
            return [limits.five_hour?.value(.fiveHour, at: now, observed: observed),
                    limits.seven_day?.value(.weekly, at: now, observed: observed)].compactMap { $0 }
        }
    }

    /// 仅由用户接入的状态栏命令调用。没有额度时不把前一个账号的读数继续显示。
    @discardableResult
    public static func receive(_ data: Data, at now: Date = Date(), url: URL = cacheURL) throws -> Bool {
        let input = try JSONDecoder().decode(Input.self, from: data)
        if let limits = input.rate_limits {
            let snapshot = Snapshot(observed: now, limits: limits)
            if !snapshot.windows(at: now).isEmpty {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
                return true
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        try FileManager.default.removeItem(at: url)
        return true
    }

    public static func read(at now: Date = Date(), url: URL = cacheURL) -> ProviderQuota {
        var result = ProviderQuota(providerID: SubscriptionQuota.claudeProviderID, displayName: "Claude Code",
                                   status: .unavailable, updatedAt: now)
        result.message = "请在「订阅额度 → 显示」中接入 Claude Code，再正常使用一次订阅账号。"
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return result }
        let windows = snapshot.windows(at: now)
        guard !windows.isEmpty else {
            result.message = "Claude Code 上次额度已过期，等待下次会话回复。"
            return result
        }
        result.status = .ok
        result.updatedAt = snapshot.observed
        result.message = nil
        result.groups = [QuotaGroup(id: "claude", title: result.displayName, windows: windows)]
        return result
    }
}
#endif
