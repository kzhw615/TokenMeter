#if os(macOS)
import Foundation

/// 从会话日志解析真实项目目录，只供本机「打开项目文件夹」按钮使用（不进入 JSON/导出）。
/// 以会话头里的 cwd 为准；临时目录、家目录或根目录等容器路径不当作项目文件夹。
public enum SessionProjectDirectory {
    private struct CacheKey: Hashable {
        let tool: String
        let path: String
    }
    private struct CacheValue {
        let mtime: Double?
        let size: Int64?
        let directory: String?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [CacheKey: CacheValue] = [:]

    /// 解析会话对应的真实本地目录；日志里没有可靠 cwd、目录不存在或是容器目录时返回 nil。
    public static func resolve(tool: String, logPath: String, project: String = "-",
                               startedAt: Date? = nil) -> String? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: logPath)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
        let size = (attrs?[.size] as? NSNumber)?.int64Value
        let key = CacheKey(tool: tool, path: logPath)
        lock.lock()
        if let hit = cache[key], hit.mtime == mtime, hit.size == size {
            lock.unlock()
            return hit.directory
        }
        lock.unlock()

        let directory = compute(tool: tool, logPath: logPath, startedAt: startedAt)
        lock.lock()
        if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
        cache[key] = CacheValue(mtime: mtime, size: size, directory: directory)
        lock.unlock()
        return directory
    }

    private static func compute(tool: String, logPath: String, startedAt: Date?) -> String? {
        let raw: String?
        switch tool {
        case "DSH":
            raw = dshDirectory(logPath)
        case "Codex":
            raw = codexDirectory(logPath)
        case "Claude Code":
            raw = claudeDirectory(logPath)
        case "Oh My Pi":
            raw = ompDirectory(logPath)
        case "WorkBuddy":
            raw = workBuddyDirectory(logPath)
        case "CodeBuddy":
            raw = codeBuddyDirectory(logPath, startedAt: startedAt)
        default:
            raw = nil
        }
        guard let raw else { return nil }
        return validDirectory(raw)
    }

    /// 真实存在的目录 → 标准化路径；过滤容器目录，避免把 /tmp、家目录误当成项目。
    private static func validDirectory(_ raw: String) -> String? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if path == "~" { path = NSHomeDirectory() }
        else if path.hasPrefix("~/") { path = NSHomeDirectory() + String(path.dropFirst(1)) }
        guard path.hasPrefix("/") else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let trivial: Set<String> = [
            "/", "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp",
            "/var/folders", "/private/var/folders", "/dev", "/Users", home
        ]
        guard !trivial.contains(standardized) else { return nil }
        return standardized
    }

    /// 读取日志头部文本；zstd/zst 只解压到首行，避免为几十 MB 的会话完整解压。
    private static func readPrefixText(_ path: String, maxBytes: Int = 512 * 1024) -> String? {
        if path.hasSuffix(".zst") || path.hasSuffix(".zstd") {
            guard let data = Zstd.decompressHead(path: path, maxBytes: maxBytes) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func lines(of text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    // MARK: - 各工具会话头 / 列表里的工作目录

    /// DSH：session 头事件带 cwd；增量缓存或旧日志缺失时回退到解码目录名（仅当解码后的目录存在）。
    private static func dshDirectory(_ path: String) -> String? {
        if let text = readPrefixText(path) {
            for line in lines(of: text).prefix(12) where line.contains("\"cwd\"") {
                guard let o = JSONUtil.object(line),
                      JSONUtil.string(o, "type") == "session",
                      let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty else { continue }
                return cwd
            }
        }
        let comps = path.split(separator: "/")
        if comps.count >= 3 {
            let decoded = ProjectName.decodeDshPath(String(comps[comps.count - 3]))
            if validDirectory(decoded) != nil { return decoded }
        }
        return nil
    }

    /// Codex：首行 session_meta.payload.cwd（.jsonl / .jsonl.zst 均可）。
    private static func codexDirectory(_ path: String) -> String? {
        guard let text = readPrefixText(path) else { return nil }
        for line in lines(of: text).prefix(8) where line.contains("\"cwd\"") {
            guard let o = JSONUtil.object(line),
                  let payload = JSONUtil.dict(o, "payload"),
                  let cwd = JSONUtil.string(payload, "cwd"), !cwd.isEmpty else { continue }
            return cwd
        }
        return nil
    }

    /// Claude Code：JSONL 顶层 cwd（通常在最初的系统/用户记录里）。
    private static func claudeDirectory(_ path: String) -> String? {
        guard let text = readPrefixText(path) else { return nil }
        for line in lines(of: text).prefix(80) where line.contains("\"cwd\"") {
            guard let o = JSONUtil.object(line),
                  let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty else { continue }
            return cwd
        }
        return nil
    }

    /// Oh My Pi：会话头 `{"type":"session","cwd":...}`。
    private static func ompDirectory(_ path: String) -> String? {
        guard let text = readPrefixText(path) else { return nil }
        for line in lines(of: text).prefix(80) where line.contains("\"cwd\"") {
            guard let o = JSONUtil.object(line),
                  JSONUtil.string(o, "type") == "session",
                  let cwd = JSONUtil.string(o, "cwd"), !cwd.isEmpty else { continue }
            return cwd
        }
        return nil
    }

    /// WorkBuddy：日志里的 Workspace Folder 提示，或按工作区目录名反查本地工作区数据库。
    private static func workBuddyDirectory(_ path: String) -> String? {
        if let text = readPrefixText(path), let range = text.range(of: "Workspace Folder: ") {
            let rest = text[range.upperBound...]
            let end = rest.firstIndex(where: { $0 == "\n" || $0 == "\r" || $0 == "\\" || $0 == "<" || $0 == "\"" })
                ?? rest.endIndex
            let candidate = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if validDirectory(candidate) != nil { return candidate }
        }
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        for item in WorkBuddySource.projects() {
            let encoded = item.path.hasPrefix("/")
                ? String(item.path.dropFirst()).replacingOccurrences(of: "/", with: "-")
                : item.path
            if encoded == folder, validDirectory(item.path) != nil { return item.path }
        }
        return nil
    }

    /// CodeBuddy：trace 首行的 sessionId → 运行日志首行 `Workspace Path:`。
    private static func codeBuddyDirectory(_ path: String, startedAt: Date?) -> String? {
        guard let text = readPrefixText(path) else { return nil }
        let comps = path.split(separator: "/")
        guard let tracesIndex = comps.lastIndex(of: "traces"), tracesIndex > 0 else { return nil }
        let root = "/" + comps[..<tracesIndex].joined(separator: "/")
        for line in lines(of: text).prefix(8) where line.contains("\"sessionId\"") {
            guard let o = JSONUtil.object(line),
                  JSONUtil.string(o, "type") == "trace_start",
                  let trace = JSONUtil.dict(o, "trace"),
                  let agent = JSONUtil.dict(trace, "agent"),
                  let sid = JSONUtil.string(agent, "sessionId"), !sid.isEmpty else { continue }
            let start = JSONUtil.date(trace, "startedAt") ?? startedAt
            if let workspace = CodeBuddySource.workspacePath(root: root, sessionId: sid, startedAt: start),
               validDirectory(workspace) != nil {
                return workspace
            }
        }
        return nil
    }
}
#endif
