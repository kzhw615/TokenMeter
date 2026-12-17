#if os(macOS)
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

final class ReportTests: XCTestCase {
    func testReceiptStreakOnlyUsesTheRequestedWindow() {
        let buckets = ["2026-11-10", "2026-11-11", "2026-11-12"].map {
            UsageBucket(day: $0, tool: "Codex", model: "test", counts: TokenCounts(input: 100), requests: 1)
        }
        let now = DayKey.date(from: "2026-11-12")!
        let s = Aggregator.summarizeCustom(buckets: buckets, startKey: "2026-11-11", endKey: "2026-11-11",
                                           pricing: PricingTable(prices: []), statuses: [], now: now)
        let receipt = ReceiptData(summary: s, now: now, customStart: "2026-11-11", customEnd: "2026-11-11")
        XCTAssertEqual(receipt.streakDays, 1)
        XCTAssertEqual(receipt.activeDays, 1)
        XCTAssertEqual(receipt.total, 100)
    }

    @MainActor func testPriceEditorRejectsInvalidRowsAndPreservesNotes() async throws {
        typealias Row = PriceEditorView.Row
        let row = Row(pattern: " Qwen ", input: " 2 ", output: "0", cr: "", cw: "1.8", note: "sample")
        let valid = try PriceEditorView.validated([row])
        XCTAssertEqual(valid.prices.first, ModelPrice(pattern: "Qwen", input: 2, output: 0, cacheWrite: 1.8, note: "sample"))
        for field in ["", "bad", "-1", "nan", "inf"] {
            var invalid = row
            invalid.input = field
            XCTAssertThrowsError(try PriceEditorView.validated([invalid]))
        }
        var invalid = row
        invalid.cr = "?"
        XCTAssertThrowsError(try PriceEditorView.validated([invalid]))
        invalid = row
        invalid.pattern = "qwen"
        XCTAssertThrowsError(try PriceEditorView.validated([invalid, row]))
        invalid.pattern = " "
        XCTAssertThrowsError(try PriceEditorView.validated([invalid]))
    }

    @MainActor func testCannotExportUnscannedHistory() async throws {
        let model = AppModel(startServices: false)
        XCTAssertFalse(model.hasCompleteSnapshot)
        XCTAssertNil(ReportSnapshot(model: model, range: .today))
        XCTAssertEqual(CSVExport.makeCSV(model: model, range: .today), "")
    }

    @MainActor func testInFlightDeliveryDeduplicatesRetriesAndCancels() async throws {
        var attempts = 0
        var delivered: [Bool] = []
        let sender = NotificationSender { _, _, _ in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteUnknown) }
            return true
        }
        @MainActor func submit() {
            sender.submit(id: "burstAlert-tool", title: "", body: "") { delivered.append($0) }
        }
        submit()
        submit()
        for _ in 0..<50 where delivered.isEmpty { await Task.yield() }
        XCTAssertEqual(delivered, [false])
        submit()
        for _ in 0..<50 where delivered.count < 2 { await Task.yield() }
        XCTAssertEqual(delivered, [false, true])
        submit()
        sender.cancel(prefix: "burstAlert-")
        await Task.yield()
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(delivered, [false, true])
    }

    @MainActor func testPriceEditorTrackingPreservesTemplateVersionAndOverrides() async throws {
        typealias Row = PriceEditorView.Row
        let rows = [
            Row(pattern: "gpt-6.2-sol", input: "3.5", output: "10", cr: "0.1", cw: "2.5"),
            Row(pattern: "gpt-6.1-sol", input: "2", output: "10", cr: "0.1", cw: "2.5"),
        ]
        let table = try PriceEditorView.validated(rows, trackingBuiltinOverrides: true)
        XCTAssertEqual(table.templateVersion, PricingTable.builtinVersion)
        XCTAssertEqual(table.customizedPatterns, Set(["gpt-6.2-sol"]))
    }

    func testReceiptDataProjectBreakdownGroupsAndSortsByCost() {
        let now = DayKey.date(from: "2026-12-15")!
        let buckets = [
            UsageBucket(day: "2026-12-15", tool: "Codex", model: "gpt-6.2-sol", project: "Alpha",
                        counts: TokenCounts(input: 1_000_000), requests: 1),
            UsageBucket(day: "2026-12-15", tool: "DSH", model: "gpt-6.2-sol", project: "Alpha",
                        counts: TokenCounts(input: 2_000_000), requests: 2),
            UsageBucket(day: "2026-12-15", tool: "Codex", model: "gpt-6.2-sol", project: "Beta",
                        counts: TokenCounts(input: 500_000), requests: 1),
        ]
        let summary = Aggregator.summarize(buckets: buckets, range: .all, pricing: PricingTable(prices: PricingTable.builtin),
                                           statuses: [], now: now)
        let byProject = ReceiptData(summary: summary, now: now, breakdown: .project)
        XCTAssertEqual(byProject.breakdown, .project)
        XCTAssertEqual(byProject.tools.map(\.tool), ["Alpha", "Beta"])
        XCTAssertEqual(byProject.tools.first?.cost ?? 0, 6.0, accuracy: 1e-9)
        XCTAssertEqual(byProject.tools.first?.models.first?.model, "gpt-6.2-sol")
    }
}
#endif
