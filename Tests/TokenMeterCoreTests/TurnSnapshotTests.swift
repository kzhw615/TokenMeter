#if os(macOS)
import Darwin
import SQLite3
import XCTest
@testable import TokenMeterCore

final class TurnSnapshotTests: XCTestCase {
    func testCLIActivityAndFullSnapshotHaveCompatibleCacheEntries() throws {
        guard let raw = ProcessInfo.processInfo.environment["TM_TEST_HOME"] else {
            throw XCTSkip("Run Scripts/test_isolated.py")
        }
        let home = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
        let dir = home.appendingPathComponent(".codex")
        let fm = FileManager.default
        guard home.lastPathComponent.hasPrefix("tokenmeter-tests-"),
              home == fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath(),
              dir.path == NSString(string: "~/.codex").expandingTildeInPath else {
            return XCTFail("Expected an isolated home")
        }
        // 部分 SwiftPM 版本让 App 与 Core 共用 HOME。只独占本用例的库，保留其他测试的会话。
        let ownsDirectory = !fm.fileExists(atPath: dir.path)
        if ownsDirectory { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
        defer { if ownsDirectory { _ = rmdir(dir.path) } }
        guard dir.resolvingSymlinksInPath().path == dir.path else { return XCTFail("Unexpected symlink") }
        let path = dir.appendingPathComponent("thread_history_1.sqlite").path
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { return XCTFail("Expected a new test database") }
        close(fd)
        defer { _ = unlink(path) }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        let t = Int(Date().timeIntervalSince1970) + 5
        let now = Date(timeIntervalSince1970: Double(t))
        func active(_ time: Date) -> Bool {
            ActivityDetector.activeSources(now: time,
                                           includeTurnDetails: false,
                                           cliProcesses: ActivityDetector.CLIProcessState()).contains("Codex")
        }
        let sql = """
        CREATE TABLE thread_turns(status TEXT, started_at INTEGER, completed_at INTEGER);
        INSERT INTO thread_turns VALUES ('completed', \(t - 200), \(t - 60));
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        // 一次性名单按原顺序返回，不能把缺失的时间戳留给紧接着运行的 watch。
        var processes = ActivityDetector.CLIProcessState()
        processes.codexExec = true
        processes.openCodeRun = true
        processes.claudePrint = true
        processes.ohMyPi = true
        processes.codebuddy = true
        processes.antigravity = true
        let names = ActivityDetector.activeSourcesOnce(now: now, cliProcesses: processes)
        let expected = ["Claude Code", "Codex", "OpenCode", "Oh My Pi", "CodeBuddy", "Antigravity"]
        XCTAssertEqual(names.filter { expected.contains($0) }, expected)
        XCTAssertTrue(active(now))
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO thread_turns VALUES ('inProgress', \(t), NULL)", nil, nil, nil), SQLITE_OK)
        let later = now.addingTimeInterval(1.499)
        // 新的一次性调用应读到刚写入的任务，同时不替换 watch 正在复用的快照。
        XCTAssertTrue(ActivityDetector.activeSourcesOnce(now: later, cliProcesses: .init()).contains("Codex"))
        XCTAssertFalse(active(later)) // 复用时间戳，窗口仍按本轮时钟判断。
        let full = ActivityDetector.activitySnapshotWithDetails(now: later)
        XCTAssertEqual(full.codexTurn?.running, true)
        XCTAssertEqual(full.codexTurn?.lastActive, now)
        XCTAssertEqual(full.activities.first { $0.name == "Codex" }?.topLevel, now.addingTimeInterval(-60))
        XCTAssertEqual(sqlite3_exec(db, "UPDATE thread_turns SET started_at=0, completed_at=0", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(active(later.addingTimeInterval(1.499)))
        XCTAssertFalse(active(later.addingTimeInterval(1.5))) // 完整快照距现在恰好 1.5 秒，重新查询。
    }
}
#endif
