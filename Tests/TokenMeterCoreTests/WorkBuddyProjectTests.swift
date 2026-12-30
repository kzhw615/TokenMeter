import XCTest
@testable import TokenMeterCore

final class WorkBuddyProjectTests: XCTestCase {
    func testProjectVotesMatchStringSearch() {
        let paths = ["/Users/a/X", "/Users/a", "/Users/a", "/Users/Users/x", "/Users/x",
                     "/Users/a/K", "/Users/a/K", "/Users/a/é", "/Users/x\r", "/Volumes/data", "",
                     "/Users/" + String(repeating: "a", count: 65_537)]
        var lines = [
            "/Users/a/X /Users/a/X /Volumes/data", "/Users/Users/x", "/Users/a/Unknown",
            "/Users/a/K", "/Users/a/K", "/Users/a/e\u{301}", "/Users/x\r\n", "a\0/Users/x",
            String(repeating: "x", count: 65_536) + "/Users/a/X", "/Users/other"
        ]
        for size in [65_535, 65_536, 65_537] {
            let tail = "/Users/a/X"
            lines.append(String(repeating: "x", count: size - tail.utf8.count) + tail)
        }
        for n in [0, 1, 2, paths.count] {
            let projects = paths.prefix(n).enumerated().map { (path: $0.element, name: String($0.offset)) }
            var expected: [String: Int] = [:]
            var actual: [String: Int] = [:]
            for line in lines {
                for project in projects where line.contains(project.path) {
                    expected[project.path, default: 0] += 1
                }
                WorkBuddySource.recordProjectHits(in: line, projects: projects, hits: &actual)
                XCTAssertEqual(actual, expected)
            }
        }
    }
}
