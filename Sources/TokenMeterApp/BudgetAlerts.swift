#if os(macOS)
import Foundation
import UserNotifications
import TokenMeterCore

/// 预算告警：日/月预算上限，达到 80% / 100% 时发系统通知（每档每天/每月只提醒一次），
/// 菜单栏文字变红 + 面板显示进度条
extension AppModel {
    static let budgetLevels: [Double] = [0.8, 1.0]

    var dailyBudget: Double {
        get { UserDefaults.standard.double(forKey: "dailyBudget") }
        set {
            notificationSender.cancel(prefix: "budgetAlert-day-")
            UserDefaults.standard.set(newValue, forKey: "dailyBudget")
            budgetRevision += 1
            if newValue > 0 { requestNotificationAuth() }
        }
    }

    var monthlyBudget: Double {
        get { UserDefaults.standard.double(forKey: "monthlyBudget") }
        set {
            notificationSender.cancel(prefix: "budgetAlert-month-")
            UserDefaults.standard.set(newValue, forKey: "monthlyBudget")
            budgetRevision += 1
            if newValue > 0 { requestNotificationAuth() }
        }
    }

    /// 今日费用是否已超日预算（菜单栏变红用）
    var budgetOver: Bool {
        let b = dailyBudget
        guard b > 0, let s = summariesByRange[.today] else { return false }
        return effectiveCost(for: s) >= b
    }

    func requestNotificationAuth() {
        guard startServices else { return }
        Task { @MainActor [weak self] in
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
            guard let self else { return }
            self.notificationNotice = granted ? nil : Self.notificationFailure
            if granted {
                self.evaluateBudget()
                self.evaluateQuotaAdvisor()
            }
        }
    }

    static var notificationFailure: String {
        L10n.isEnglish ? "Check notification permissions. TokenMeter will retry." : "通知未送出，请检查系统通知权限。后续统计会重试。"
    }

    func evaluateBudget() {
        guard startServices, hasCompleteSnapshot,
              let todaySummary = summariesByRange[.today], Calendar.current.isDateInToday(todaySummary.generatedAt),
              let monthSummary = summariesByRange[.thisMonth] else { return }
        let today = effectiveCost(for: todaySummary)
        let month = effectiveCost(for: monthSummary)
        let dayKey = RangeKind.today.startDayKey() ?? ""
        let monthKey = RangeKind.thisMonth.startDayKey() ?? ""
        check(scope: "day", key: dayKey, budget: dailyBudget, cost: today, label: L10n.t("今日"))
        check(scope: "month", key: monthKey, budget: monthlyBudget, cost: month, label: L10n.t("本月"))
    }

    private func check(scope: String, key: String, budget: Double, cost: Double, label: String) {
        guard budget > 0, budget.isFinite, cost.isFinite else { return }
        let reached = Self.budgetLevels.filter { cost >= budget * $0 }
        guard !reached.isEmpty else { return }
        let keys = reached.map { "budgetAlert-\(scope)-\($0)-\(key)" }
        guard let flag = keys.last, !UserDefaults.standard.bool(forKey: flag) else { return }
        let pct = String(format: "%.0f", cost / budget * 100)
        let body = L10n.isEnglish
            ? "\(label) est. cost \(Fmt.cost(cost)) reached \(pct)% of the \(Fmt.cost(budget)) budget"
            : "\(label)预估费用 \(Fmt.cost(cost)) 已达预算 \(Fmt.cost(budget)) 的 \(pct)%"
        notificationSender.submit(id: flag, title: L10n.t("TokenMeter 预算提醒"), body: body) { [weak self] accepted in
            guard accepted else { self?.notificationNotice = Self.notificationFailure; return }
            for key in keys { UserDefaults.standard.set(true, forKey: key) }
            self?.notificationNotice = nil
        }
    }

    func evaluateBurst(at now: Date) {
        guard burstLimit > 0 || burstCostLimit > 0 else { return }
        let alerts = burstMonitor.observe(buckets: lastBuckets, pricing: lastPricing, now: now,
                                          tokenThreshold: burstLimit, costThreshold: burstCostLimit)
        for alert in alerts {
            let key = "burstAlert-\(alert.kind.rawValue)-\(alert.tool)"
            let last = UserDefaults.standard.double(forKey: key)
            guard now.timeIntervalSince1970 - last >= UsageBurstMonitor.cooldown else { continue }
            let body: String
            switch alert.kind {
            case .tokens:
                body = L10n.isEnglish
                    ? "\(alert.tool) · \(Fmt.tokens(alert.tokens)) new tokens observed in 10 minutes, including cache."
                    : "\(alert.tool) 近 10 分钟新增 \(Fmt.tokens(alert.tokens)) tokens（含缓存）。"
            case .cost:
                body = L10n.isEnglish
                    ? "\(alert.tool) · est. +\(Fmt.cost(alert.cost)) in 10 minutes (\(Fmt.tokens(alert.tokens)) tokens)."
                    : "\(alert.tool) 近 10 分钟预估新增 \(Fmt.cost(alert.cost))（\(Fmt.tokens(alert.tokens)) tokens）。"
            }
            notificationSender.submit(id: key, title: L10n.isEnglish ? "TokenMeter · Usage spike" : "TokenMeter · 用量突增",
                                      body: body) { [weak self] accepted in
                guard accepted else { self?.notificationNotice = Self.notificationFailure; return }
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: key)
                self?.notificationNotice = nil
            }
        }
    }

    func sendTestNotification() {
        let title = L10n.isEnglish ? "TokenMeter · Test alert" : "TokenMeter · 测试通知"
        let body = L10n.isEnglish
            ? "Notifications are working. Budget and spike alerts will appear here."
            : "系统通知权限正常，预算与用量突增提醒会以横幅形式送达。"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
            guard granted else {
                self.notificationNotice = Self.notificationFailure
                return
            }
            self.notificationSender.submit(id: "test-alert-\(Int(Date().timeIntervalSince1970))",
                                           title: title, body: body) { [weak self] accepted in
                self?.notificationNotice = accepted
                    ? (L10n.isEnglish ? "Test notification sent." : "已发送测试通知")
                    : Self.notificationFailure
            }
        }
    }
}

/// 同一通知在途时合并重复请求。只有系统接受请求后调用方才更新去重标记。
@MainActor
final class NotificationSender {
    typealias Delivery = (String, String, String) async throws -> Bool
    private var pending: [String: Task<Void, Never>] = [:]
    private let deliver: Delivery

    init(deliver: @escaping Delivery = { id, title, body in
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        try Task.checkCancellation()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        return true
    }) {
        self.deliver = deliver
    }

    func submit(id: String, title: String, body: String, completion: @escaping (Bool) -> Void) {
        guard pending[id] == nil else { return }
        pending[id] = Task { @MainActor in
            guard !Task.isCancelled else { return }
            let accepted = (try? await deliver(id, title, body)) == true
            guard !Task.isCancelled else { return }
            pending.removeValue(forKey: id)
            completion(accepted)
        }
    }

    func cancel(prefix: String) {
        for id in pending.keys.filter({ $0.hasPrefix(prefix) }) {
            pending.removeValue(forKey: id)?.cancel()
        }
    }
}
#endif
