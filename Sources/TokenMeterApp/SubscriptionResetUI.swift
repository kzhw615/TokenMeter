#if os(macOS)
import Foundation
import TokenMeterCore

/// 订阅重置时间在设置界面里的转换与显示助手。
enum SubscriptionResetUI {
    /// DatePicker 显示下一次重置时刻（始终在当前时间之后）。
    static func nextResetDate(for anchor: SubscriptionResetAnchor, now: Date = Date()) -> Date {
        SubscriptionAccounting.currentCycle(anchor: anchor, now: now).endAt
    }

    /// DatePicker 选中的日期时间 → 按月重复的重置锚点（日/时/分）。
    static func anchor(from date: Date) -> SubscriptionResetAnchor {
        SubscriptionResetAnchor.from(date)
    }

    static func countdown(until date: Date, now: Date = Date()) -> String {
        QuotaText.relativeDuration(max(0, date.timeIntervalSince(now)))
    }

    static func resetLabel(_ cycle: SubscriptionCycle) -> String {
        if cycle.hasTimeOfDay {
            return L10n.isEnglish
                ? "Monthly on day \(cycle.anchorDay) at \(cycle.timeText)"
                : "每月 \(cycle.anchorDay) 日 \(cycle.timeText)"
        }
        return L10n.isEnglish ? "Monthly on day \(cycle.anchorDay)" : "每月 \(cycle.anchorDay) 日"
    }
}
#endif
