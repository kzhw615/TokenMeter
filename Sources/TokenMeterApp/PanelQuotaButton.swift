#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 明细放在独立的弹出框中，切换工具或刷新额度时不会推移用量排行。
struct PanelQuotaButton<Detail: View>: View {
    let provider: ProviderQuota
    let tint: Color
    let fitNames: Bool
    @ViewBuilder var detail: () -> Detail

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var showing = false

    var body: some View {
        let quota = DockQuota(provider: provider)
        let value = QuotaText.remainingText(quota?.percent, compact: true)
        let stale = quota?.isHistorical(at: .now) ?? false
        let hint = QuotaText.summaryHelp(provider, quota: quota)
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 4) {
                indicator(quota, stale: stale)
                    .frame(width: 13, height: 13)
                Text(provider.displayName).lineLimit(1).minimumScaleFactor(0.9)
                Text(value)
                    .fontWeight(.semibold).monospacedDigit().fixedSize()
                    .foregroundStyle(quota == nil || stale ? Color.secondary : .primary)
                    .rolling(value)
            }
            .font(.system(size: 11.5))
            .fixedSize(horizontal: fitNames, vertical: false)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(showing ? 0.12 : hovered ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .help(fitNames ? hint : provider.displayName + "\n" + hint)
        .accessibilityLabel(Text(provider.displayName))
        .accessibilityValue(Text(hint))
        .accessibilityHint(Text(L10n.t("查看各周期额度和重置时间")))
        .popover(isPresented: $showing) {
            detail().onExitCommand { showing = false }
        }
    }

    @ViewBuilder
    private func indicator(_ quota: DockQuota?, stale: Bool) -> some View {
        if let quota, !stale {
            let color = quota.percent <= 10 ? Color.red : quota.percent <= 30 ? .orange : tint
            ZStack {
                Circle().strokeBorder(color.opacity(0.2), lineWidth: 2.5)
                Circle().inset(by: 1.25).trim(from: 0, to: quota.percent / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: quota.percent)
        } else {
            Image(systemName: stale ? "clock" : "questionmark.circle")
                .font(.callout)
                .foregroundStyle(stale || provider.status == .failed ? Color.orange : .secondary)
        }
    }
}
#endif
