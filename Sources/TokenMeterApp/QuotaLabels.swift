#if os(macOS)
import Foundation
import TokenMeterCore

/// 订阅额度在界面 / 终端里的本地化文案与时间格式。
enum QuotaText {
    static func groupTitle(_ g: QuotaGroup) -> String {
        switch g.id {
        case "gemini": return L10n.t("Gemini 模型")
        case "thirdParty": return L10n.t("Claude 与 GPT 模型")
        default: return g.title
        }
    }

    static func windowTitle(_ w: QuotaWindow) -> String {
        switch w.kind {
        case .weekly: return L10n.t("每周额度")
        case .fiveHour: return L10n.t("5 小时额度")
        case .daily: return L10n.t("每日额度")
        case .hourly: return L10n.t("每小时额度")
        case .other:
            guard let m = w.windowMinutes, m > 0 else { return L10n.t("额度") }
            if L10n.isEnglish {
                if m % 1440 == 0 { return "\(m / 1440)-day limit" }
                if m % 60 == 0 { return "\(m / 60)-hour limit" }
                return "\(m)-min limit"
            }
            if m % 1440 == 0 { return "\(m / 1440) 天额度" }
            if m % 60 == 0 { return "\(m / 60) 小时额度" }
            return "\(m) 分钟额度"
        }
    }

    static func remainingText(_ percent: Double?) -> String {
        guard let p = percent else { return L10n.t("额度未知") }
        if L10n.isEnglish { return "\(Int(p.rounded()))% left" }
        return "剩余 \(Int(p.rounded()))%"
    }

    private static func dateFormatter(now: Date, reset: Date) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale.current
        f.timeZone = .current
        let cal = Calendar.current
        let sameYear = cal.component(.year, from: now) == cal.component(.year, from: reset)
        f.dateFormat = sameYear ? "MM-dd HH:mm" : "yyyy-MM-dd HH:mm"
        return f
    }

    /// 重置行的文字：日期 + 本地时间 + 相对倒计时；没有重置时间时按是否用满区分「尚未使用 / 未知」。
    static func resetLine(_ resetAt: Date?, remaining: Double?, now: Date = Date()) -> String {
        if let reset = resetAt {
            if reset <= now { return L10n.t("已到重置时间，等待刷新") }
            let ds = dateFormatter(now: now, reset: reset).string(from: reset)
            let rel = relativeDuration(reset.timeIntervalSince(now))
            if L10n.isEnglish { return "Resets \(ds) · in \(rel)" }
            return "重置 \(ds) · \(rel)后"
        }
        if let r = remaining, r >= 99.5 { return L10n.t("尚未使用") }
        return L10n.t("重置时间未知")
    }

    static func relativeDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return L10n.isEnglish ? "<1m" : "不到 1 分钟" }
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        if L10n.isEnglish {
            if days > 0 { return "\(days)d \(hours)h" }
            if hours > 0 { return "\(hours)h \(mins)m" }
            return "\(mins)m"
        }
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(mins) 分钟" }
        return "\(mins) 分钟"
    }

    static func updatedText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale.current
        f.timeZone = .current
        f.dateFormat = "HH:mm"
        return L10n.t("更新于") + " " + f.string(from: date)
    }

    /// 悬停说明：完整额度信息（剩余 / 已用 / 重置时间）。
    static func help(window: QuotaWindow, resetLine: String, now: Date = Date()) -> String {
        var parts: [String] = [windowTitle(window)]
        if let r = window.remainingPercent {
            parts.append(L10n.t("剩余") + " \(Int(r.rounded()))%")
            if let u = window.usedPercent {
                parts.append(L10n.t("已用") + " \(Int(u.rounded()))%")
            }
        }
        if let reset = window.resetAt {
            let ds = dateFormatter(now: now, reset: reset).string(from: reset)
            if L10n.isEnglish {
                parts.append(reset <= now ? "Reset time reached" : "Resets \(ds) (in \(relativeDuration(reset.timeIntervalSince(now))))")
            } else {
                parts.append(reset <= now ? "已到重置时间" : "将于 \(ds) 重置（\(relativeDuration(reset.timeIntervalSince(now)))后）")
            }
        } else {
            parts.append(resetLine)
        }
        return parts.joined(separator: " · ")
    }
}
#endif
