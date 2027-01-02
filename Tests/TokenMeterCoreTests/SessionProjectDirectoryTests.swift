#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class SessionProjectDirectoryTests: XCTestCase {
    private var root: URL!
    private var projectDir: URL!
    private var logsDir: URL!

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("session-dir-\(UUID().uuidString)", isDirectory: true)
        projectDir = root.appendingPathComponent("My Project", isDirectory: true)
        logsDir = root.appendingPathComponent("logs", isDirectory: true)
        try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ relative: String, _ text: String) throws -> String {
        let url = logsDir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    func testResolvesHeaderCwdForMainTools() throws {
        let cwd = projectDir.path
        let escaped = cwd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")

        let dsh = try write("--Users-test-My-Project--/session-1/session.v4.jsonl",
                            "{\"type\":\"session\",\"version\":4,\"cwd\":\"\(escaped)\"}\n{\"type\":\"assistant/message\"}\n")
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "DSH", logPath: dsh), cwd)

        let codex = try write("codex/rollout.jsonl",
                              "{\"type\":\"session_meta\",\"payload\":{\"id\":\"t1\",\"cwd\":\"\(escaped)\"}}\n")
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "Codex", logPath: codex), cwd)

        let claude = try write("claude/session.jsonl",
                               "{\"type\":\"attachment\",\"timestamp\":\"2027-01-02T00:00:00Z\"}\n{\"type\":\"user\",\"cwd\":\"\(escaped)\"}\n")
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "Claude Code", logPath: claude), cwd)

        let omp = try write("omp/session.jsonl",
                            "{\"type\":\"title\",\"title\":\"t\"}\n{\"type\":\"session\",\"version\":3,\"cwd\":\"\(escaped)\"}\n")
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "Oh My Pi", logPath: omp), cwd)
    }

    func testDecompressesZstdHeaderForDshAndCodex() throws {
        guard let zstd = Zstd.zstdPath() else {
            throw XCTSkip("zstd 不可用，跳过压缩会话头测试")
        }
        let cwd = projectDir.path
        let line = "{\"type\":\"session\",\"version\":4,\"cwd\":\"\(cwd)\"}\n{\"type\":\"assistant/message\"}\n"
        let plain = logsDir.appendingPathComponent("plain.jsonl")
        try line.write(to: plain, atomically: true, encoding: .utf8)
        let compressed = logsDir.appendingPathComponent("--Users-test-My-Project--/s-1/session.v4.jsonl.zstd")
        try FileManager.default.createDirectory(at: compressed.deletingLastPathComponent(), withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: zstd)
        p.arguments = ["-q", "-f", plain.path, "-o", compressed.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)

        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "DSH", logPath: compressed.path), cwd)
        let codexLine = "{\"type\":\"session_meta\",\"payload\":{\"id\":\"t1\",\"cwd\":\"\(cwd)\"}}\n"
        let codexPlain = logsDir.appendingPathComponent("codex/plain.jsonl")
        try FileManager.default.createDirectory(at: codexPlain.deletingLastPathComponent(), withIntermediateDirectories: true)
        try codexLine.write(to: codexPlain, atomically: true, encoding: .utf8)
        let codexZst = logsDir.appendingPathComponent("codex/real.jsonl.zst")
        let p2 = Process()
        p2.executableURL = URL(fileURLWithPath: zstd)
        p2.arguments = ["-q", "-f", codexPlain.path, "-o", codexZst.path]
        try p2.run()
        p2.waitUntilExit()
        XCTAssertEqual(p2.terminationStatus, 0)
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "Codex", logPath: codexZst.path), cwd)
    }

    func testWorkBuddyMarkerAndCodeBuddyWorkspaceResolution() throws {
        let cwd = projectDir.path
        let wb = try write("projects/Users-test-Documents-My-Project/session.jsonl",
                           "{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"<system-reminder>\\nWorkspace Folder: \(cwd)\\nNote: test\\n</system-reminder>\"}]}\n")
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "WorkBuddy", logPath: wb), cwd)

        let trace = try write("codebuddy-root/traces/trace_a.jsonl",
                              "{\"type\":\"trace_start\",\"trace\":{\"agent\":{\"sessionId\":\"sid-123\"}}}\n")
        let codebuddyRoot = logsDir.appendingPathComponent("codebuddy-root")
        let log = codebuddyRoot.appendingPathComponent("logs/2027-01-02/foo.log")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "Workspace Path: \(cwd)\n[Info] sid-123 started\n".write(to: log, atomically: true, encoding: .utf8)
        XCTAssertEqual(SessionProjectDirectory.resolve(tool: "CodeBuddy", logPath: trace), cwd)
    }

    func testRejectsMissingTrivialOrUnsupportedDirectories() throws {
        let missing = try write("missing/session.jsonl", "{\"type\":\"session\",\"cwd\":\"\(root.path)/nope\"}\n")
        XCTAssertNil(SessionProjectDirectory.resolve(tool: "DSH", logPath: missing))
        let tmp = try write("tmp/session.jsonl", "{\"type\":\"session\",\"cwd\":\"/tmp\"}\n")
        XCTAssertNil(SessionProjectDirectory.resolve(tool: "DSH", logPath: tmp))
        let home = try write("home/session.jsonl", "{\"type\":\"session\",\"cwd\":\"\(NSHomeDirectory())\"}\n")
        XCTAssertNil(SessionProjectDirectory.resolve(tool: "DSH", logPath: home))
        let unsupported = try write("antigravity/session.jsonl", "{\"type\":\"session\",\"cwd\":\"\(projectDir.path)\"}\n")
        XCTAssertNil(SessionProjectDirectory.resolve(tool: "Antigravity", logPath: unsupported))
    }
}
#endif
