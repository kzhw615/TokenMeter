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
