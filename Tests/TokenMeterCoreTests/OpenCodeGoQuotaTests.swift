#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class OpenCodeGoQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_893_456_000)
    private let limits = #"""
    {"workspace":{"id":"private-workspace","name":"private-name","usageURL":"private-url"},
     "go":{"rolling":{"percent":0,"limited":false,"resetsAt":1893474000000},
           "weekly":{"percent":2.5,"limited":false,"resetsAt":1893974400000},
           "monthly":{"percent":35,"limited":false,"resetsAt":1896134400123}},
     "budgets":[{"spent":999,"limit":1000,"name":"private-budget"}]}
    """#

    private func parse(_ json: String) throws -> ProviderQuota {
        try SubscriptionQuota.parseOpenCodeGo(Data(json.utf8), now: now)
    }

    func testReadsOnlyGoFromCLIEnvelopeAndConvertsMilliseconds() throws {
        let q = try parse(#"{"data":\#(limits)}"#)
        XCTAssertEqual(q, try parse(limits))
        XCTAssertEqual(q.providerID, "opencode-go")
        XCTAssertEqual(q.displayName, "OpenCode Go")
        XCTAssertEqual(q.status, .ok)
        XCTAssertEqual(q.updatedAt, now)
        XCTAssertEqual(q.groups.count, 1)
        let windows = try XCTUnwrap(q.groups.first?.windows)
        XCTAssertEqual(windows.map(\.kind), [.fiveHour, .weekly, .monthly])
        XCTAssertEqual(windows.map(\.windowMinutes), [300, 10_080, nil])
        XCTAssertEqual(windows.map(\.remainingPercent), [100, 97.5, 65])
        XCTAssertEqual(windows.map(\.usedPercent), [0, 2.5, 35])
        XCTAssertEqual(windows.map(\.resetAt), [1_893_474_000, 1_893_974_400, 1_896_134_400.123].map(Date.init(timeIntervalSince1970:)))
        let encoded = try JSONEncoder().encode(q)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-"))
        XCTAssertEqual(try JSONDecoder().decode(ProviderQuota.self, from: encoded), q)
    }

    func testLimitedWindowOverridesRounding() throws {
        let response = limits.replacingOccurrences(of: #""percent":2.5,"limited":false"#,
                                                   with: #""percent":99.9,"limited":true"#)
        let q = try parse(response)
        XCTAssertEqual(q.groups.first?.windows.map(\.remainingPercent), [100, 0, 65])
    }

    func testSignedOutAndBudgetOnlyNeverImplyGo() throws {
        for json in ["null", #"{"data":null}"#] {
            let q = try parse(json)
            XCTAssertEqual(q.status, .needsLogin)
            XCTAssertTrue(q.groups.isEmpty)
        }
        let q = try parse(#"{"data":{"workspace":{"id":"private-id"},"budgets":[{"percent":10}]}}"#)
        XCTAssertEqual(q.status, .unavailable)
        XCTAssertTrue(q.groups.isEmpty)
    }

    func testBadOrIncompletePayloadDoesNotBecomeAFullRing() {
        for json in ["", "{}", #"{"data":{"error":"failed"}}"#,
                     limits.replacingOccurrences(of: "monthly", with: "unknown"),
                     limits.replacingOccurrences(of: "2.5", with: "-1"),
                     limits.replacingOccurrences(of: "2.5", with: "200"),
                     limits.replacingOccurrences(of: "1893474000000", with: "1893474000")] {
            XCTAssertThrowsError(try parse(json))
        }
    }

    private func runCLI(_ script: String, timeout: TimeInterval = 3) throws -> ProviderQuota {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent(".opencode/bin/opencode")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/sh\n" + script + "\n").write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let path = try XCTUnwrap(SubscriptionQuota.openCodeExecutable(environment: ["HOME": dir.path]))
        XCTAssertEqual(path, cli.path)
        return SubscriptionQuota.fetchOpenCodeGo(now: now, executable: path, timeout: timeout)
    }

    func testStandaloneCommandAndLargeResponseDoNotBlock() throws {
        let result = try runCLI("""
        [ "$*" = "api --standalone --log-level none experimental.usage.limits" ] || exit 2
        [ "$PWD" = / ] && [ "$OPENCODE_DISABLE_PROJECT_CONFIG" = 1 ] || exit 3
        printf '%150000s' ''
        printf '%s' '\(limits)'
        """)
        XCTAssertEqual(result, try parse(limits))
    }

    func testErrorsNeverEchoCLIOutputOrKeepPartialResults() throws {
        for script in ["echo private-output; echo private-secret >&2; exit 1",
                       "echo private-error", "printf '%s' '\(limits)'; exit 1",
                       "printf '%1100000s' ''"] {
            let result = try runCLI(script)
            XCTAssertEqual(result.status, .failed)
            XCTAssertTrue(result.groups.isEmpty)
            XCTAssertFalse(try XCTUnwrap(result.message).contains("private"))
        }
    }

    func testTimeoutAlsoCoversChildWithClosedOutput() throws {
        for script in ["exec /bin/sleep 15", "exec 1>&-; exec /bin/sleep 15"] {
            let start = Date()
            let result = try runCLI(script, timeout: 0.15)
            XCTAssertEqual(result.status, .failed)
            XCTAssertEqual(result.message, "OpenCode Go 额度读取超时")
            XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        }
    }
}
#endif
