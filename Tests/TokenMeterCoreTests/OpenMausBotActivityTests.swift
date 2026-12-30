#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class OpenMausBotActivityTests: XCTestCase {
    func testActivityStopsAtFirstMatchAndPreservesUnreadFallback() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        func write(_ file: String, content: String = "", age: Double = 120) throws {
            let url = dir.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        func state() -> Int? { ActivityDetector.openMausBotState(base: dir.path, now: now) }
        let sources = ["native/a/b.ndjson", "usage/a.jsonl", "decisions/c.ndjson",
                       "messages.db-wal", "runtime.db-wal", "messages.db", "runtime.db"]
        try write("usage/heartbeat.json", age: 0)
        try write("native/demo.jsonl.tmp", age: 0)
        for path in sources { try write(path) }
        XCTAssertNil(state())
        for invalid in ["{", "{}"] {
            try write("bots.json", content: invalid)
            XCTAssertNil(state())
        }
        try write("bots.json", content: "[]")
        XCTAssertEqual(state(), 2)
        try write("bots.json", content: #"[{"unread":true}]"#)
        XCTAssertEqual(state(), 1)
        for path in sources {
            for age in [45.01, 45, 44.99, -10] {
                try write(path, age: age)
                XCTAssertEqual(state(), age > 45 ? 1 : 0, path)
            }
            try write(path)
        }
        var calls = 0
        XCTAssertTrue(ActivityDetector.hasOpenMausBotTouch(base: dir.path) { _ in
            calls += 1
            return true
        })
        XCTAssertEqual(calls, 1)
        calls = 0
        XCTAssertFalse(ActivityDetector.hasOpenMausBotTouch(base: dir.path) { _ in
            calls += 1
            return false
        })
        XCTAssertEqual(calls, sources.count)
    }
}
#endif
