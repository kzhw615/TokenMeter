#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class AntigravityCommandTests: XCTestCase {
    private func runCLI(_ body: String, timeout: TimeInterval = 4) throws -> ProviderQuota {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let command = "#!/bin/sh\n[ \"$*\" = 'usage --json' ] || exit 2\n" + body + "\n"
        try command.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return SubscriptionQuota.fetchAntigravity(executable: file.path, timeout: timeout)
    }

    func testDrainsOutputBeforeExitAndHandlesNonzeroExit() throws {
        let q = try runCLI(#"""
        printf '%1500000s' ''
        printf '%s' '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.5}]}]}}}'
        """#)
        XCTAssertEqual(q.status, .ok)
        XCTAssertEqual(q.groups.first?.windows.first?.remainingPercent, 50)
        let error = try runCLI(#"""
        printf '%150000s' ''
        printf '%s' '{"status":"ERROR","response":"login"}'
        exit 1
        """#)
        XCTAssertEqual(error.status, .needsLogin)
    }

    func testTimeoutCoversBothEOFAndProcessExit() throws {
        for script in ["exec 1>&-; exec /bin/sleep 4", "/bin/sleep 2 & exit 0"] {
            let start = Date()
            let result = try runCLI(script, timeout: 0.15)
            XCTAssertEqual(result.status, .failed)
            XCTAssertEqual(result.message, "Antigravity 额度读取超时")
            XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        }
    }

    func testExcessiveOutputReturnsNoPartialData() throws {
        let json = #"{"status":"ERROR","response":"login"}"#
        let padding = 8 * 1_048_576 - json.utf8.count
        let exact = try runCLI("printf '%\(padding)s%s' '' '\(json)'")
        XCTAssertEqual(exact.status, .needsLogin)
        let result = try runCLI("printf '%\(padding + 1)s%s' '' '\(json)'")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.message, "Antigravity 额度读取失败")
        XCTAssertTrue(result.groups.isEmpty)
    }
}
#endif
