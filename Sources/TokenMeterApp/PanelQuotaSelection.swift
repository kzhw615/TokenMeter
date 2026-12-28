#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 自动模式跟随有效额度。手选按稳定 ID 保存，空集合表示用户主动隐藏所有订阅。
enum PanelQuotaSelection: Equatable {
    case automatic
    case manual(Set<String>)

    private static let key = "panelQuotaProviderIDs"

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let ids = defaults.stringArray(forKey: key) else { return .automatic }
        return .manual(Set(ids))
    }

    func save(to defaults: UserDefaults = .standard) {
        switch self {
        case .automatic: defaults.removeObject(forKey: Self.key)
        case .manual(let ids): defaults.set(ids.sorted(), forKey: Self.key)
        }
    }

    func checkedIDs(in providers: [ProviderQuota]) -> Set<String> {
        switch self {
        case .automatic:
            return Set(providers.compactMap { DockQuota(provider: $0) == nil ? nil : $0.id })
        case .manual(let ids):
            return ids
        }
    }

    func rows(in providers: [ProviderQuota]) -> (inline: [ProviderQuota], more: [ProviderQuota]) {
        let checked = checkedIDs(in: providers)
        let visible = providers.filter { checked.contains($0.id) }
        // 与采集顺序一致，刷新时不按百分比重新排列。
        let limit = 3
        return (Array(visible.prefix(limit)), Array(visible.dropFirst(limit)))
    }
}

/// 弹窗保持内容的自然高度。长列表只在弹窗内部滚动。
struct PanelQuotaList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content() }
        }
        .frame(maxHeight: 340)
    }
}

struct PanelQuotaPicker: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: PanelQuotaSelection
    @State private var showing = false
    @State private var hovered = false
    @State private var configuringClaude = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3")
                Text(L10n.t("显示"))
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 5)
            .frame(minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(hovered || showing ? Color.primary.opacity(0.09)
                      : selection == .automatic ? Color.clear : model.theme.primary.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L10n.t("选择面板显示的订阅"))
        .accessibilityLabel(Text(L10n.t("选择面板显示的订阅")))
        .popover(isPresented: $showing) {
            if configuringClaude {
                ClaudeQuotaConnection { configuringClaude = false }
                    .onExitCommand { configuringClaude = false }
            } else {
                preferences.onExitCommand { showing = false }
            }
        }
        .onChange(of: showing) { _, open in if !open { configuringClaude = false } }
    }

    private var preferences: some View {
        let providers = model.quota.providers
        let checked = selection.checkedIDs(in: providers)
        // 首次读取尚未返回时也能选择。新接入的来源若有快照，同样列出。
        let known = SubscriptionQuota.providerOrder
        let ids = known + providers.map(\.id).filter { !known.contains($0) }
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { selection == .automatic },
                set: { selection = $0 ? .automatic : .manual(checked) }
            )) {
                Text(L10n.t("自动选择可读取的订阅"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.callout.weight(.medium))
            Divider()
            PanelQuotaList {
                VStack(spacing: 0) {
                    ForEach(ids, id: \.self) { id in
                        let provider = providers.first { $0.id == id }
                        HStack(spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { checked.contains(id) },
                                set: { enabled in
                                    var next = checked
                                    if enabled { next.insert(id) } else { next.remove(id) }
                                    selection = .manual(next)
                                }
                            )) {
                                HStack(spacing: 6) {
                                    Text(provider?.displayName ?? fallbackName(id))
                                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    if id != SubscriptionQuota.claudeProviderID || provider?.status == .ok {
                                        status(provider)
                                    }
                                }
                                .frame(minHeight: 28)
                                .contentShape(Rectangle())
                            }
                            .toggleStyle(.checkbox)
                            .help(provider.map { $0.displayName + "\n" + QuotaText.summaryHelp($0, quota: DockQuota(provider: $0)) }
                                  ?? L10n.t("正在读取订阅额度…"))
                            if id == SubscriptionQuota.claudeProviderID {
                                Button(L10n.t("接入设置")) { configuringClaude = true }
                                    .font(.caption).buttonStyle(.borderless)
                                    .accessibilityLabel(Text(L10n.t("Claude Code 接入设置")))
                            }
                        }
                    }
                }
            }
            // macOS 的浮动滚动条会盖住靠右的百分比，只在需要滚动时留出位置。
            .contentMargins(.trailing, 12, for: .scrollContent)
            Divider()
            Text(L10n.t("手动勾选会关闭自动选择。") + "\n" + L10n.t("仅影响主面板，悬浮坞和额度查询不变。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 280)
    }

    private func fallbackName(_ id: String) -> String {
        switch id {
        case SubscriptionQuota.codexProviderID: return "Codex"
        case SubscriptionQuota.antigravityProviderID: return "Antigravity"
        case SubscriptionQuota.openCodeGoProviderID: return "OpenCode Go"
        case SubscriptionQuota.claudeProviderID: return "Claude Code"
        case SubscriptionQuota.copilotProviderID: return "Copilot CLI"
        default: return id
        }
    }

    @ViewBuilder
    private func status(_ provider: ProviderQuota?) -> some View {
        if let provider, let quota = DockQuota(provider: provider) {
            HStack(spacing: 4) {
                if quota.isHistorical(at: .now) {
                    Image(systemName: "clock").foregroundStyle(.orange)
                }
                Text(QuotaText.remainingText(quota.percent, compact: true)).monospacedDigit()
            }
            .font(.callout).fixedSize()
        } else {
            let text: String = switch provider?.status {
            case .needsLogin: "未登录"
            case .failed: "读取失败"
            case .unavailable: "不可用"
            case .ok: "额度未知"
            case nil: "读取中…"
            }
            Text(L10n.t(text)).font(.caption).foregroundStyle(.secondary).fixedSize()
        }
    }
}
#endif
