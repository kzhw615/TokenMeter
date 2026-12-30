#if os(macOS)
import XCTest
@testable import TokenMeterApp

final class ScanProgressVisibilityTests: XCTestCase {
    @MainActor func testEachViewerCanResumeProgressWithoutRestartingScan() async throws {
        guard ProcessInfo.processInfo.environment["TM_TEST_HOME"] != nil else {
            throw XCTSkip("Run Scripts/test_isolated.py")
        }
        let model = AppModel(startServices: false)
        let progress = model.beginScanProgress()
        defer { model.scanning = false }
        progress.start(total: 100)
        progress.bump(10)
        progress.setLabel("First")
        XCTAssertEqual(model.scanDone, 0)

        model.detailOpen = true
        XCTAssertEqual(model.scanDone, 10)
        XCTAssertEqual(model.scanLabel, "First")
        progress.bump(20)
        model.panelOpen = true
        model.detailOpen = false
        XCTAssertEqual(model.scanDone, 30)
        model.panelOpen = false

        progress.bump(25)
        progress.setLabel("Second")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(model.scanDone, 30)
        model.panelOpen = true
        XCTAssertEqual(model.scanDone, 55)
        XCTAssertEqual(model.scanTotal, 100)
        XCTAssertEqual(model.scanLabel, "Second")
        model.detailOpen = true
        model.panelOpen = false
        progress.bump(10)
        for _ in 0..<60 where model.scanDone != 65 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.scanDone, 65)
        model.detailOpen = false
        XCTAssertTrue(model.scanning)

        model.scanning = false
        let next = model.beginScanProgress()
        XCTAssertEqual(model.scanDone, 0)
        next.bump(3)
        model.detailOpen = true
        XCTAssertEqual(model.scanDone, 3)
        XCTAssertEqual(model.scanLabel, "")
        model.detailOpen = false
    }
}
#endif
