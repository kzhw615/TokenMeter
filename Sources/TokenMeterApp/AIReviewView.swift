#if os(macOS)
import SwiftUI
import AppKit
import TokenMeterCore

/// 面板标题栏的 AI 复盘与问数弹窗。只在用户打开/点击时调用本机已登录的 AI CLI。
struct AIReviewView: View {
    enum Mode: String { case review, ask }

    @EnvironmentObject private var model: AppModel
    let tool: String?
    let project: String?

    @State private var mode: Mode = .review
    @State private var review: AIAnalysisResult?
    @State private var answer: AIAnalysisResult?
    @State private var question = ""
    @State private var loading = false
    @State private var loadingMode: Mode?
    @State private var errorMessage: String?
    @State private var copied: String?
    @State private var started = false

    private var en: Bool { L10n.isEnglish }
    private var providers: [AIProvider] { AppModel.aiAvailableProviders() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.theme.primary)
                Text(L10n.t("AI 复盘与问数"))
                    .font(.callout.weight(.semibold))
                Spacer()
                Picker("", selection: $mode) {
                    Text(L10n.t("复盘")).tag(Mode.review)
                    Text(L10n.t("问数")).tag(Mode.ask)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: 122)
            }
            Text(contextLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if providers.isEmpty {
                unavailableView
            } else {
                switch mode {
                case .review: reviewContent
                case .ask: askContent
                }
            }
        }
        .padding(14)
        .frame(width: 420)
        .task {
            guard !started else { return }
            started = true
            await generateReview()
        }
    }

    private var contextLabel: String {
        var parts = [model.range.label, en ? (model.includeCache ? "including cache" : "excluding cache")
            : (model.includeCache ? "含缓存" : "不含缓存")]
        if let tool { parts.append(tool) }
        if let project { parts.append(project) }
        return parts.joined(separator: " · ")
    }

    private var unavailableView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.t("未检测到可用的本机 AI CLI（需要 codex、claude 或 opencode）"), systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(L10n.t("请先安装并登录其中一个命令行工具；也可以在设置 → AI 复盘与问数里选择工具。"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 复盘

    @ViewBuilder
    private var reviewContent: some View {
        if loading && loadingMode == .review {
            loadingView(L10n.t("正在调用本机 AI 生成复盘…"))
        } else if let review {
            answerBox(review, key: "review")
            HStack(spacing: 8) {
                Button {
                    Task { await generateReview() }
                } label: {
                    Label(L10n.t("重新分析"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(loading)
                Spacer()
                Text("\(review.provider.displayName) · \(review.generatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                copyButton(review.text, key: "review")
            }
        } else {
            emptyOrError
            Button {
                Task { await generateReview() }
            } label: {
                Label(L10n.t("生成 AI 复盘"), systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(loading)
        }
    }

    // MARK: - 问数

    @ViewBuilder
    private var askContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                TextField(L10n.t("例如：哪个项目最费？缓存命中怎么样？"), text: $question)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { Task { await askQuestion() } }
                Button {
                    Task { await askQuestion() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : model.theme.primary)
                }
                .buttonStyle(.plain)
                .disabled(loading || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(L10n.t("发送问题"))
            }
            HStack(spacing: 5) {
                ForEach([L10n.t("哪个项目最费？"), L10n.t("缓存命中怎么样？"), L10n.t("最近有什么异常？")], id: \.self) { prompt in
                    Button {
                        question = prompt
                        Task { await askQuestion() }
                    } label: {
                        Text(prompt)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .disabled(loading)
                }
            }
        }
        if loading && loadingMode == .ask {
            loadingView(L10n.t("正在根据本机用量回答…"))
        } else if let answer {
            answerBox(answer, key: "ask")
            HStack {
                if let q = answer.question {
                    Text("Q: " + q)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                Text(answer.provider.displayName)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                copyButton(answer.text, key: "ask")
            }
        } else if let errorMessage {
            errorView(errorMessage)
        }
    }

    // MARK: - 组件

    private func loadingView(_ text: String) -> some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.vertical, 12)
    }

    private var emptyOrError: some View {
        Group {
            if let errorMessage {
                errorView(errorMessage)
            } else {
                Text(L10n.t("点击下方按钮，使用本机已登录的 AI 工具生成使用复盘。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func answerBox(_ result: AIAnalysisResult, key: String) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            AIAnswerText(text: result.text)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 280)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func copyButton(_ text: String, key: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = key
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if copied == key { copied = nil }
            }
        } label: {
            Label(copied == key ? L10n.t("已复制") : L10n.t("复制"), systemImage: copied == key ? "checkmark" : "doc.on.doc")
                .font(.caption2)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }

    // MARK: - 动作

    private func generateReview() async {
        guard !loading, !providers.isEmpty else { return }
        loading = true
        loadingMode = .review
        errorMessage = nil
        do {
            review = try await model.runAIAnalysis(question: nil, tool: tool, project: project)
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
        loadingMode = nil
    }

    private func askQuestion() async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !loading, !providers.isEmpty else { return }
        loading = true
        loadingMode = .ask
        errorMessage = nil
        do {
            answer = try await model.runAIAnalysis(question: q, tool: tool, project: project)
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
        loadingMode = nil
    }
}

/// 轻量 Markdown 渲染：保留换行、粗体、行内代码，支持选中复制。
private struct AIAnswerText: View {
    let text: String

    var body: some View {
        Group {
            if let attributed = try? AttributedString(
                markdown: text,
                options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                Text(attributed)
            } else {
                Text(text)
            }
        }
        .font(.system(size: 12))
        .lineSpacing(3)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
