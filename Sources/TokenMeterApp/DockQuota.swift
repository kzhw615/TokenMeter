#if os(macOS)
import Foundation
import TokenMeterCore

/// 同组周期同时生效，取其中的最低值。不同模型组能独立使用，各自占一段圆环。
struct DockQuota: Equatable {
    struct Item: Equatable {
        let heading: String?
        let window: QuotaWindow
    }

    let name: String
    let plan: String?
    /// 保留完整快照，悬浮提示按当前时间计算额度节奏建议（不写入任何状态的持久化）
    let provider: ProviderQuota
    let updatedAt: Date
    let staleAt: Date
    let refreshFailed: Bool
    let items: [Item]
    struct Limit: Equatable {
        let heading: String?
        let index: Int
        let window: QuotaWindow
        var percent: Double? { window.remainingPercent }
    }
    let limits: [Limit]

    var compactText: String {
        limits.map { QuotaText.remainingText($0.percent, compact: true) }.joined(separator: "/")
    }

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
        var limits: [Limit] = []
        let groups = QuotaText.orderedGroups(provider)
        for (position, group) in groups.enumerated() {
            let start = rows.count
            let heading = QuotaText.heading(group, provider: provider, position: position)
            for (i, var window) in group.windows.enumerated() {
                window.remainingPercent = window.remainingPercent.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
                rows.append(Item(heading: i == 0 ? heading : nil, window: window))
            }
            // 相同百分比优先较早重置的周期。未知组保留自己的位置，不冒充 0%。
            if let index = (start..<rows.count).min(by: { a, b in
                let x = rows[a].window, y = rows[b].window
                return (x.remainingPercent ?? .infinity, x.resetAt ?? .distantFuture)
                    < (y.remainingPercent ?? .infinity, y.resetAt ?? .distantFuture)
            }) {
                limits.append(Limit(heading: heading, index: index, window: rows[index].window))
            }
        }
        guard limits.contains(where: { $0.percent != nil }) else { return nil }
        name = provider.displayName
        plan = provider.plan
        self.provider = provider
        updatedAt = provider.updatedAt
        // 后台每分钟检查一次，给正常轮询留出一个检查周期。
        staleAt = updatedAt.addingTimeInterval(QuotaStore.freshInterval(id) + 60)
        refreshFailed = provider.warning != nil
        items = rows
        self.limits = limits
    }

    /// 日期到点不等于已拿到新额度。保留最后一次读数，直至服务返回新快照。
    func isHistorical(at now: Date) -> Bool {
        refreshFailed || now >= staleAt || limits.contains { ($0.window.resetAt ?? .distantFuture) <= now }
    }

    func accessibilityText(now: Date = Date()) -> String {
        var lines = [L10n.t("订阅额度"), QuotaText.updatedText(updatedAt, now: now)]
        if refreshFailed { lines.append(L10n.t("刷新失败，显示上次结果")) }
        let advices = QuotaAdvisor.advice(for: provider, now: now)
        for (i, item) in items.enumerated() {
            if let heading = item.heading { lines.append(heading) }
            let w = item.window
            let selected = limits.contains { $0.index == i && $0.percent != nil }
            let prefix = selected && items.count > 1 ? L10n.t("圆环") + " · " : ""
            lines.append(prefix + QuotaText.windowTitle(w) + " · " + QuotaText.remainingText(w.remainingPercent))
            lines.append(QuotaText.resetLine(w.resetAt, remaining: w.remainingPercent, now: now, countdown: .absoluteOnly))
            if let advice = advices.first(where: { $0.window == w }),
               let line = QuotaText.advisorLine(advice) {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}
#endif
