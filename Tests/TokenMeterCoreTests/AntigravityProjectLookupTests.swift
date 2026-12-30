#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class AntigravityProjectLookupTests: XCTestCase {
    func testLoadsOnlyNeededProfilesInFallbackOrder() {
        typealias Name = ProjectName.Resolution
        let bases = ["early", "other", "local", "late", "unused"]
        let unknown = Name(name: "-", unassigned: .ephemeral)
        var profiles: [String: [String: Name]] = [
            "early": ["x": Name(name: "First"), "y": unknown, "z": Name(name: "Foreign")],
            "other": ["x": Name(name: "Second"), "w": Name(name: "Own")],
            "local": ["z": unknown],
            "late": ["y": Name(name: "Late")]
        ]
        var reads: [String] = []
        func lookup(_ ids: [String]) -> [String: Name]? {
            reads.removeAll()
            var files = ["w": (base: "other", path: "w")]
            for id in ids { files[id] = ("local", id) }
            return AntigravitySource.projectMaps(bases: bases, chosen: files) { base in
                reads.append(base)
                return profiles[base] ?? [:]
            }["local"]
        }

        XCTAssertEqual(lookup(["z"]), ["z": unknown])
        XCTAssertEqual(reads, ["other", "local"])
        XCTAssertEqual(lookup(["x", "y", "z"]), ["x": Name(name: "First"), "y": Name(name: "Late"), "z": unknown])
        XCTAssertEqual(reads, ["other", "local", "early", "late"])
        profiles["local"] = [:]
        XCTAssertEqual(lookup(["x", "absent"]), ["x": Name(name: "First")])
        XCTAssertEqual(reads, ["other", "local", "early", "late", "unused"])
        profiles["early"] = [:]
        XCTAssertEqual(lookup(["x"]), ["x": Name(name: "Second")])
        XCTAssertEqual(reads, ["other", "local", "early"])
    }
}
#endif
