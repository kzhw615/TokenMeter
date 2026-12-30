#if os(macOS)
import SQLite3
import XCTest
@testable import TokenMeterCore

final class SourceDatabaseTests: XCTestCase {
    func testOpenNeverCreatesAMissingFileAndDefaultsToReadOnly() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertNil(SourceDatabase.open(file.path))
        XCTAssertNil(SourceDatabase.open(file.path, flags: SQLITE_OPEN_READWRITE))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let db = try XCTUnwrap(SourceDatabase.open(file.path))
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_db_readonly(db, "main"), 1)
        XCTAssertEqual(sqlite3_exec(db, "SELECT 1", nil, nil, nil), SQLITE_OK)
    }
}
#endif
