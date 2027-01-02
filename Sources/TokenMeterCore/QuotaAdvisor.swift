#if os(macOS)
import Foundation

/// 额度窗口的使用节奏：
/// - underused：按当前线性速度，到重置时还会有较多额度剩下（可能用不完）
/// - balanced：消耗速度与窗口时间大致匹配
/// - tight：按当前速度可能提前用完
/// - unknown：周期刚开始、缺少重置时间/窗口时长，或额度已用完
public enum QuotaPace: String, Codable, Sendable {
    case underused, balanced, tight, unknown
}

/// 单个额度窗口的节奏建议。只描述额度窗口，不包含任何账号或凭据信息。
public struct QuotaAdvice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let providerID: String
    public let providerName: String
    public let groupID: String
    public let groupTitle: String
    public let window: QuotaWindow
    public let durationMinutes: Int
    /// 窗口剩余时间占整个窗口的比例（0...1）；例如最后 1 小时 / 5 小时 = 0.2
    public let timeRemainingFraction: Double
    /// 窗口已经过去的比例（0...1）
    public let elapsedFraction: Double
    /// 按当前消耗速度线性外推，到重置时预计还剩的百分比（0...100）；周期过早时为 nil
    public let projectedRemainingPercent: Double?
    public let pace: QuotaPace
    /// 已进入窗口最后 20%
    public let expiresSoon: Bool
    /// 即将重置且剩余额度仍较多，存在用不完的风险
    public let unusedRisk: Bool

    /// 同一窗口同一个重置周期只提醒一次
    public var alertKey: String {
        let epoch = Int((window.resetAt ?? .distantPast).timeIntervalSince1970)
        return "quotaAdvisorAlert-\(providerID)-\(groupID)-\(window.id)-\(epoch)"
    }

    public init(id: String, providerID: String, providerName: String, groupID: String, groupTitle: String,
                window: QuotaWindow, durationMinutes: Int, timeRemainingFraction: Double,
                elapsedFraction: Double, projectedRemainingPercent: Double?, pace: QuotaPace,
                expiresSoon: Bool, unusedRisk: Bool) {
        self.id = id
        self.providerID = providerID
        self.providerName = providerName
        self.groupID = groupID
        self.groupTitle = groupTitle
        self.window = window
        self.durationMinutes = durationMinutes
        self.timeRemainingFraction = timeRemainingFraction
        self.elapsedFraction = elapsedFraction
        self.projectedRemainingPercent = projectedRemainingPercent
        self.pace = pace
        self.expiresSoon = expiresSoon
        self.unusedRisk = unusedRisk
    }
}

public enum QuotaAdvisor {
    /// 窗口最后 20% 视为「即将重置」
    public static let expiryWindowFraction: Double = 0.20
    /// 即将重置时剩余额度达到这个百分比，视为有浪费风险
    public static let unusedRiskRemainingPercent: Double = 40
    /// 预计到重置时还会剩下的百分比下限，进一步确认「用不完」
    public static let unusedRiskProjectedRemaining: Double = 30
    /// 周期开始 10% 以内不做外推，避免把刚重置后的正常使用误判成偏快/偏慢
    public static let minimumElapsedFraction: Double = 0.10
    /// 预计剩余 >= 40% 视为可能用不完
    public static let underusedProjectedRemaining: Double = 40
    /// 预计剩余 <= 5% 视为可能提前用完
    public static let tightProjectedRemaining: Double = 5

    /// 额度窗口的时长。优先使用接口给出的 windowMinutes；缺少时按周期类型取常规时长。
    /// 月度账单周期没有统一天数，按 30 天做节奏估算（仅用于外推，不影响剩余百分比展示）。
    public static func durationMinutes(for window: QuotaWindow) -> Int? {
        if let minutes = window.windowMinutes, minutes > 0 { return minutes }
        switch window.kind {
        case .fiveHour: return 300
        case .weekly: return 10_080
        case .daily: return 1_440
        case .hourly: return 60
        case .monthly: return 43_200
        case .other: return nil
        }
    }

    public static func advice(for providers: [ProviderQuota], now: Date = Date()) -> [QuotaAdvice] {
        providers.flatMap { advice(for: $0, now: now) }
    }

    public static func advice(for provider: ProviderQuota, now: Date = Date()) -> [QuotaAdvice] {
        guard provider.status == .ok else { return [] }
        var out: [QuotaAdvice] = []
        for group in provider.groups {
            for window in group.windows {
                if let item = advice(providerID: provider.providerID, providerName: provider.displayName,
                                     groupID: group.id, groupTitle: group.title,
                                     window: window, now: now) {
                    out.append(item)
                }
            }
        }
        return out
    }

    /// 即将重置、且存在用不完风险的窗口，最早重置的排前面。
    public static func unusedRisks(for providers: [ProviderQuota], now: Date = Date()) -> [QuotaAdvice] {
        advice(for: providers, now: now)
            .filter(\.unusedRisk)
            .sorted { a, b in
                let ra = a.window.resetAt ?? .distantFuture
                let rb = b.window.resetAt ?? .distantFuture
                if ra != rb { return ra < rb }
                return a.id < b.id
            }
    }

    public static func advice(providerID: String, providerName: String,
                              groupID: String, groupTitle: String,
                              window: QuotaWindow, now: Date = Date()) -> QuotaAdvice? {
        guard let remaining = window.remainingPercent, remaining.isFinite,
              let reset = window.resetAt else { return nil }
        // 重置时间已过：等新一轮读数，不能拿旧窗口做外推
        guard reset > now else { return nil }
        guard let minutes = durationMinutes(for: window), minutes > 0 else { return nil }
        let duration = Double(minutes) * 60
        let secondsLeft = reset.timeIntervalSince(now)
        let timeRemaining = min(1, max(0, secondsLeft / duration))
        let elapsed = 1 - timeRemaining
        let rem = min(100, max(0, remaining))
        let used = 100 - rem

        var pace: QuotaPace = .unknown
        var projected: Double?
        if elapsed >= minimumElapsedFraction, rem > 0 {
            // 线性外推：按当前平均使用速度，到重置时还能剩多少
            let projectedUsed = (used / 100) / elapsed
            let value = max(0, min(100, (1 - projectedUsed) * 100))
            projected = value
            if value <= tightProjectedRemaining {
                pace = .tight
            } else if value >= underusedProjectedRemaining {
                pace = .underused
            } else {
                pace = .balanced
            }
        } else if rem <= 0 {
            projected = 0
        }

        let expiresSoon = timeRemaining <= expiryWindowFraction
        let unusedRisk = expiresSoon && rem >= unusedRiskRemainingPercent && (projected ?? 0) >= unusedRiskProjectedRemaining
        return QuotaAdvice(
            id: "\(providerID).\(groupID).\(window.id)",
            providerID: providerID, providerName: providerName,
            groupID: groupID, groupTitle: groupTitle,
            window: window, durationMinutes: minutes,
            timeRemainingFraction: timeRemaining, elapsedFraction: elapsed,
            projectedRemainingPercent: projected, pace: pace,
            expiresSoon: expiresSoon, unusedRisk: unusedRisk)
    }
}
#endif
