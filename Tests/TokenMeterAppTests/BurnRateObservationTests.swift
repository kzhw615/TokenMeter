#if os(macOS)
import Combine
import XCTest
@testable import TokenMeterApp

final class BurnRateObservationTests: XCTestCase {
    @MainActor func testOnlyPublishChangesWhileKeepingEverySample() async {
        let model = AppModel(startServices: false)
        var changes: [Int64?] = []
        let obs = model.$burnRate.dropFirst().sink { changes.append($0) }
        var notifications = 0
        let all = model.objectWillChange.sink { notifications += 1 }
        defer { obs.cancel(); all.cancel() }
        let now = Date(timeIntervalSince1970: 1_000)
        func sample(_ seconds: Double, _ total: Int64) {
            model.updateRate(todayTotal: total, at: now.addingTimeInterval(seconds))
        }
        sample(0, 100)
        sample(10, 100)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(model.rateSampler.sampleCount, 2)

        model.burningSources = ["Codex"]
        sample(20, 100)
        sample(30, 150)
        sample(40, 200)
        XCTAssertEqual(changes, [0, 5])
        XCTAssertEqual(model.rateSampler.sampleCount, 5)

        model.burningSources = []
        sample(50, 0)
        model.clearRate()
        XCTAssertEqual(changes, [0, 5, nil])
        XCTAssertEqual(model.rateSampler.sampleCount, 0)
        sample(60, 0)
        sample(70, 100)
        model.clearRate()
        model.clearRate()
        XCTAssertEqual(changes, [0, 5, nil, 10, nil])
    }
}
#endif
