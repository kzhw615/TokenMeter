#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class CopilotQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_893_456_000)
    private func parse(_ object: String) throws -> ProviderQuota {
        try SubscriptionQuota.parseCopilot(Data(#"{"jsonrpc":"2.0","id":2,"result":\#(object)}"#.utf8), now: now)
    }

    func testUsesOnlyFiniteCurrentWindowsAndNeverIncludesAccountDetails() throws {
        let result = try parse(#"""
        {"account":"secret-account","details":{"provider":"copilot","email":"private-email"},"meters":[
          {"id":"session","windowDuration":"PT5H","unlimited":false,"percentRemaining":48.125,"resetsAt":"2030-01-01T01:00:00.000Z"},
          {"id":"weekly","windowDuration":"P1W","unlimited":false,"percentRemaining":0,"resetsAt":"2030-01-02T00:00:00Z"},
          {"id":"premium_interactions","windowDuration":"P1M","unlimited":false,"percentRemaining":100},
          {"id":"completions","windowDuration":"P1M","unlimited":false,"percentRemaining":1},
          {"id":"unlimited","unlimited":true,"percentRemaining":null},
          {"id":"missing","unlimited":false,"percentRemaining":null},
          {"id":"old","unlimited":false,"percentRemaining":2,"resetsAt":"2029-12-31T23:59:59Z"},
          {"id":"bad","unlimited":false,"percentRemaining":500}
        ]}
        """#)
        XCTAssertEqual(result.status, .ok)
        XCTAssertEqual(result.displayName, "Copilot CLI")
        let windows = try XCTUnwrap(result.groups.first?.windows)
        XCTAssertEqual(windows.map(\.kind), [.fiveHour, .weekly, .monthly])
        XCTAssertEqual(windows.map(\.remainingPercent), [48.125, 0, 100])
        XCTAssertEqual(windows.map(\.usedPercent), [51.875, 100, 0])
        XCTAssertEqual(windows.map(\.resetAt), [now.addingTimeInterval(3600), now.addingTimeInterval(86400), nil])
        let encoded = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret-account"))
        XCTAssertFalse(encoded.contains("private-email"))
    }

    func testLegacyPremiumRequestsUseReportedPercentageRatherThanOverage() throws {
        let old = #"""
        {"quotaSnapshots":{"premium_interactions":{"isUnlimitedEntitlement":false,"entitlementRequests":300,
        "usedRequests":350,"remainingPercentage":0,"overage":50,"resetDate":"2030-02-01T00:00:00Z"}}}
        """#
        let legacy = try parse(old)
        XCTAssertEqual(legacy.groups.first?.windows.first?.kind, .monthly)
        XCTAssertEqual(legacy.groups.first?.windows.first?.remainingPercent, 0)
        XCTAssertEqual(legacy.groups.first?.windows.first?.resetAt, Date(timeIntervalSince1970: 1_896_134_400))
        for json in [old.replacingOccurrences(of: "false", with: "true"),
                     old.replacingOccurrences(of: "300", with: "0"),
                     old.replacingOccurrences(of: "premium_interactions", with: "completions"),
                     #"{"meters":[]}"#, #"{"quotaSnapshots":{}}"#] {
            let missing = try parse(json)
            XCTAssertEqual(missing.status, .unavailable)
            XCTAssertTrue(missing.groups.isEmpty)
        }
        XCTAssertThrowsError(try parse("{}"))
    }

    func testFiniteSharedLimitStillAppliesOnUnlimitedPlan() throws {
        let quota = try parse(#"{"meters":[{"id":"weekly","windowDuration":"P7D","unlimited":true,"percentRemaining":25}]}"#)
        XCTAssertEqual(quota.groups.first?.windows.first?.remainingPercent, 25)
    }

    func testExplicitRuntimeAndAbsolutePathDirectories() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("custom/copilot")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        XCTAssertEqual(SubscriptionQuota.copilotExecutable(environment: ["HOME": home.path, "COPILOT_CLI_PATH": file.path]), file.path)
        let found = SubscriptionQuota.copilotExecutable(environment: ["HOME": home.path, "PATH": ".:" + file.deletingLastPathComponent().path])
        XCTAssertEqual(found, file.path)
    }

    private func fakeCLI(_ body: String, timeout: TimeInterval = 2) throws -> ProviderQuota {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let path = home.appendingPathComponent(".local/bin/copilot")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        let resolved = try XCTUnwrap(SubscriptionQuota.copilotExecutable(environment: ["HOME": home.path]))
        XCTAssertEqual(resolved, path.path)
        return SubscriptionQuota.fetchCopilot(now: now, executable: resolved, timeout: timeout)
    }

    func testSignedOutDoesNotExposeErrorsOrRetainPreviousQuota() throws {
        let greeting = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":4}}"#
        let error = #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"Not authenticated. private-email"}}"#
        let result = try fakeCLI("""
        printf 'Content-Length: \(greeting.utf8.count)\\r\\n\\r\\n%s' '\(greeting)'
        printf 'Content-Length: \(error.utf8.count)\\r\\n\\r\\n%s' '\(error)'
        /bin/cat >/dev/null
        """)
        XCTAssertEqual(result.status, .needsLogin)
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertFalse(try XCTUnwrap(result.message).contains("private-email"))
    }

    func testBoundsProtocolErrorsAndTimeout() throws {
        for script in ["exit 1", "echo 'secret' >&2; echo 'private'",
                       #"printf 'Content-Length: 50000000\r\n\r\n'"#, "printf '%18000s' ''"] {
            let result = try fakeCLI(script)
            XCTAssertEqual(result.status, .failed)
            XCTAssertFalse(try XCTUnwrap(result.message).contains("private"))
        }
        let start = Date()
        let slow = try fakeCLI("exec /bin/sleep 12", timeout: 0.1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(slow.status, .failed)
        XCTAssertEqual(slow.message, "Copilot CLI 额度读取超时")
    }
}
#endif
