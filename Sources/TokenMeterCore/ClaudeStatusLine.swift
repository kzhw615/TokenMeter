#if os(macOS)
import Foundation
import Darwin

/// 仅在用户打开接入页或确认更改时访问 Claude Code 的用户设置。
/// 原命令留在同一配置项中，不额外保存设置副本，也不在 TokenMeter 中执行原命令。
public struct ClaudeStatusLine {
    public enum State { case available, existing, connected }
    public enum Failure: Error { case missing, unsupported, changed, write }

    public static var settingsURL: URL {
        let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        let root = home.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() + "/.claude"
        return URL(fileURLWithPath: root).appendingPathComponent("settings.json")
    }

    private let file: URL
    private let executable: URL
    private let connection: URL
    private let cache: URL
    private let original: Data?
    private let root: [String: Any]
    private let line: [String: Any]?
    private static let marker = "# TokenMeter Claude quota v1 "

    public init(file: URL = settingsURL, executable: URL,
                connection: URL = ClaudeQuota.connectionURL, cache: URL = ClaudeQuota.cacheURL) throws {
        self.file = file
        self.executable = executable
        self.connection = connection
        self.cache = cache
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable.path),
              fm.fileExists(atPath: file.deletingLastPathComponent().path) else { throw Failure.missing }
        original = try Self.contents(file)
        guard let json = try? JSONSerialization.jsonObject(with: original ?? Data("{}".utf8)) as? [String: Any]
        else { throw Failure.unsupported }
        root = json
        line = json["statusLine"] as? [String: Any]
        if json["statusLine"] != nil {
            guard line?["type"] as? String == "command", let command = line?["command"] as? String,
                  !command.isEmpty else { throw Failure.unsupported }
            if command.contains("claude-statusline") && restored(command) == nil { throw Failure.unsupported }
        }
    }

    private static func contents(_ url: URL) throws -> Data? {
        let fm = FileManager.default
        do {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? Int ?? 0) <= 2_000_000 else { throw Failure.unsupported }
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func wrapped(_ prior: String?, id: UUID, path: String) -> String {
        let bin = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let start = Self.marker + id.uuidString + "\nif [ -x \(bin) ]; then \(bin) claude-statusline --connection \(id.uuidString)"
        guard let prior else { return start + "; fi" }
        // App 被移动或卸载时仍将原始输入交给旧命令。子 shell 保留管道、复合命令和多行脚本的语义。
        return start + " --forward; else /bin/cat; fi | (\n" + prior + "\n)"
    }

    /// 用配置中原有的安装路径复核包装格式，移动 App 后也能安全还原。
    private func restored(_ command: String) -> String? {
        guard command.hasPrefix(Self.marker),
              let id = UUID(uuidString: String(command.dropFirst(Self.marker.count).prefix(36))),
              let begin = command.range(of: "\nif [ -x '")?.upperBound,
              let end = command[begin...].range(of: "' ]; then ")?.lowerBound else { return nil }
        let path = command[begin..<end].replacingOccurrences(of: "'\\''", with: "'")
        guard path.hasPrefix("/") else { return nil }
        if command == wrapped(nil, id: id, path: path) { return "" }
        let prefix = wrapped("", id: id, path: path).dropLast(2)
        guard command.hasPrefix(prefix), command.hasSuffix("\n)") else { return nil }
        let prior = String(command.dropFirst(prefix.count).dropLast(2))
        return prior.isEmpty ? nil : prior
    }

    public var state: State {
        guard let command = line?["command"] as? String else { return .available }
        return restored(command) == nil ? .existing : .connected
    }

    /// 预览后如果文件发生变化，放弃这次写入。临时文件仅当前用户可读写。
    public func apply() throws {
        var result = root
        let id = UUID()
        var entry = line ?? ["type": "command"]
        let command = entry["command"] as? String
        if let command, let previous = restored(command) {
            if previous.isEmpty {
                guard entry.count == 2 else { throw Failure.changed }
                result.removeValue(forKey: "statusLine")
            } else {
                entry["command"] = previous
                result["statusLine"] = entry
            }
        } else {
            entry["command"] = wrapped(command, id: id, path: executable.path)
            result["statusLine"] = entry
        }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".tokenmeter-\(UUID().uuidString).tmp")
        let fm = FileManager.default
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.write
        }
        defer { try? fm.removeItem(at: tmp) }
        let output = try FileHandle(forWritingTo: tmp)
        try output.write(contentsOf: data)
        try output.close()
        try fm.createDirectory(at: connection.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ClaudeQuota.withConnectionLock(connection) {
            guard try Self.contents(file) == original else { throw Failure.changed }
            let previous = try Self.contents(connection)
            if fm.fileExists(atPath: cache.path) { try fm.removeItem(at: cache) }
            if state == .connected {
                if previous != nil { try fm.removeItem(at: connection) }
            } else {
                try Data(id.uuidString.utf8).write(to: connection, options: .atomic)
            }
            if rename(tmp.path, file.path) != 0 {
                if let previous { try previous.write(to: connection, options: .atomic) }
                else { try? fm.removeItem(at: connection) }
                throw Failure.write
            }
        }
    }
}
#endif
