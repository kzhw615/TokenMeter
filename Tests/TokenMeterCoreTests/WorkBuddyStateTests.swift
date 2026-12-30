#if os(macOS)
import SQLite3
import XCTest
@testable import TokenMeterCore

final class WorkBuddyStateTests: XCTestCase {
    func testActivityPrecedenceAndUnreadBoundary() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let now = Date(timeIntervalSince1970: 100_000)
        XCTAssertNil(ActivityDetector.workBuddyState(path: path, now: now))
        XCTAssertNil(ActivityDetector.workBuddyState(path: path, now: now, includeUnread: false))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer {
            sqlite3_close(db)
            try? FileManager.default.removeItem(atPath: path)
        }
        func check(_ sql: String, _ expected: Int, line: UInt = #line) {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, line: line)
            XCTAssertEqual(ActivityDetector.workBuddyState(path: path, now: now), expected, line: line)
            XCTAssertEqual(ActivityDetector.workBuddyState(path: path, now: now, includeUnread: false),
                           expected == 0 ? 0 : 2, line: line)
        }
        check("CREATE TABLE legacy (id INTEGER)", 2)
        check("CREATE TABLE sessions (status TEXT, last_activity_at INTEGER)", 2)
        check("ALTER TABLE sessions ADD COLUMN unread INTEGER", 2)
        check("INSERT INTO sessions (status, unread, last_activity_at) VALUES ('idle', 1, 13600000), ('idle', NULL, 100000000)", 2)
        check("INSERT INTO sessions (status, unread, last_activity_at) VALUES ('idle', 1, 13600001), ('idle', 1, 13600002)", 1)
        check("INSERT INTO sessions (status, unread, last_activity_at) VALUES ('working', 0, 99820000)", 0)
        check("UPDATE sessions SET last_activity_at = 99819999 WHERE status = 'working'", 1)
        check("CREATE TABLE automation_runtime_state (running INTEGER)", 1)
        check("INSERT INTO automation_runtime_state VALUES (NULL), (0), (1), (1)", 0)
    }
}
#endif
