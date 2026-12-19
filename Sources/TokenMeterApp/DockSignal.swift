#if os(macOS)
import Foundation

enum DockSignal: Sendable {
    case timestamp, turnDatabase, sessionLock, sessionEvent, hook, workBuddy, bot, process

    private var label: String {
        let en = L10n.isEnglish
        switch self {
        case .timestamp: return en ? "Inferred from recent writes" : "根据最近写入时间推断"
        case .turnDatabase: return en ? "Codex turn database" : "Codex 任务状态库"
        case .sessionLock: return en ? "Session lock and recent log events" : "会话锁与近期日志事件"
        case .sessionEvent: return en ? "Last session event" : "最近会话事件"
        case .hook: return en ? "Claude Code hook" : "Claude Code 钩子事件"
        case .workBuddy: return en ? "WorkBuddy task and unread status" : "WorkBuddy 任务状态与未读回执"
        case .bot: return en ? "Local activity and unread receipts" : "本地事件与未读回执"
        case .process: return en ? "CLI process is running" : "CLI 进程正在运行"
        }
    }

    func description(name: String, state: Int, lastActive: Date?) -> String {
        let status = L10n.t(state == 0 ? "运行中" : state == 1 ? "待阅读" : "空闲")
        var lines = ["\(name) · \(status)"]
        if let lastActive {
            let time = lastActive.formatted(date: .abbreviated, time: .standard)
            lines.append((L10n.isEnglish ? "Last activity · " : "最后活动 · ") + time)
        }
        lines.append((L10n.isEnglish ? "Based on · " : "判断依据 · ") + label)
        return lines.joined(separator: "\n")
    }
}
#endif
