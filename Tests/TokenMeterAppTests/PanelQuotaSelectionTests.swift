#if os(macOS)
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

final class PanelQuotaSelectionTests: XCTestCase {
    private func provider(_ id: String, _ percent: Double? = 50, status: QuotaStatus = .ok) -> ProviderQuota {
        let window = QuotaWindow(id: "day", kind: .daily, remainingPercent: percent)
        return ProviderQuota(providerID: id, displayName: id, status: status,
                             groups: [QuotaGroup(id: "group", title: id, windows: [window])])
    }

    func testAutoKeepsZeroAndLastKnownValuesButSkipsUnusableResults() {
        var cached = provider("cached")
        cached.warning = "Offline"
        let values = [provider("missing", nil), provider("zero", 0), provider("unknown", .nan),
                      provider("logged-out", status: .needsLogin), provider("unavailable", status: .unavailable),
                      provider("failed", status: .failed), cached]
        let rows = PanelQuotaSelection.automatic.rows(in: values)
        XCTAssertEqual(rows.inline.map(\.id), ["zero", "cached"])
        XCTAssertTrue(rows.more.isEmpty)
        XCTAssertTrue(PanelQuotaSelection.automatic.rows(in: []).inline.isEmpty)
    }

    func testOverflowRetainsEverySelectedProviderInServiceOrder() {
        for count in 0...12 {
            let values = (0..<count).map { provider("test-\($0)") }
            let rows = PanelQuotaSelection.automatic.rows(in: values)
            XCTAssertEqual(rows.inline.count, min(3, count))
            XCTAssertEqual(rows.more.count, max(0, count - 3))
            XCTAssertEqual(rows.inline + rows.more, values)
        }
    }

    func testSelectionAppliedBeforeSplittingAndSurvivesLateResults() {
        let selection = PanelQuotaSelection.manual(["a", "c", "e", "f"])
        let values = [provider("a"), provider("b"), provider("c", status: .needsLogin),
                      provider("d"), provider("e"), provider("f")]
        XCTAssertEqual(selection.rows(in: Array(values.prefix(2))).inline.map(\.id), ["a"])
        let rows = selection.rows(in: values)
        XCTAssertEqual(rows.inline.map(\.id), ["a", "c", "e"])
        XCTAssertEqual(rows.more.map(\.id), ["f"])
        XCTAssertEqual(selection.checkedIDs(in: []), ["a", "c", "e", "f"])
    }

    func testPersistedEmptySelectionIsDistinctFromAutomatic() throws {
        let suite = "test.panelQuota.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PanelQuotaSelection.load(from: defaults), .automatic)
        for selection in [PanelQuotaSelection.manual(["b", "a"]), .manual([]), .automatic] {
            selection.save(to: defaults)
            XCTAssertEqual(PanelQuotaSelection.load(from: defaults), selection)
        }
    }
}
#endif
