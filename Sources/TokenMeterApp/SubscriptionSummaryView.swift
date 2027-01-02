#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 主面板里的本月「订阅回本」汇总：跨工具套餐按 provider 跨工具归集，单工具订阅扣除套餐覆盖部分。
struct SubscriptionSummaryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var expanded = true

    private var monthSuffix: String { L10n.isEnglish ? "/mo" : "/月" }

    var body: some View {
        if let report = model.subscriptionSummary(), !report.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "creditcard")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(model.theme.primary)
                        Text(L10n.t("订阅回本"))
                            .font(.callout.weight(.medium))
                        Text("\(report.plans.count + report.tools.count)")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(model.theme.primary.opacity(0.16)))
                            .foregroundStyle(model.theme.primary)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("展开或收起订阅回本"))

                if expanded {
                    totals(report)
                    if !report.plans.isEmpty {
                        sectionLabel(L10n.t("跨工具套餐"))
                        ForEach(report.plans) { plan in planRow(plan) }
                    }
                    if !report.tools.isEmpty {
                        sectionLabel(L10n.t("单工具订阅"))
                        ForEach(report.tools) { tool in toolRow(tool) }
                    }
                    if model.excludeSubscriptionFromBudget {
                        Text(L10n.t("预算告警已排除订阅用量"))
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    Text(L10n.t("各订阅按各自扣费周期统计；费用卡与预算仍按当前范围/自然月"))
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.045)))
        }
    }

    private func totals(_ report: SubscriptionSummary) -> some View {
        let saving = report.netSaving
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(L10n.t("本周期等效") + " " + Fmt.cost(report.totalEquivalentCost))
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                Text("·").foregroundStyle(.tertiary)
                Text(L10n.t("月费") + " " + Fmt.cost(report.totalMonthlyFee))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if let roi = report.overallROI {
                    Text(L10n.t("回本") + " " + String(format: "%.1f×", roi))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(roi >= 1 ? Color.green : Color.secondary)
                }
            }
            Text(saving >= 0
                 ? L10n.t("净省") + " " + Fmt.cost(saving)
                 : L10n.t("未回本") + " " + Fmt.cost(-saving))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(saving >= 0 ? Color.green : Color.secondary)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.top, 2)
    }

    private func planRow(_ plan: SubscriptionPlanUsage) -> some View {
        var valueLine = L10n.t("周期") + " " + plan.cycle.rangeLabel
        valueLine += " · " + L10n.t("等效") + " " + Fmt.cost(plan.equivalentCost)
        valueLine += " · \(plan.requests) " + L10n.t("次")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(plan.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .help(plan.name)
                Text(plan.provider)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Fmt.cost(plan.monthlyFee) + monthSuffix)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let roi = plan.roi {
                    Text(String(format: "%.1f×", roi))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(roi >= 1 ? Color.green : Color.secondary)
                }
            }
            Text(valueLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if !plan.byTool.isEmpty {
                Text(plan.byTool.map { "\($0.tool) \(Fmt.cost($0.equivalentCost))" }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func toolRow(_ usage: SubscriptionToolUsage) -> some View {
        var detail = L10n.t("周期") + " " + usage.cycle.rangeLabel + " · " + L10n.t("等效") + " " + Fmt.cost(usage.equivalentCost)
        if usage.planCoveredCost >= 0.005 {
            detail += " · " + L10n.t("套餐已覆盖") + " " + Fmt.cost(usage.planCoveredCost)
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(usage.tool)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .help(usage.tool)
                Spacer(minLength: 4)
                Text(Fmt.cost(usage.monthlyFee) + monthSuffix)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let roi = usage.roi {
                    Text(String(format: "%.1f×", roi))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(roi >= 1 ? Color.green : Color.secondary)
                }
            }
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}
#endif
