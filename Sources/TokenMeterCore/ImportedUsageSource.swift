#if os(macOS)
import Foundation

/// 一行外部导入用量（CSV）。input 为未命中缓存的输入，output 为输出，
/// cache_read / cache_write 单独记录，便于和本地统计同口径汇总。
public struct ImportedUsageRecord: Codable, Sendable, Equatable {
    public var day: String
    public var hour: Int
    public var tool: String
    public var model: String
    public var project: String
    public var counts: TokenCounts

    public init(day: String, hour: Int = 0, tool: String, model: String,
                project: String = "-", counts: TokenCounts) {
        self.day = day
        self.hour = hour
        self.tool = tool
        self.model = model
        self.project = project
        self.counts = counts
    }
}

public enum UsageImportError: Error, LocalizedError, Equatable {
    case missingColumns([String])
    case row(Int, String)
    case noRows

    public var errorDescription: String? {
        switch self {
        case .missingColumns(let cols):
            return "CSV 缺少必需列：\(cols.joined(separator: "、"))"
        case .row(let line, let message):
            return "第 \(line) 行：\(message)"
        case .noRows:
            return "CSV 没有可导入的数据行"
        }
    }
}

/// 通用 CSV 导入：用于 Cursor / Gemini CLI / Trae 等不提供本地 token 日志的工具，
/// 或从官方账单/用量导出整理成统一格式。
public enum UsageImporter {
    public static let header = "date,hour,tool,model,project,input,output,cache_read,cache_write"

    public static func parseCSV(_ text: String, defaultTool: String? = nil) throws -> [ImportedUsageRecord] {
        let rows = parseRows(text)
        let nonEmpty = rows.filter { $0.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) }
        guard let headerRow = nonEmpty.first else { throw UsageImportError.noRows }
        let rawHeader = headerRow.map { normalizeHeader($0) }
        var index: [String: Int] = [:]
        for (i, h) in rawHeader.enumerated() where !h.isEmpty { index[h] = i }
        let required = ["date", "model"]
        var missing = required.filter { index[$0] == nil }
        if index["tool"] == nil, defaultTool?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            missing.append("tool（或使用 --tool 指定）")
        }
        if !missing.isEmpty { throw UsageImportError.missingColumns(missing) }
        guard nonEmpty.count > 1 else { throw UsageImportError.noRows }

        var out: [ImportedUsageRecord] = []
        func isValidDay(_ value: String) -> Bool {
            let parts = value.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3,
                  parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                  let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
                  parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                  let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: d)) else {
                return false
            }
            let back = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
            return back.year == y && back.month == m && back.day == d
        }

        for (rowIndex, row) in nonEmpty.dropFirst().enumerated() {
            let line = rowIndex + 2
            func field(_ key: String) -> String {
                guard let i = index[key], i < row.count else { return "" }
                return row[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let date = field("date")
            guard isValidDay(date) else {
                throw UsageImportError.row(line, "date 需为 YYYY-MM-DD，收到「\(date)」")
            }
            let hourText = field("hour")
            let hour: Int
            if hourText.isEmpty {
                hour = 0
            } else {
                guard let h = Int(hourText), (0...23).contains(h) else {
                    throw UsageImportError.row(line, "hour 需为 0–23 的整数")
                }
                hour = h
            }
            let model = field("model")
            guard !model.isEmpty else { throw UsageImportError.row(line, "model 不能为空") }
            var tool = field("tool")
            if tool.isEmpty { tool = (defaultTool ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !tool.isEmpty else { throw UsageImportError.row(line, "tool 不能为空（可在 CSV 提供或使用 --tool）") }
            let project = field("project").isEmpty ? "-" : field("project")
            func int64(_ key: String) throws -> Int64 {
                let raw = field(key)
                if raw.isEmpty { return 0 }
                let cleaned = raw.replacingOccurrences(of: ",", with: "")
                guard let v = Int64(cleaned), v >= 0 else {
                    throw UsageImportError.row(line, "\(key) 需为非负整数")
                }
                return v
            }
            let input = try int64("input")
            let output = try int64("output")
            let cacheRead = try int64("cache_read")
            let cacheWrite = try int64("cache_write")
            guard input + output + cacheRead + cacheWrite > 0 else {
                throw UsageImportError.row(line, "input/output/cache_read/cache_write 不能全部为 0")
            }
            out.append(ImportedUsageRecord(
                day: date, hour: hour, tool: tool, model: model, project: project,
                counts: TokenCounts(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)))
        }
        return out
    }

    public static func normalizedCSV(_ records: [ImportedUsageRecord]) -> String {
        var lines = [header]
        for r in records {
            let fields = [
                r.day, String(r.hour), r.tool, r.model, r.project,
                String(r.counts.input), String(r.counts.output),
                String(r.counts.cacheRead), String(r.counts.cacheWrite),
            ]
            lines.append(fields.map(escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func normalizeCSV(_ text: String, defaultTool: String? = nil)
        throws -> (csv: String, records: [ImportedUsageRecord]) {
        let records = try parseCSV(text, defaultTool: defaultTool)
        return (normalizedCSV(records), records)
    }

    private static func normalizeHeader(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch key {
        case "day": return "date"
        case "source": return "tool"
        case "input_tokens": return "input"
        case "output_tokens": return "output"
        case "cache_read_input_tokens", "cacheread", "cache_read_tokens": return "cache_read"
        case "cache_creation_input_tokens", "cachewrite", "cache_write_tokens": return "cache_write"
        default: return key
        }
    }

    private static func escapeCSV(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    /// 简易 RFC4180 解析：支持引号字段、逗号、换行和转义引号。
    private static func parseRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(c)
                }
            } else {
                switch c {
                case "\"":
                    inQuotes = true
                case ",":
                    row.append(field)
                    field = ""
                case "\n":
                    row.append(field)
                    field = ""
                    rows.append(row)
                    row = []
                case "\r":
                    break
                default:
                    field.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

/// `~/Library/Application Support/TokenMeter/imports/*.csv`。
/// 通过 `tokenmeter import` 写入，也可以直接放置归一化 CSV。
public struct ImportedUsageSource: UsageSource {
    public var id: String { "imported" }
    public var displayName: String { "导入用量" }
    public var enabledByDefault: Bool { true }

    public static let directory: String = {
        if let override = ProcessInfo.processInfo.environment["TOKENMETER_IMPORT_DIR"], !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        return SourcePaths.expand("~/Library/Application Support/TokenMeter/imports")
    }()
    public let root: String

    public init(root: String = ImportedUsageSource.directory) {
        self.root = root
    }

    public func scan(cache: inout ScanCache) -> ScanResult {
        let files = SourcePaths.files(under: root, suffix: ".csv")
        guard !files.isEmpty else { return ScanResult() }
        var buckets: [UsageBucket] = []
        var failed = 0
        for path in files {
            if let cached = cache.cachedBuckets(path: path) {
                buckets.append(contentsOf: cached)
                continue
            }
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                failed += 1
                continue
            }
            do {
                let records = try UsageImporter.parseCSV(text)
                let parsed = Self.buildBuckets(records)
                cache.store(path: path, buckets: parsed)
                buckets.append(contentsOf: parsed)
            } catch {
                failed += 1
            }
        }
        return ScanResult(
            buckets: buckets, files: files.count,
            note: failed > 0 ? "部分导入 CSV 格式有误，请用 tokenmeter import 校验后重试" : nil,
            failedFiles: failed)
    }

    static func buildBuckets(_ records: [ImportedUsageRecord]) -> [UsageBucket] {
        var builders: [String: BucketBuilder] = [:]
        for r in records {
            let builder = builders[r.tool] ?? {
                let b = BucketBuilder(tool: r.tool)
                builders[r.tool] = b
                return b
            }()
            builder.setProject(name: r.project)
            let longContext = r.counts.input + r.counts.cacheRead > PricingTable.openAILongContextThreshold
            builder.add(day: r.day, hour: r.hour, model: r.model, counts: r.counts, longContext: longContext)
        }
        return builders.values.flatMap(\.buckets)
    }

    public func parseFile(path: String) -> [UsageBucket] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let records = try? UsageImporter.parseCSV(text) else { return [] }
        return Self.buildBuckets(records)
    }
}
#endif
