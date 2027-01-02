#if os(macOS)
import Foundation
import TokenMeterCore

struct AIAnalysisResult: Sendable {
    let text: String
    let provider: AIProvider
    let question: String?
    let generatedAt: Date
    let contextCharacters: Int
}

extension AppModel {
    /// 当前可用的本机 AI CLI（只检测可执行文件，不发起请求）。
    nonisolated static func aiAvailableProviders() -> [AIProvider] {
        AIClient.availableProviders()
    }

    /// 根据当前范围/筛选构建 AI 上下文。只包含聚合数字、最多 12 条会话短标题与额度提示，
    /// 不发送完整对话，也不落盘。
    func buildAIDigest(tool: String? = nil, project: String? = nil,
                       now: Date = Date()) async -> (digest: AIUsageDigest, rendered: String) {
        let selectedRange = range
        let scope = UsageScope(tool: tool, project: project, includeCache: includeCache)
        let buckets = scope.filter(lastBuckets)
        let statuses = summariesByRange[selectedRange]?.sourceStatuses ?? []
        let summary = Aggregator.summarize(buckets: buckets, range: selectedRange,
                                           pricing: lastPricing, statuses: statuses, now: now)
        let insights = UsageInsights(buckets: buckets, pricing: lastPricing, range: selectedRange,
                                     scope: scope, now: now, limit: 10)
        let index = await loadSessionsIfNeeded()
        let ranking = SessionRanking(index: index, buckets: buckets, pricing: lastPricing,
                                     range: selectedRange, scope: scope, now: now,
                                     byCost: true, limit: 12)
        let paths = index.localPaths(for: ranking.sessions)
        var briefs: [AISessionBrief] = []
        for row in ranking.sessions {
            var title: String?
            if aiIncludeSessionTitles, let format = SessionPreviewLoader.Format(rawValue: row.tool) {
                title = SessionPreviewLoader.snippet(tool: format, paths: paths[row])
            }
            briefs.append(AISessionBrief(
                tool: row.tool,
                project: row.projects.first ?? "-",
                models: row.models,
                tokens: row.usage.tokens,
                cost: row.usage.cost,
                requests: row.usage.requests,
                title: title))
        }
        var notes: [String] = []
        let advices = QuotaAdvisor.advice(for: quota.providers, now: now)
        let notable = advices.filter { $0.unusedRisk || $0.pace == .underused || $0.pace == .tight }
        for advice in notable.prefix(6) {
            let group = QuotaText.groupTitle(id: advice.groupID, fallback: advice.groupTitle)
            let head = group == advice.providerName ? advice.providerName : advice.providerName + " · " + group
            let remaining = QuotaText.remainingText(advice.window.remainingPercent)
            var line = "额度：\(head) · \(QuotaText.windowTitle(advice.window))\(remaining)"
            if advice.unusedRisk {
                line += " · " + QuotaText.expiryNotice(advice, now: now)
            } else if let pace = QuotaText.advisorLine(advice) {
                line += " · " + pace
            }
            notes.append(line)
        }
        for issue in dataIssues.prefix(3) {
            notes.append("数据体检：\(issue.title) · \(issue.detail)")
        }
        var scopeParts: [String] = []
        if let tool { scopeParts.append("工具=\(tool)") }
        if let project { scopeParts.append("项目=\(project)") }
        let scopeNote = scopeParts.isEmpty ? nil : (L10n.isEnglish ? "Filter: " : "筛选：") + scopeParts.joined(separator: "，")
        let digest = AIUsageDigestBuilder.build(
            summary: summary, includeCache: includeCache, insights: insights,
            scopeNote: scopeNote, sessions: briefs, notes: notes,
            english: L10n.isEnglish, now: now)
        return (digest, digest.render(english: L10n.isEnglish))
    }

    /// 调用本机 AI CLI 生成复盘或回答问题。调用在后台进行，不阻塞主线程。
    func runAIAnalysis(question: String? = nil, tool: String? = nil, project: String? = nil) async throws -> AIAnalysisResult {
        let trimmed = question?.trimmingCharacters(in: .whitespacesAndNewlines)
        let actualQuestion = trimmed?.isEmpty == false ? trimmed : nil
        let provider = try AIClient.resolveProvider(preference: aiProviderPreference)
        let built = await buildAIDigest(tool: tool, project: project)
        let prompt: String
        if let actualQuestion {
            prompt = AIUsagePrompts.askPrompt(question: actualQuestion, digest: built.rendered, english: L10n.isEnglish)
        } else {
            prompt = AIUsagePrompts.reviewPrompt(digest: built.rendered, english: L10n.isEnglish)
        }
        let answer = try await Task.detached(priority: .userInitiated) {
            try AIClient.run(provider: provider, prompt: prompt, timeout: 180)
        }.value
        return AIAnalysisResult(text: answer, provider: provider, question: actualQuestion,
                                generatedAt: Date(), contextCharacters: built.rendered.count)
    }
}
#endif
