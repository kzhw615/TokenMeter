#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class ClaudeQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_893_456_000)
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("settings.json") }
    private var cache: URL { folder.appendingPathComponent("quota.json") }
    private var executable: URL { folder.appendingPathComponent("user's tools/cli") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n/bin/cat\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func receive(_ json: String) throws -> ProviderQuota {
        try ClaudeQuota.receive(Data(json.utf8), at: now, url: cache)
        return ClaudeQuota.read(at: now, url: cache)
    }

    func testIndependentWindowsAndOnlyWhitelistedDataOnDisk() throws {
        let quota = try receive(#"""
        {"session_id":"private-id","cwd":"private-dir","transcript_path":"private-log","rate_limits":{
          "five_hour":{"used_percentage":12.5,"resets_at":1893456060,"name":"private-name"},
          "seven_day":{"used_percentage":100,"resets_at":1893459600},
          "spend_limit":{"used_percentage":90,"resets_at":1893456100,"used_usd":999}}}
        """#)
        XCTAssertEqual(quota.status, .ok)
        XCTAssertEqual(quota.displayName, "Claude Code")
        let windows = try XCTUnwrap(quota.groups.first?.windows)
        XCTAssertEqual(windows.map(\.kind), [.fiveHour, .weekly])
        XCTAssertEqual(windows.map(\.remainingPercent), [87.5, 0])
        XCTAssertEqual(windows.map(\.resetAt), [now.addingTimeInterval(60), now.addingTimeInterval(3600)])
        let saved = try String(contentsOf: cache, encoding: .utf8)
        for key in ["private", "spend_limit", "used_usd", "session_id"] {
            XCTAssertFalse(saved.contains(key))
        }
        let later = ClaudeQuota.read(at: now.addingTimeInterval(60), url: cache)
        XCTAssertEqual(later.groups.first?.windows.map(\.kind), [.weekly])
        XCTAssertEqual(later.updatedAt, now)
        XCTAssertEqual(ClaudeQuota.read(at: now.addingTimeInterval(3600), url: cache).status, .unavailable)
    }

    func testInvalidOrMissingWindowDoesNotRemoveOtherWindow() throws {
        for invalid in ["null", "{}", #"{"used_percentage":-2}"#, #"{"used_percentage":101}"#,
                        #"{"used_percentage":"44"}"#, #"{"used_percentage":9,"resets_at":1893456060000}"#] {
            let q = try receive(#"{"rate_limits":{"five_hour":\#(invalid),"seven_day":{"used_percentage":0}}}"#)
            XCTAssertEqual(q.groups.first?.windows.map(\.remainingPercent), [100])
            XCTAssertNil(q.groups.first?.windows.first?.resetAt)
        }
        XCTAssertEqual(ClaudeQuota.read(at: now.addingTimeInterval(301), url: cache).status, .unavailable)
    }

    func testNoRateLimitsNeverEstimateFromTokensOrGatewaySpend() throws {
        XCTAssertEqual(ClaudeQuota.read(at: now, url: cache).status, .unavailable)
        for invalid in ["{}", #"{"context_window":{"used_percentage":10}}"#,
                        #"{"rate_limits":{"spend_limit":{"used_percentage":60}}}"#] {
            _ = try receive(#"{"rate_limits":{"five_hour":{"used_percentage":50}}}"#)
            XCTAssertEqual(try receive(invalid).status, .unavailable)
            XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        }
        XCTAssertThrowsError(try receive("invalid"))
    }

    private var connection: URL { folder.appendingPathComponent("connection") }
    private func preview() throws -> ClaudeStatusLine {
        try ClaudeStatusLine(file: file, executable: executable, connection: connection, cache: cache)
    }
    private func settings() throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
    }

    func testConnectAndDisconnectWithNoPriorSettings() throws {
        XCTAssertEqual(try preview().state, .available)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try preview().apply()
        XCTAssertEqual(try preview().state, .connected)
        try preview().apply()
        XCTAssertEqual(try settings().count, 0)
    }

    func testWrapperPreservesStdinOutputAndUnrelatedSettingsAndRestoresOriginal() throws {
        let prior = #"{"theme":"light","statusLine":{"type":"command","padding":2,"command":"printf 'custom:'; /bin/cat | /usr/bin/tr 'a-z' 'A-Z'"},"hooks":{"Stop":[]}}"#
        try Data(prior.utf8).write(to: file)
        let initial = try settings()
        XCTAssertEqual(try preview().state, .existing)
        try preview().apply()
        let wrapped = try XCTUnwrap((try settings()["statusLine"] as? [String: Any])?["command"] as? String)
        for installed in [true, false] {
            if !installed { try FileManager.default.removeItem(at: executable) }
            let p = Process(), input = Pipe(), output = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", wrapped]
            p.standardInput = input
            p.standardOutput = output
            try p.run()
            try input.fileHandleForWriting.write(contentsOf: Data("a\nb".utf8))
            try input.fileHandleForWriting.close()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "custom:A\nB")
        }
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try preview().apply()
        XCTAssertEqual(try settings(), initial)
    }

    func testNeverReplaceMalformedUnsupportedConcurrentOrSymlinkedSettings() throws {
        for text in ["{", "[]", #"{"statusLine":{"type":"other"}}"#,
                     #"{"statusLine":{"type":"command","command":"custom claude-statusline"}}"#] {
            try Data(text.utf8).write(to: file)
            XCTAssertThrowsError(try preview())
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        }
        try Data("{}".utf8).write(to: file)
        let plan = try preview()
        let concurrent = Data(#"{"theme":"dark"}"#.utf8)
        try concurrent.write(to: file)
        XCTAssertThrowsError(try plan.apply())
        XCTAssertEqual(try Data(contentsOf: file), concurrent)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: executable)
        XCTAssertThrowsError(try preview())
    }

    func testAppMoveAndLateCallbacksAfterDisconnectAndReconnect() throws {
        let data = Data(#"{"rate_limits":{"five_hour":{"used_percentage":8}}}"#.utf8)
        try preview().apply()
        let oldID = try XCTUnwrap(UUID(uuidString: try String(contentsOf: connection, encoding: .utf8)))
        XCTAssertTrue(try ClaudeQuota.receiveConnected(data, id: oldID, at: now, url: cache, connection: connection))
        let moved = folder.appendingPathComponent("new location")
        try FileManager.default.moveItem(at: executable, to: moved)
        let relocated = try ClaudeStatusLine(file: file, executable: moved, connection: connection, cache: cache)
        XCTAssertEqual(relocated.state, .connected)
        try relocated.apply()
        XCTAssertFalse(try ClaudeQuota.receiveConnected(data, id: oldID, at: now, url: cache, connection: connection))
        try ClaudeStatusLine(file: file, executable: moved, connection: connection, cache: cache).apply()
        XCTAssertFalse(try ClaudeQuota.receiveConnected(data, id: oldID, at: now, url: cache, connection: connection))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }
}
#endif
