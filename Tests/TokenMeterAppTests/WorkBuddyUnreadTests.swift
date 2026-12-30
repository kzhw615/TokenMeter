#if os(macOS)
import XCTest
@testable import TokenMeterApp

final class WorkBuddyUnreadTests: XCTestCase {
    func testSuppressesOnlyPreviousRunOrExactForegroundBundle() {
        let previous = Date(timeIntervalSince1970: 100)
        let fresh = previous.addingTimeInterval(1)
        func hidden(_ done: Date?, _ exit: Date?, _ front: String?) -> Bool {
            AppModel.hideWorkBuddyUnread(done: done, previousExitAt: exit, frontBundle: front)
        }
        XCTAssertTrue(hidden(previous.addingTimeInterval(-1), previous, nil))
        XCTAssertTrue(hidden(previous, previous, nil))
        XCTAssertFalse(hidden(fresh, previous, nil))
        XCTAssertFalse(hidden(nil, previous, nil))
        XCTAssertFalse(hidden(previous, nil, nil))
        XCTAssertFalse(hidden(fresh, previous, "WorkBuddy"))
        XCTAssertTrue(hidden(fresh, previous, "com.tencent.workbuddy.mac"))
        XCTAssertFalse(hidden(fresh, previous, "com.tencent.workbuddy.mac.helper"))
    }
}
#endif
