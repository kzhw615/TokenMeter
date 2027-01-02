#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class ImportedUsageSourceTests: XCTestCase {
    func testParseAliasesQuotesDefaultToolAndRoundTrip() throws {
        let csv = """
        day,hour,source,model,project,input_tokens,output_tokens,cache_read_input_tokens,cache_creation_input_tokens
        2027-01-02,9,Cursor,claude-sonnet-5.5,"My, ""Quoted"" App",1200,300,400,50
        2027-01-02,,Gemini CLI,gemini-4-carbon,"-",10,20,0,0
        """
        let records = try UsageImporter.parseCSV(csv)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].day, "2027-01-02")
        XCTAssertEqual(records[0].hour, 9)
        XCTAssertEqual(records[0].tool, "Cursor")
        XCTAssertEqual(records[0].project, "My, \"Quoted\" App")
        XCTAssertEqual(records[0].counts, TokenCounts(input: 1200, output: 300, cacheRead: 400, cacheWrite: 50))
        XCTAssertEqual(records[1].tool, "Gemini CLI")
        XCTAssertEqual(records[1].project, "-")
        XCTAssertEqual(records[1].hour, 0)

        let csv2 = "date,model,input,output\n2027-01-01,test-model,5,6\n"
        let withTool = try UsageImporter.parseCSV(csv2, defaultTool: "Trae")
        XCTAssertEqual(withTool.first?.tool, "Trae")
        XCTAssertThrowMissing(csv2, defaultTool: nil)

        let normalized = UsageImporter.normalizedCSV(records)
        XCTAssertTrue(normalized.hasPrefix(UsageImporter.header))
        let again = try UsageImporter.parseCSV(normalized)
        XCTAssertEqual(again, records)
    }

    private func XCTAssertThrowMissing(_ csv: String, defaultTool: String?) {
        XCTAssertThrowsError(try UsageImporter.parseCSV(csv, defaultTool: defaultTool)) { error in
            guard case UsageImportError.missingColumns(let cols) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertTrue(cols.contains { $0.contains("tool") })
        }
    }

    func testRejectsBadRowsWithLineNumbers() {
        let header = "date,hour,tool,model,project,input,output,cache_read,cache_write\n"
        let cases: [(String, String)] = [
            ("2027/01/02,0,Cursor,m,proj,1,2,0,0\n", "date"),
            ("2027-01-02,24,Cursor,m,proj,1,2,0,0\n", "hour"),
            ("2027-01-02,0,Cursor,m,proj,-1,2,0,0\n", "input"),
            ("2027-01-02,0,Cursor,m,proj,0,0,0,0\n", "不能全部为 0"),
            ("2027-01-02,0,,m,proj,1,2,0,0\n", "tool"),
        ]
        for (line, expected) in cases {
            XCTAssertThrowsError(try UsageImporter.parseCSV(header + line)) { error in
                let message = error.localizedDescription
                XCTAssertTrue(message.contains("第 2 行"), message)
                XCTAssertTrue(message.contains(expected), message)
            }
        }
        XCTAssertThrowsError(try UsageImporter.parseCSV("date,tool,model,input,output\n"))
        XCTAssertThrowsError(try UsageImporter.parseCSV(""))
    }

    func testSourceScansImportsStoresCacheAndReportsBadFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("imports-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let good = """
        date,hour,tool,model,project,input,output,cache_read,cache_write
        2027-01-02,8,Cursor,claude-sonnet-5.5,MyApp,1000,200,300,0
        2027-01-02,8,Cursor,claude-sonnet-5.5,MyApp,500,50,0,0
        """
        try good.write(to: dir.appendingPathComponent("cursor.csv"), atomically: true, encoding: .utf8)
        try "date,tool,model,input,output\nbad,Cursor,m,1,2\n".write(
            to: dir.appendingPathComponent("bad.csv"), atomically: true, encoding: .utf8)

        let source = ImportedUsageSource(root: dir.path)
        var cache = ScanCache()
        let result = source.scan(cache: &cache)
        XCTAssertEqual(result.files, 2)
        XCTAssertEqual(result.failedFiles, 1)
        XCTAssertNotNil(result.note)
        XCTAssertEqual(result.buckets.count, 1)
        let b = try XCTUnwrap(result.buckets.first)
        XCTAssertEqual(b.tool, "Cursor")
        XCTAssertEqual(b.model, "claude-sonnet-5.5")
        XCTAssertEqual(b.project, "MyApp")
        XCTAssertEqual(b.day, "2027-01-02")
        XCTAssertEqual(b.hour, 8)
        XCTAssertEqual(b.requests, 2)
        XCTAssertEqual(b.counts, TokenCounts(input: 1500, output: 250, cacheRead: 300, cacheWrite: 0))

        // 第二次扫描命中缓存
        let again = source.scan(cache: &cache)
        XCTAssertEqual(again.buckets, result.buckets)
        XCTAssertEqual(source.parseFile(path: dir.appendingPathComponent("cursor.csv").path).count, 1)
        XCTAssertTrue(Aggregator.allSources().contains { $0.id == "imported" })
    }
}
#endif
