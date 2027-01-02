#if os(macOS)
import Foundation
import TokenMeterCore

/// 订阅额度在界面 / 终端里的本地化文案与时间格式。
enum QuotaText {
    /// 接口可能改变分组顺序。摘要、环和明细固定从 Gemini 开始。
    static func orderedGroups(_ provider: ProviderQuota) -> [QuotaGroup] {
        let groups = provider.groups.filter { !$0.windows.isEmpty }
        guard provider.id == SubscriptionQuota.antigravityProviderID else { return groups }
        let order = ["gemini", "thirdParty"]
        return groups.sorted { (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count) }
    }

    static func heading(_ group: QuotaGroup, provider: ProviderQuota, position: Int) -> String? {
        let count = provider.groups.filter { !$0.windows.isEmpty }.count
        if count == 2 {
            return L10n.t(position == 0 ? "左环" : "右环") + " · " + groupTitle(group)
        }
        return provider.id == SubscriptionQuota.antigravityProviderID || count > 1 ? groupTitle(group) : nil
    }

    static func groupTitle(_ g: QuotaGroup) -> String {
        groupTitle(id: g.id, fallback: g.title)
    }

    static func groupTitle(id: String, fallback: String) -> String {
        switch id {
        case "gemini": return L10n.t("Gemini 模型")
        case "thirdParty": return L10n.t("Claude 与 GPT 模型")
        default: return fallback
        }
    }

    static func windowTitle(_ w: QuotaWindow) -> String {
        switch w.kind {
        case .weekly: return L10n.t("每周额度")
        case .monthly: return L10n.t("每月额度")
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

    private static func percentage(_ p: Double) -> String {
        if p > 0 && p < 1 { return "<1%" }
        if p > 99 && p < 100 { return ">99%" }
        return "\(Int(p.rounded()))%"
    }

    static func remainingText(_ percent: Double?, compact: Bool = false) -> String {
        guard let p = percent, p.isFinite else { return compact ? "—" : L10n.t("额度未知") }
        if compact { return percentage(p) }
        return L10n.isEnglish ? "\(percentage(p)) left" : "剩余 \(percentage(p))"
    }

    static func summaryHelp(_ provider: ProviderQuota, quota: DockQuota?, now: Date = Date()) -> String {
        guard let quota else {
            if provider.status != .ok { return L10n.t(provider.message ?? "暂时无法读取额度") }
            return L10n.t(provider.groups.allSatisfy { $0.windows.isEmpty } ? "订阅接口没有返回额度窗口" : "额度未知")
        }
        var lines: [String] = []
        let advices = QuotaAdvisor.advice(for: provider, now: now)
        for limit in quota.limits {
            lines.append([limit.heading, windowTitle(limit.window), remainingText(limit.percent)]
                .compactMap { $0 }.joined(separator: " · "))
            lines.append(resetLine(limit.window.resetAt, remaining: limit.percent, now: now))
            if let advice = advices.first(where: { $0.window == limit.window }),
               let line = advisorLine(advice) {
                lines.append(line)
            }
        }
        if quota.isHistorical(at: now) {
            let message = L10n.t(quota.refreshFailed ? "刷新失败，显示上次结果" : "上次结果")
            lines.append(message + " · " + updatedText(quota.updatedAt, now: now))
        }
        return lines.joined(separator: "\n")
    }

    /// 额度节奏一句话建议（面板明细 / 悬浮提示共用）。周期过早或额度已用完时返回 nil。
    static func advisorLine(_ advice: QuotaAdvice) -> String? {
        guard advice.pace != .unknown else { return nil }
        let projected = advice.projectedRemainingPercent.map { percentage($0) } ?? "—"
        switch advice.pace {
        case .underused:
            return L10n.isEnglish
                ? "Projected \(projected) left · may go unused"
                : "按当前速度预计剩余 \(projected) · 可能用不完"
        case .tight:
            return L10n.isEnglish
                ? "May run out before reset"
                : "按当前速度可能提前用完"
        case .balanced:
            return L10n.isEnglish
                ? "On pace · \(projected) projected left"
                : "节奏正常 · 预计剩余 \(projected)"
        case .unknown:
            return nil
        }
    }

    static func advisorHelp(_ advice: QuotaAdvice, now: Date = Date()) -> String {
        var lines: [String] = []
        if let line = advisorLine(advice) { lines.append(line) }
        if let reset = advice.window.resetAt {
            lines.append((L10n.isEnglish ? "Resets in " : "距离重置 ") + relativeDuration(reset.timeIntervalSince(now)))
        }
        let elapsed = Int((advice.elapsedFraction * 100).rounded())
        let timeLeft = Int((advice.timeRemainingFraction * 100).rounded())
        lines.append(L10n.isEnglish
            ? "Window elapsed \(elapsed)% · \(timeLeft)% time left"
            : "窗口已过 \(elapsed)% · 剩余 \(timeLeft)% 时间")
        if let projected = advice.projectedRemainingPercent {
            let p = percentage(projected)
            lines.append(L10n.isEnglish
                ? "Linear projection at current pace: \(p) left at reset"
                : "按当前速度线性外推，重置时预计剩余 \(p)")
        }
        if advice.unusedRisk {
            lines.append(L10n.isEnglish
                ? "Likely unused before reset — use it soon."
                : "临近重置且剩余额度较多，建议尽快使用。")
        }
        return lines.joined(separator: "\n")
    }

    /// 面板额度助手提醒条 / 系统通知正文。
    static func expiryNotice(_ advice: QuotaAdvice, now: Date = Date()) -> String {
        let group = groupTitle(id: advice.groupID, fallback: advice.groupTitle)
        let window = windowTitle(advice.window)
        let remaining = remainingText(advice.window.remainingPercent)
        let left = advice.window.resetAt.map { relativeDuration($0.timeIntervalSince(now)) } ?? "—"
        let head: String
        if group == advice.providerName || group.isEmpty {
            head = advice.providerName
        } else {
            head = advice.providerName + " · " + group
        }
        if L10n.isEnglish {
            return "\(head) · \(window) \(remaining); resets in \(left) — likely unused"
        }
        return "\(head) · \(window)\(remaining)，\(left)后重置，可能用不完"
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
    enum Countdown { case minutes, live, absoluteOnly }

    static func resetLine(_ resetAt: Date?, remaining: Double?, now: Date = Date(), countdown: Countdown = .minutes) -> String {
        if let reset = resetAt {
            if reset <= now { return L10n.t("已到重置时间，等待刷新") }
            let ds = dateFormatter(now: now, reset: reset).string(from: reset)
            if countdown == .absoluteOnly { return (L10n.isEnglish ? "Resets " : "重置 ") + ds }
            let seconds = reset.timeIntervalSince(now)
            let rel = countdown == .live && seconds < 60
                ? "\(Int(ceil(seconds)))" + (L10n.isEnglish ? "s" : " 秒")
                : relativeDuration(seconds)
            if L10n.isEnglish { return "Resets \(ds) · in \(rel)" }
            return "重置 \(ds) · \(rel)后"
        }
        if remaining == 100 { return L10n.t("尚未使用") }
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

    static func updatedText(_ date: Date, now: Date = Date()) -> String {
        if !Calendar.current.isDate(date, inSameDayAs: now) {
            return L10n.t("更新于") + " " + dateFormatter(now: now, reset: date).string(from: date)
        }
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
            parts.append(L10n.t("剩余") + " " + percentage(r))
            if let u = window.usedPercent {
                parts.append(L10n.t("已用") + " " + percentage(u))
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
