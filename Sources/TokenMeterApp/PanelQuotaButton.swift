#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 明细放在独立的弹出框中，切换工具或刷新额度时不会推移用量排行。
struct PanelQuotaButton<Detail: View>: View {
    let provider: ProviderQuota
    let tint: Color
    let fitNames: Bool
    let compact: Bool
    @ViewBuilder var detail: () -> Detail

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var showing = false

    var body: some View {
        let quota = DockQuota(provider: provider)
        let stale = quota?.isHistorical(at: .now) ?? false
        let hint = QuotaText.summaryHelp(provider, quota: quota)
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: compact ? 2.5 : 4) {
                indicator(quota, stale: stale)
                    .frame(width: 13, height: 13)
                Text(provider.displayName).lineLimit(1).minimumScaleFactor(0.9)
                values(quota, stale: stale)
            }
            .font(.system(size: compact ? 10.5 : 11.5))
            .fixedSize(horizontal: fitNames, vertical: false)
            .padding(.horizontal, compact ? 3 : 6)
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

    private func values(_ quota: DockQuota?, stale: Bool) -> some View {
        let values = quota?.limits.map(\.percent) ?? [nil]
        return HStack(spacing: 1) {
            ForEach(values.indices, id: \.self) { i in
                if i > 0 { Text("/").foregroundStyle(.tertiary) }
                let value = QuotaText.remainingText(values[i], compact: true)
                Text(value)
                    .foregroundStyle(stale || values[i] == nil ? Color.secondary
                                     : values.count > 1 && values[i] == 0 ? .red : .primary)
                    .rolling(value)
            }
        }
        .fontWeight(.semibold).monospacedDigit().fixedSize()
    }

    @ViewBuilder
    private func indicator(_ quota: DockQuota?, stale: Bool) -> some View {
        if let quota, !stale {
            QuotaRingMark(quota: quota, diameter: 13, dark: colorScheme == .dark, panelTint: tint)
        } else {
            Image(systemName: stale ? "clock" : "questionmark.circle")
                .font(.callout)
                .foregroundStyle(stale || provider.status == .failed ? Color.orange : .secondary)
        }
    }
}
#endif
