#if os(macOS)
import Foundation

/// 仅供本机「会话排行」弹窗展示的轻量标题/摘要提取：只读首个可读 `.jsonl` 的头部 64 KB，
/// 不全量解压 `.zst`，不落盘、不进入导出/CLI 报告。
enum SessionPreviewLoader {
    enum Format: String, Sendable {
        case codex = "Codex", claude = "Claude Code", workBuddy = "WorkBuddy", dsh = "DSH"
    }

    static func snippet(tool: Format, paths: [String]) -> String? {
        for path in paths {
            guard !path.hasSuffix(".zst"), !path.hasSuffix(".zstd"),
                  let data = readHead(path, maxBytes: 65_536),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                continue
            }
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = String(rawLine)
                if let extracted = extractPrompt(line: line, tool: tool) {
                    return extracted
                }
            }
        }
        return nil
    }

    private static func readHead(_ path: String, maxBytes: Int) -> Data? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        return try? fh.read(upToCount: maxBytes)
    }

    private static func extractPrompt(line: String, tool: Format) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        switch tool {
        case .codex:
            if obj["type"] as? String == "event_msg",
               let payload = obj["payload"] as? [String: Any],
               payload["type"] as? String == "user_message",
               let msg = payload["message"] as? String {
                return cleanSnippet(msg)
            }
            if obj["type"] as? String == "response_item",
               let payload = obj["payload"] as? [String: Any],
               payload["role"] as? String == "user",
               let content = payload["content"] {
                return cleanSnippet(firstText(in: content))
            }
        case .claude:
            if obj["type"] as? String == "user",
               let message = obj["message"] as? [String: Any],
               let content = message["content"] {
                return cleanSnippet(firstText(in: content))
            }
        case .workBuddy, .dsh:
            if let role = obj["role"] as? String, role == "user" {
                return cleanSnippet(firstText(in: obj["content"]) ?? (obj["text"] as? String))
            }
            if obj["type"] as? String == "user", let text = firstText(in: obj["content"]) ?? (obj["text"] as? String) {
                return cleanSnippet(text)
            }
        }
        return nil
    }

    private static func firstText(in value: Any?) -> String? {
        if let s = value as? String { return s }
        if let arr = value as? [[String: Any]] {
            for item in arr {
                let kind = item["type"] as? String
                if kind == "input_text" || kind == "text" || kind == nil,
                   let text = item["text"] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    // 跳过 Codex/Claude 系统上下文注入块
                    if trimmed.hasPrefix("<environment_context>") || trimmed.hasPrefix("<user_instructions>") {
                        continue
                    }
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func cleanSnippet(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.hasPrefix("<") { return nil }
        return collapsed.count > 30 ? String(collapsed.prefix(29)) + "…" : collapsed
    }
}
#endif
