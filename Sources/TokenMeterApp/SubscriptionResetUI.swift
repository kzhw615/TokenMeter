#if os(macOS)
import Foundation
import SwiftUI
import TokenMeterCore

/// 订阅重置时间在设置界面里的转换与显示助手。
enum SubscriptionResetUI {
    /// 仅用于时间选择器的 Date（只取 hour/minute）。
    static func timeDate(for anchor: SubscriptionResetAnchor, now: Date = Date(),
                         calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: anchor.hour, minute: anchor.minute, second: 0, of: now) ?? now
    }

    static func settingTime(_ date: Date, on anchor: SubscriptionResetAnchor,
                            calendar: Calendar = .current) -> SubscriptionResetAnchor {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return SubscriptionResetAnchor(day: anchor.day, hour: c.hour ?? anchor.hour, minute: c.minute ?? anchor.minute)
    }

    static func countdown(until date: Date, now: Date = Date()) -> String {
        QuotaText.relativeDuration(max(0, date.timeIntervalSince(now)))
    }

    /// 下一次重置的具体日期时间（由每月固定日 + 时刻推算）。
    static func nextResetText(for anchor: SubscriptionResetAnchor, now: Date = Date(),
                              calendar: Calendar = .current) -> String {
        let cycle = SubscriptionAccounting.currentCycle(anchor: anchor, now: now, calendar: calendar)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: cycle.endAt)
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

/// 每月固定重置日 + 时刻选择器：明确表达「每月重复」，避免被误解为一次性日期。
struct SubscriptionResetAnchorEditor: View {
    @Binding var anchor: SubscriptionResetAnchor

    private var dayBinding: Binding<Int> {
        Binding(get: { anchor.day }, set: { value in
            var copy = anchor
            copy.day = min(31, max(1, value))
            anchor = copy
        })
    }

    private var timeBinding: Binding<Date> {
        Binding(get: { SubscriptionResetUI.timeDate(for: anchor) }, set: { date in
            anchor = SubscriptionResetUI.settingTime(date, on: anchor)
        })
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(L10n.t("每月"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Picker("", selection: dayBinding) {
                ForEach(1...31, id: \.self) { day in
                    Text(L10n.isEnglish ? "Day \(day)" : "\(day) 日").tag(day)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            DatePicker("", selection: timeBinding, displayedComponents: [.hourAndMinute])
                .labelsHidden()
                .datePickerStyle(.field)
                .controlSize(.small)
                .fixedSize()
        }
        .help(L10n.t("每月固定在这一天与时刻重置，短月取月末；用量按小时分桶，整点重置最准确"))
    }
}
#endif
