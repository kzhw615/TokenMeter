#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 设置页「项目归类规则」编辑器：直接维护 project-rules.json，保存后自动重算受影响的缓存会话。
struct ProjectRulesEditorView: View {
    @EnvironmentObject var model: AppModel

    private struct Draft: Identifiable {
        let id = UUID()
        var prefix: String
        var project: String
    }

    @State private var drafts: [Draft] = []
    @State private var saved: [ProjectPathRule] = []
    @State private var loaded = false
    @State private var attemptedSave = false
    @State private var message: String?
    @State private var messageIsError = false

    private var normalizedDrafts: [ProjectPathRule] {
        drafts.map {
            ProjectPathRule(prefix: $0.prefix.trimmingCharacters(in: .whitespacesAndNewlines),
                            project: $0.project.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private var issues: [Int: ProjectPathRuleProblem] {
        ProjectPathRules.problems(in: normalizedDrafts)
    }

    private var issuesByID: [UUID: ProjectPathRuleProblem] {
        var map: [UUID: ProjectPathRuleProblem] = [:]
        for (i, draft) in drafts.enumerated() { map[draft.id] = issues[i] }
        return map
    }

    private var isDirty: Bool { normalizedDrafts != saved }

    private var activeRuleProjects: [String] {
        if let summary = model.summariesByRange[.all], let names = summary.ruleProjects, !names.isEmpty {
            return names
        }
        if let summary = model.summariesByRange[.today], let names = summary.ruleProjects, !names.isEmpty {
            return names
        }
        return []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("把临时目录、未归属会话等路径前缀归到指定项目。最长前缀优先；保存后只重算未归属、临时目录与已按规则归类的缓存会话，不会全量重扫。"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if drafts.isEmpty {
                Text(L10n.t("还没有规则。点击「添加规则」录入路径前缀和项目名。"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($drafts) { $draft in
                        ruleRow($draft)
                    }
                }
            }

            if !activeRuleProjects.isEmpty {
                Text(L10n.t("当前已按规则归类：") + activeRuleProjects.joined(separator: "、"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    drafts.append(Draft(prefix: "", project: ""))
                    attemptedSave = false
                    message = nil
                } label: {
                    Label(L10n.t("添加规则"), systemImage: "plus")
                }
                Button {
                    save()
                } label: {
                    Text(L10n.t("保存规则"))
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
        }
        .onAppear(perform: reloadIfNeeded)
    }

    private func ruleRow(_ draft: Binding<Draft>) -> some View {
        let value = draft.wrappedValue
        let problem = issuesByID[value.id]
        let isBlank = value.prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showProblem = problem != nil && (attemptedSave || !isBlank)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                TextField(L10n.t("路径前缀，如 /private/tmp/ledger-"), text: draft.prefix)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(showProblem ? Color.orange.opacity(0.55) : Color.clear, lineWidth: 1))
                    .help(value.prefix.isEmpty ? L10n.t("路径前缀，如 /private/tmp/ledger-") : value.prefix)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                TextField(L10n.t("项目名"), text: draft.project)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(showProblem ? Color.orange.opacity(0.55) : Color.clear, lineWidth: 1))
                    .frame(width: 104)
                    .help(value.project.isEmpty ? L10n.t("项目名") : value.project)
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
                .help(L10n.t("删除这条规则"))
            }
            if showProblem, let problem {
                Text(problemText(problem))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.leading, 16)
            }
        }
    }

    private func problemText(_ problem: ProjectPathRuleProblem) -> String {
        switch problem {
        case .emptyPrefix:
            return L10n.t("请填写路径前缀")
        case .nonAbsolutePrefix:
            return L10n.t("前缀需为以 / 开头的绝对路径")
        case .emptyProject:
            return L10n.t("请填写项目名")
        case .reservedProject:
            return L10n.t("项目名不能为 -")
        case .duplicatePrefix(let first):
            return L10n.isEnglish ? "Same prefix as rule \(first + 1)" : "与第 \(first + 1) 条规则的前缀重复"
        }
    }

    private func reloadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let rules = ProjectPathRules.load()
        saved = rules
        drafts = rules.map { Draft(prefix: $0.prefix, project: $0.project) }
    }

    private func revert() {
        drafts = saved.map { Draft(prefix: $0.prefix, project: $0.project) }
        attemptedSave = false
        message = nil
    }

    private func save() {
        attemptedSave = true
        guard issues.isEmpty else {
            message = L10n.t("请先修正标出的规则")
            messageIsError = true
            return
        }
        let clean = ProjectPathRules.valid(normalizedDrafts)
        guard ProjectPathRules.save(clean) else {
            message = L10n.t("保存失败：请检查目录权限后重试")
            messageIsError = true
            return
        }
        saved = clean
        drafts = clean.map { Draft(prefix: $0.prefix, project: $0.project) }
        attemptedSave = false
        message = L10n.t("已保存，正在重新统计受影响的用量")
        messageIsError = false
        model.refresh()
    }
}
#endif
