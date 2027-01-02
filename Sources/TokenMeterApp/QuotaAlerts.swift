#if os(macOS)
import Foundation
import UserNotifications
import TokenMeterCore

extension AppModel {
    /// 检查即将重置且余额较多的额度窗口。每个窗口的每个重置周期只提醒一次；
    /// 首次需要通知时请求系统授权。面板与悬浮坞的额度节奏提示不依赖此通知开关。
    func evaluateQuotaAdvisor(providers: [ProviderQuota]? = nil, now: Date = Date()) {
        guard startServices, quotaAdvisorAlerts else { return }
        let list = providers ?? quota.providers
        let risks = QuotaAdvisor.unusedRisks(for: list, now: now)
        guard !risks.isEmpty else { return }
        if !quotaAdvisorAuthRequested {
            quotaAdvisorAuthRequested = true
            requestNotificationAuth()
            return
        }
        for advice in risks.prefix(3) {
            let key = advice.alertKey
            guard !UserDefaults.standard.bool(forKey: key) else { continue }
            notificationSender.submit(id: key,
                                      title: L10n.t("TokenMeter 额度提醒"),
                                      body: QuotaText.expiryNotice(advice, now: now)) { [weak self] accepted in
                guard accepted else {
                    self?.notificationNotice = Self.notificationFailure
                    return
                }
                UserDefaults.standard.set(true, forKey: key)
                self?.notificationNotice = nil
            }
        }
    }
}
#endif
