#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 设置页「跨工具订阅套餐」编辑器：按 provider 把 OpenCode Go 这类套餐跨工具归集。
struct SubscriptionPlansEditorView: View {
    @EnvironmentObject var model: AppModel

    private struct Draft: Identifiable {
        let id = UUID()
        var planID: String
        var name: String
        var provider: String
        var feeText: String
        var resetAnchor: SubscriptionResetAnchor
    }

    @State private var drafts: [Draft] = []
    @State private var saved: [SubscriptionPlan] = []
    @State private var loaded = false
    @State private var attemptedSave = false
    @State private var message: String?
    @State private var messageIsError = false

    private func feeValue(_ text: String) -> Double {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        return Double(cleaned) ?? 0
    }

    private func feeText(_ fee: Double) -> String {
        if fee.rounded() == fee, fee >= 0, fee <= Double(Int.max) {
            return String(Int(fee))
        }
        return String(fee)
    }

    private var cleanedPlans: [SubscriptionPlan] {
        drafts.map {
            SubscriptionPlan(id: $0.planID,
                             name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines),
                             provider: SubscriptionPlans.normalizeProvider($0.provider),
                             monthlyFee: feeValue($0.feeText),
                             cycleStartDay: $0.resetAnchor.day,
                             resetHour: $0.resetAnchor.hour,
                             resetMinute: $0.resetAnchor.minute)
        }
    }

    private var problems: [Int: SubscriptionPlanProblem] {
        SubscriptionPlans.problems(in: cleanedPlans)
    }

    private var problemsByID: [UUID: SubscriptionPlanProblem] {
        var map: [UUID: SubscriptionPlanProblem] = [:]
        for (i, draft) in drafts.enumerated() { map[draft.id] = problems[i] }
        return map
    }

    private var isDirty: Bool { cleanedPlans != saved }

    private var detected: [ProviderStat] {
        Array(model.availableSubscriptionProviders().prefix(8))
    }

    /// 已标记为单工具订阅、同时又被套餐 Provider 覆盖的工具；提示用户避免重复计月费。
    private var overlappingToolSubscriptions: [String] {
        let providers = Set(cleanedPlans.map(\.provider).filter { !$0.isEmpty })
        guard !providers.isEmpty else { return [] }
        var overlap = Set<String>()
        // 同时参考本月与全部历史，避免本月尚无该工具调用时漏掉重复月费提示。
        for provider in providers {
            for summary in [model.summariesByRange[.thisMonth], model.summariesByRange[.all]] {
                for stat in summary?.providers ?? []
                where SubscriptionPlans.normalizeProvider(stat.provider) == provider {
                    for tool in stat.tools where model.subscriptionTools.contains(tool.tool) {
                        overlap.insert(tool.tool)
                    }
                }
            }
        }
        return overlap.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("用于跨工具共享的包月套餐（例如 OpenCode Go 可用于 OpenCode、DSH、Oh My Pi、OpenMausBot）。按日志里的 Provider 标识自动归集，再按 API 单价折算当前扣费周期等效价值与回本倍率；重置时间选择每月固定的日期与时刻（默认每月 1 日 00:00，遇短月取月末；用量按小时分桶，整点重置最准确），下方同时显示下次重置的具体日期与倒计时。"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if drafts.isEmpty {
                Text(L10n.t("还没有套餐。"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($drafts) { $draft in
                        planRow($draft)
                    }
                }
            }

            if !detected.isEmpty {
                detectedSection
            }

            if !overlappingToolSubscriptions.isEmpty {
                Text(L10n.isEnglish
                     ? "Note: \(overlappingToolSubscriptions.joined(separator: ", ")) also marked as per-tool subscription. Plan-covered usage is deducted from per-tool ROI, but both monthly fees are counted. If they are the same plan, unmark the per-tool subscription above."
                     : "提示：\(overlappingToolSubscriptions.joined(separator: "、")) 同时标记了单工具订阅；套餐覆盖的用量已从单工具回本中扣除，但两个月费仍会重复计入。若它们指同一个套餐，请取消上方的单工具订阅。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    drafts.append(Draft(planID: "plan-\(UUID().uuidString)", name: "", provider: "", feeText: "", resetAnchor: .naturalMonth))
                    attemptedSave = false
                    message = nil
                } label: {
                    Label(L10n.t("添加套餐"), systemImage: "plus")
                }
                Button {
                    save()
                } label: {
                    Text(L10n.t("保存套餐"))
                }
                .buttonStyle(.borderedProminent)
                .tint(model.theme.primary)
                .disabled(!isDirty)
                if isDirty {
                    Button(L10n.t("还原")) { revert() }
                }
                Spacer()
            }
            .controlSize(.small)
            .font(.caption)

            if let message {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(messageIsError ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(L10n.t("预算告警启用「排除订阅」时，这里套餐命中的费用也会排除；未命中该 Provider 的其他 API 用量仍计入预算。"))
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: reloadIfNeeded)
    }

    private var detectedSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.t("本月日志中检测到的 Provider（点击添加套餐）"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), alignment: .leading)], spacing: 5) {
                ForEach(detected, id: \.provider) { stat in
                    detectedChip(stat)
                }
            }
        }
    }

    private func providerExists(_ provider: String) -> Bool {
        let p = SubscriptionPlans.normalizeProvider(provider)
        return cleanedPlans.contains { $0.provider == p } || saved.contains { $0.provider == p }
    }

    private func matchedProvider(for provider: String) -> ProviderStat? {
        let p = SubscriptionPlans.normalizeProvider(provider)
        guard !p.isEmpty else { return nil }
        return detected.first { SubscriptionPlans.normalizeProvider($0.provider) == p }
            ?? model.availableSubscriptionProviders().first { SubscriptionPlans.normalizeProvider($0.provider) == p }
    }

    private func detectedChip(_ stat: ProviderStat) -> some View {
        let already = providerExists(stat.provider)
        return Button {
            addDetected(stat)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: already ? "checkmark.circle.fill" : "plus.circle")
                        .font(.system(size: 9))
                        .foregroundStyle(already ? model.theme.primary : Color.secondary)
                    Text(stat.provider)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(Fmt.cost(stat.cost))
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text(stat.tools.map(\.tool).joined(separator: " · "))
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(already ? 0.07 : 0.045)))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(already ? model.theme.primary.opacity(0.35) : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(stat.provider + " · " + stat.tools.map(\.tool).joined(separator: " / ")
              + " · " + L10n.t("本月等效") + " " + Fmt.cost(stat.cost))
    }

    private func planRow(_ draft: Binding<Draft>) -> some View {
        let value = draft.wrappedValue
        let problem = problemsByID[value.id]
        let isBlank = value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.feeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showProblem = problem != nil && (attemptedSave || !isBlank)
        let provider = SubscriptionPlans.normalizeProvider(value.provider)
        let match = matchedProvider(for: provider)
        let cyclePreview = SubscriptionAccounting.currentCycle(anchor: value.resetAnchor)
        let borderColor = showProblem ? Color.orange.opacity(0.55) : Color.clear
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                TextField(L10n.t("套餐名称，如 OpenCode Go"), text: draft.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(borderColor, lineWidth: 1))
                    .help(value.name.isEmpty ? L10n.t("套餐名称，如 OpenCode Go") : value.name)
                TextField(L10n.t("月费"), text: draft.feeText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(borderColor, lineWidth: 1))
                    .frame(width: 48)
                    .help(L10n.t("月费需为大于 0 的数字"))
                Text(L10n.t("USD/月"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Button {
                    drafts.removeAll { $0.id == value.id }
                    message = nil
                    if drafts.isEmpty { attemptedSave = false }
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .help(L10n.t("删除这条套餐"))
            }
            HStack(spacing: 5) {
                Text("Provider")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 50, alignment: .leading)
                TextField(L10n.t("如 opencode-go"), text: draft.provider)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(borderColor, lineWidth: 1))
                    .help(value.provider.isEmpty ? L10n.t("如 opencode-go") : value.provider)
                if let match {
                    Text(L10n.t("命中") + " " + Fmt.cost(match.cost))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .help(match.provider + " · " + match.tools.map(\.tool).joined(separator: " / "))
                } else if !provider.isEmpty {
                    Text(L10n.t("本月未命中"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            HStack(spacing: 5) {
                Text(L10n.t("重置时间"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 50, alignment: .leading)
                SubscriptionResetAnchorEditor(anchor: Binding(
                    get: { draft.wrappedValue.resetAnchor },
                    set: { draft.wrappedValue.resetAnchor = $0 }
                ))
                Spacer(minLength: 0)
            }
            Text(L10n.t("当前周期") + " " + cyclePreview.rangeLabel)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 55)
                .help(SubscriptionResetUI.resetLabel(cyclePreview))
            Text(L10n.t("下次重置") + " " + SubscriptionResetUI.nextResetText(for: value.resetAnchor) + " · " + L10n.t("距下次重置") + " " + SubscriptionResetUI.countdown(until: cyclePreview.endAt))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 55)
            if showProblem, let problem {
                Text(problemText(problem))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.leading, 16)
            }
        }
    }

    private func problemText(_ problem: SubscriptionPlanProblem) -> String {
        switch problem {
        case .emptyName:
            return L10n.t("请填写套餐名称")
        case .emptyProvider:
            return L10n.t("请填写 Provider，如 opencode-go")
        case .invalidProvider:
            return L10n.t("Provider 只能包含字母、数字、-、_、.")
        case .invalidFee:
            return L10n.t("月费需为大于 0 的数字")
        case .invalidCycleDay:
            return L10n.t("重置日需为 1–31")
        case .invalidResetTime:
            return L10n.t("重置时间不合法（时 0–23、分 0–59）")
        case .duplicateProvider(let first):
            return L10n.isEnglish ? "Same provider as plan \(first + 1)" : "与第 \(first + 1) 条套餐的 Provider 重复"
        }
    }

    private func reloadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        saved = model.subscriptionPlans
        drafts = saved.map {
            Draft(planID: $0.id, name: $0.name, provider: $0.provider,
                  feeText: feeText($0.monthlyFee), resetAnchor: $0.resetAnchor)
        }
    }

    private func revert() {
        drafts = saved.map {
            Draft(planID: $0.id, name: $0.name, provider: $0.provider,
                  feeText: feeText($0.monthlyFee), resetAnchor: $0.resetAnchor)
        }
        attemptedSave = false
        message = nil
    }

    private func addDetected(_ stat: ProviderStat) {
        let provider = SubscriptionPlans.normalizeProvider(stat.provider)
        guard !providerExists(provider) else {
            message = L10n.t("该 Provider 已有套餐")
            messageIsError = false
            return
        }
        attemptedSave = false
        message = nil
        drafts.append(Draft(planID: "plan-\(UUID().uuidString)",
                            name: SubscriptionPlans.suggestedName(for: provider),
                            provider: provider, feeText: "", resetAnchor: .naturalMonth))
    }

    private func save() {
        attemptedSave = true
        guard problems.isEmpty else {
            message = L10n.t("请先修正标出的套餐")
            messageIsError = true
            return
        }
        let clean = SubscriptionPlans.normalized(cleanedPlans)
        model.subscriptionPlans = clean
        saved = clean
        drafts = clean.map {
            Draft(planID: $0.id, name: $0.name, provider: $0.provider,
                  feeText: feeText($0.monthlyFee), resetAnchor: $0.resetAnchor)
        }
        attemptedSave = false
        message = L10n.t("已保存，订阅回本将使用新套餐与周期")
        messageIsError = false
    }
}
#endif
