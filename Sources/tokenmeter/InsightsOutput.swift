import Foundation
import TokenMeterCore

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    } catch {
        FileHandle.standardError.write(Data("JSON 编码失败\n".utf8))
        exit(1)
    }
}

private func signedUSD(_ amount: Double) -> String {
    String(format: "%+.6f USD", amount)
}

func printInsights(_ result: UsageInsights) {
    print("TokenMeter · \(result.range.label) · \(result.total.tokens) tokens · \(Fmt.cost(result.total.cost))")
    if let change = result.comparison, let start = result.previousStart, let end = result.previousEnd {
        let cutoff = result.completedHours.map { "，双方仅计 00:00 至 \($0):00" } ?? ""
        print("对比 \(start) 至 \(end)\(cutoff) · \(signedUSD(change.delta))")
        let groups = [("项目", result.projects), ("工具", result.tools), ("模型", result.models),
                      ("项目 · 工具 · 模型", result.combinations)]
        for (name, rows) in groups where !rows.isEmpty {
            print("\n\(name) · 按变动绝对值")
            for row in rows {
                print("  \(row.name)   \(signedUSD(row.delta))\(row.isNew ? "（新增）" : "")   \(row.previous.tokens) → \(row.current.tokens) tokens")
            }
        }
    } else {
        print(result.completedHours == 0 ? "暂无完整小时" : "全部历史无上一周期")
    }
    print("\n缓存净节省 \(signedUSD(result.cache.netSaving)) · 读取 \(signedUSD(result.cache.readSaving)) · 写入 \(signedUSD(result.cache.writeSaving))")
    for row in result.cacheByModel { print("  \(row.model)   \(signedUSD(row.netSaving))") }
    if !result.unpricedModels.isEmpty { print("未定价，未计入估算 · \(result.unpricedModels.joined(separator: "、"))") }
}

func unassignedReasonTitle(_ r: UnassignedReason?) -> String {
    switch r ?? .unknown {
    case .ephemeral: return "临时目录"
    case .home: return "家目录"
    case .toolDir: return "工具/任务目录"
    case .unknown: return "未知项目"
    }
}

func printSessions(_ result: SessionRanking) {
    print("TokenMeter · \(result.range.label) · \(result.sessionCount) 个可识别会话 · 覆盖 \(result.attributedTokens)/\(result.totalTokens) tokens")
    for row in result.sessions {
        var label: String
        if row.projects == ["-"] {
            label = unassignedReasonTitle(row.unassigned)
        } else {
            label = row.projects.map { $0 == "-" ? "未归属" : $0 }.joined(separator: ", ")
        }
        if row.inferred == true { label += "（推断）" }
        let unpriced = row.usage.unpricedRequests > 0 ? "（含未定价请求）" : ""
        print("  \(row.id)  \(row.tool) · \(label)  \(row.usage.tokens) tokens  \(Fmt.cost(row.usage.cost))\(unpriced)  \(row.usage.requests) 次")
        print("                \(row.models.joined(separator: ", "))")
    }
    if !result.unattributedTools.isEmpty {
        print("含无法归属到单次会话的用量 · \(result.unattributedTools.joined(separator: "、"))")
    }
}


// MARK: - 订阅额度（tokenmeter quota）

/// 终端里的订阅额度：每个服务列出套餐、各窗口剩余百分比与本地重置时间。
func printQuota(_ providers: [ProviderQuota]) {
    let now = Date()
    let df = DateFormatter()
    df.locale = Locale(identifier: "zh_CN")
    df.dateFormat = "MM-dd HH:mm"
#if os(macOS)
    let advices = QuotaAdvisor.advice(for: providers, now: now)
#endif
    for p in providers {
        let plan = p.plan.map { "（\($0)）" } ?? ""
        print("\(p.displayName)\(plan)")
        if p.status == .ok, !p.groups.isEmpty {
            for g in p.groups {
                if p.groups.count > 1 { print("  \(g.title)") }
                for w in g.windows {
                    var bits: [String] = []
                    if let r = w.remainingPercent {
                        var s = "剩余 \(Int(r.rounded()))%"
                        if let u = w.usedPercent { s += "（已用 \(Int(u.rounded()))%）" }
                        bits.append(s)
                    }
                    if let reset = w.resetAt {
                        if reset <= now { bits.append("已到重置时间") }
                        else { bits.append("重置 \(df.string(from: reset))（\(relativeQuotaTime(reset.timeIntervalSince(now)))后）") }
                    } else if let r = w.remainingPercent, r >= 99.5 {
                        bits.append("尚未使用")
                    } else {
                        bits.append("重置时间未知")
                    }
                    let label = quotaWindowLabel(w)
                    let indent = p.groups.count > 1 ? "    " : "  "
                    print("\(indent)\(pad(label, 14)) \(bits.joined(separator: " · "))")
#if os(macOS)
                    if let advice = advices.first(where: { $0.groupID == g.id && $0.window.id == w.id }),
                       let hint = cliAdvisorLine(advice) {
                        print("\(indent)               ↳ \(hint)")
                    }
#endif
                }
            }
        } else if p.status == .ok {
            print("  订阅接口没有返回额度窗口")
        } else {
            print("  \(p.message ?? "暂时无法读取额度")")
        }
        if let warning = p.warning { print("  ⚠︎ \(warning)") }
    }
}

#if os(macOS)
private func cliAdvisorLine(_ advice: QuotaAdvice) -> String? {
    switch advice.pace {
    case .underused:
        let p = Int((advice.projectedRemainingPercent ?? 0).rounded())
        return "额度助手：按当前速度预计到重置还剩 \(p)%（可能用不完）"
    case .tight:
        return "额度助手：按当前速度可能提前用完"
    case .balanced:
        let p = Int((advice.projectedRemainingPercent ?? 0).rounded())
        return "额度助手：节奏正常，预计剩余 \(p)%"
    case .unknown:
        return nil
    }
}

func printLiveBoard(_ board: LiveBoard) {
    let time = DateFormatter()
    time.locale = Locale(identifier: "en_US_POSIX")
    time.dateFormat = "HH:mm:ss"
    print("TokenMeter · 实时指挥台 · \(time.string(from: board.generatedAt))")
    print(String(repeating: "-", count: 64))
    if board.activeTools.isEmpty {
        print("当前没有运行中的工具")
    } else {
        print("运行中：")
        for tool in board.activeTools {
            let age = tool.lastActive.map { " · 最后活动 \(relativeQuotaTime(board.generatedAt.timeIntervalSince($0)))前" } ?? ""
            print("  ● \(pad(tool.name, 16)) 今日 \(Fmt.tokens(tool.todayTokens)) · \(Fmt.cost(tool.todayCost))\(age)")
        }
    }
    if !board.warnings.isEmpty {
        print("异常提示：")
        for w in board.warnings { print("  ⚠︎ \(w.message)") }
    }
    if !board.sessions.isEmpty {
        print("活跃与近期会话：")
        for s in board.sessions {
            let mark = s.isActive ? "●" : "○"
            let name = s.project == "-" ? "未归属" : s.project
            let age = relativeQuotaTime(board.generatedAt.timeIntervalSince(s.lastActive))
            print("  \(mark) \(pad(name, 18)) \(s.tool) · \(s.models.joined(separator: "/")) · \(Fmt.tokens(s.tokens)) · \(Fmt.cost(s.cost)) · \(s.requests) 次 · \(age)前")
            if let title = s.title, !title.isEmpty { print("      “\(title)”") }
        }
    }
}

func printSubscriptions(_ report: SubscriptionSummary) {
    print("TokenMeter · 订阅回本 · 各订阅按当前扣费周期")
    print(String(repeating: "-", count: 64))
    if report.isEmpty {
        print("还没有配置订阅。可在 App 设置 →「跨工具订阅套餐」或「订阅制工具」添加。")
        return
    }
    let roi = report.overallROI.map { String(format: "%.1f×", $0) } ?? "—"
    let saveText = report.netSaving >= 0 ? "净省 \(Fmt.cost(report.netSaving))" : "未回本 \(Fmt.cost(-report.netSaving))"
    print("合计：本周期等效 \(Fmt.cost(report.totalEquivalentCost)) · 月费 \(Fmt.cost(report.totalMonthlyFee)) · 回本 \(roi) · \(saveText)")
    if !report.plans.isEmpty {
        print("跨工具套餐：")
        for p in report.plans {
            let pRoi = p.roi.map { String(format: "%.1f×", $0) } ?? "—"
            let head = "  " + pad(p.name, 16) + " " + pad(p.provider, 14)
            let cycleText = "周期 \(p.cycle.rangeLabel)（\(cycleResetLabel(p.cycle))）"
            let valueText = "月费 \(Fmt.cost(p.monthlyFee)) · 等效 \(Fmt.cost(p.equivalentCost)) · 回本 \(pRoi)"
            print(head + " " + cycleText + " · " + valueText)
            if !p.byTool.isEmpty {
                print("      " + p.byTool.map { "\($0.tool) \(Fmt.cost($0.equivalentCost))" }.joined(separator: " · "))
            }
        }
    }
    if !report.tools.isEmpty {
        print("单工具订阅：")
        for t in report.tools {
            let tRoi = t.roi.map { String(format: "%.1f×", $0) } ?? "—"
            let covered = t.planCoveredCost >= 0.005 ? " · 套餐已覆盖 \(Fmt.cost(t.planCoveredCost))" : ""
            let head = "  " + pad(t.tool, 16)
            let cycleText = "周期 \(t.cycle.rangeLabel)（\(cycleResetLabel(t.cycle))）"
            let valueText = "月费 \(Fmt.cost(t.monthlyFee)) · 等效 \(Fmt.cost(t.equivalentCost)) · 回本 \(tRoi)\(covered)"
            print(head + " " + cycleText + " · " + valueText)
        }
    }
}

private func cycleResetLabel(_ cycle: SubscriptionCycle) -> String {
    if cycle.hasTimeOfDay {
        return "每月 \(cycle.anchorDay) 日 \(cycle.timeText) 重置"
    }
    return "每月 \(cycle.anchorDay) 日重置"
}
#endif

private func quotaWindowLabel(_ w: QuotaWindow) -> String {
    switch w.kind {
    case .weekly: return "每周额度"
    case .monthly: return "每月额度"
    case .fiveHour: return "5 小时额度"
    case .daily: return "每日额度"
    case .hourly: return "每小时额度"
    case .other:
        guard let m = w.windowMinutes, m > 0 else { return "额度" }
        if m % 1440 == 0 { return "\(m / 1440) 天额度" }
        if m % 60 == 0 { return "\(m / 60) 小时额度" }
        return "\(m) 分钟额度"
    }
}

private func relativeQuotaTime(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    if total < 60 { return "不到 1 分钟" }
    let days = total / 86400, hours = (total % 86400) / 3600, mins = (total % 3600) / 60
    if days > 0 { return "\(days) 天 \(hours) 小时" }
    if hours > 0 { return "\(hours) 小时 \(mins) 分钟" }
    return "\(mins) 分钟"
}
