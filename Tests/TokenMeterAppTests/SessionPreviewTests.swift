#if os(macOS)
import XCTest
@testable import TokenMeterApp

final class SessionPreviewTests: XCTestCase {
    func testOnlySupportedFormatsReadSnippets() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for tool in ["Antigravity", "OpenMausBot", "Oh My Pi", "CodeBuddy", "unknown"] {
            XCTAssertNil(SessionPreviewLoader.Format(rawValue: tool))
        }
        let samples = [
            ("Codex", #"{"type":"event_msg","payload":{"type":"user_message","message":"test"}}"#),
            ("Claude Code", #"{"type":"user","message":{"content":"test"}}"#),
            ("WorkBuddy", #"{"role":"user","content":"test"}"#),
            ("DSH", #"{"type":"user","text":"test"}"#)
        ]
        for (tool, record) in samples {
            try record.write(to: file, atomically: true, encoding: .utf8)
            let format = try XCTUnwrap(SessionPreviewLoader.Format(rawValue: tool))
            XCTAssertEqual(SessionPreviewLoader.snippet(tool: format, paths: [file.path]), "test")
        }
    }
}
#endif
