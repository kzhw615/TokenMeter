#if os(macOS)
import Foundation
import TokenMeterCore

/// 面板和悬浮坞共用同一份摘要。取所有模型组和周期中的最低剩余比例，保留原顺序供核对。
struct DockQuota: Equatable {
    struct Item: Equatable {
        let heading: String?
        let window: QuotaWindow
    }

    let name: String
    let plan: String?
    let updatedAt: Date
    let staleAt: Date
    let refreshFailed: Bool
    let items: [Item]
    let minimumIndex: Int
    let percent: Double

    init?(source: String, providers: [ProviderQuota]) {
        // 用户手动标记的包月工具只有费用估算，不能据此推算剩余额度。
        let id: String
        switch source {
        case "Codex": id = SubscriptionQuota.codexProviderID
        case "Antigravity": id = SubscriptionQuota.antigravityProviderID
        case "OpenCode": id = SubscriptionQuota.openCodeGoProviderID
        case "Claude Code": id = SubscriptionQuota.claudeProviderID
        case "Copilot CLI": id = SubscriptionQuota.copilotProviderID
        default: return nil
        }
        guard let provider = providers.first(where: { $0.providerID == id }) else { return nil }
        self.init(provider: provider)
    }

    init?(provider: ProviderQuota) {
        guard provider.status == .ok else { return nil }
        let id = provider.providerID
        var rows: [Item] = []
        for group in provider.groups {
            let showGroup = id == SubscriptionQuota.antigravityProviderID || provider.groups.count > 1
            for (i, var window) in group.windows.enumerated() {
                window.remainingPercent = window.remainingPercent.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
                rows.append(Item(heading: showGroup && i == 0 ? QuotaText.groupTitle(group) : nil, window: window))
            }
        }
        // 同比例优先显示最近有重置时间的窗口。未知值不能当成 0%，也不能当成满额。
        guard let minimum = rows.indices.min(by: { a, b in
            let x = rows[a].window, y = rows[b].window
            if x.remainingPercent == y.remainingPercent {
                return (x.resetAt ?? .distantFuture) < (y.resetAt ?? .distantFuture)
            }
            return (x.remainingPercent ?? .infinity) < (y.remainingPercent ?? .infinity)
        }), let remaining = rows[minimum].window.remainingPercent else { return nil }
        name = provider.displayName
        plan = provider.plan
        updatedAt = provider.updatedAt
        // 后台每分钟检查一次，给正常轮询留出一个检查周期。
        staleAt = updatedAt.addingTimeInterval(QuotaStore.freshInterval(id) + 60)
        refreshFailed = provider.warning != nil
        items = rows
        minimumIndex = minimum
        percent = remaining
    }

    var resetAt: Date? { items[minimumIndex].window.resetAt }

    /// 分组标题只标在组内第一项，最低额度可能来自同组的后续周期。
    var minimumHeading: String? {
        items[...minimumIndex].last(where: { $0.heading != nil })?.heading
    }

    /// 日期到点不等于已拿到新额度。保留最后一次读数，直至服务返回新快照。
    func isHistorical(at now: Date) -> Bool {
        refreshFailed || now >= staleAt || (resetAt.map { $0 <= now } ?? false)
    }

    func accessibilityText(now: Date = Date()) -> String {
        var lines = [L10n.t("订阅额度"), QuotaText.updatedText(updatedAt, now: now)]
        if refreshFailed { lines.append(L10n.t("刷新失败，显示上次结果")) }
        for (i, item) in items.enumerated() {
            if let heading = item.heading { lines.append(heading) }
            let w = item.window
            let prefix = i == minimumIndex && items.count > 1 ? L10n.t("圆环") + " · " : ""
            lines.append(prefix + QuotaText.windowTitle(w) + " · " + QuotaText.remainingText(w.remainingPercent))
            lines.append(QuotaText.resetLine(w.resetAt, remaining: w.remainingPercent, now: now, countdown: .absoluteOnly))
        }
        return lines.joined(separator: "\n")
    }
}
#endif
