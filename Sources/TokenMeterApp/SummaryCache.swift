#if os(macOS)
import Foundation
import TokenMeterCore

/// 汇总结果缓存：把算好的 7 个区间 Summary 落盘，启动时直接拿来显示。
///
/// 为什么要它：扫描缓存（scan-v1.json）只缓存了「每个文件的用量桶」，
/// 启动时仍要重新聚合、并且要先等阶段一扫描完才能出图——面板刚打开那一下会空着，
/// 两阶段刷新时还会闪成不完整的数据。把最终 Summary 也缓存之后：
///   启动 → 立刻用上次结果渲染 → 后台照常刷新 → 有变化再替换
enum SummaryCache {
    // v4 只在 all 存一份共享历史。兼容 v3 的七份完整历史，不接受 v2 的部分结果。
    private static let schemaVersion = 4
    static let queue = DispatchQueue(label: "local.tokenmeter.summary-save", qos: .utility)
    private static var url: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 缓存里存了 hoursMode / previousLabel 这类已本地化的文案，
        // 语言不同必须分开存，否则切到英文会读到中文旧缓存。
        let lang = L10n.isEnglish ? "en" : "zh"
        return dir.appendingPathComponent("summary-v1-\(lang).json")
    }

    private struct Payload: Codable {
        var version: Int
        var savedAt: Date
        var timeZone: String
        var prices: [ModelPrice]
        var summaries: [String: Summary]
    }

    /// 超过这个时间的缓存不再用于首屏（避免显示太旧的数据）
    private static let maxAge: TimeInterval = 24 * 3600

    static func save(_ summaries: [RangeKind: Summary], at date: Date = Date(), pricing: PricingTable = .load()) {
        guard let all = summaries[.all], all.hasFullHistory else { return }
        let target = url
        let zone = TimeZone.current.identifier
        queue.async {
            // 只修改快照的值副本。不同范围独有的 days、小时、环比和预测仍各自保存。
            var map: [String: Summary] = [:]
            for range in RangeKind.allCases {
                guard var value = summaries[range], value.range == range,
                      !value.sourceStatuses.contains(where: \.hasReadFailure) else { return }
                if range != .all {
                    guard value.hasSameHistory(as: all) else { return }
                    value.setHistory(from: nil)
                }
                map[range.rawValue] = value
            }
            let payload = Payload(version: schemaVersion, savedAt: date, timeZone: zone,
                                  prices: pricing.prices, summaries: map)
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard let data = try? enc.encode(payload) else { return }
            try? data.write(to: target, options: .atomic)
        }
    }

    static func load(now: Date = Date(), pricing: PricingTable = .load()) -> (summaries: [RangeKind: Summary], savedAt: Date)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let payload = try? dec.decode(Payload.self, from: data),
              payload.version == schemaVersion || payload.version == 3,
              payload.prices == pricing.prices,
              payload.timeZone == TimeZone.current.identifier,
              payload.savedAt <= now,
              Calendar.current.isDate(payload.savedAt, inSameDayAs: now),
              now.timeIntervalSince(payload.savedAt) < maxAge,
              let all = payload.summaries[RangeKind.all.rawValue], all.hasFullHistory else { return nil }
        var out: [RangeKind: Summary] = [:]
        for range in RangeKind.allCases {
            guard var value = payload.summaries[range.rawValue], value.range == range,
                  !value.sourceStatuses.contains(where: \.hasReadFailure) else { return nil }
            if payload.version == schemaVersion && range != .all { value.setHistory(from: all) }
            guard value.hasFullHistory else { return nil }
            out[range] = value
        }
        return (out, payload.savedAt)
    }

    static func clear() {
        let target = url
        queue.sync { try? FileManager.default.removeItem(at: target) }
    }

    /// 清理已废弃的旧版摘要缓存与长期未用的其它语言快照（不动 scan-v1.json 扫描缓存）
    static func cleanupLegacyFiles(now: Date = Date()) {
        let activeName = url.lastPathComponent
        let dir = url.deletingLastPathComponent()
        queue.async {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for name in items {
                guard name == "summary-v1.json" || (name.hasPrefix("summary-v1-") && name.hasSuffix(".json") && name != activeName) else {
                    continue
                }
                let path = dir.appendingPathComponent(name)
                if name == "summary-v1.json" {
                    try? fm.removeItem(at: path)
                    continue
                }
                if let attrs = try? fm.attributesOfItem(atPath: path.path),
                   let mtime = attrs[.modificationDate] as? Date,
                   now.timeIntervalSince(mtime) > 7 * 86400 {
                    try? fm.removeItem(at: path)
                }
            }
        }
    }
}

// Aggregator.summarizeAll 让各范围共享这些数组。Swift 数组赋值保留写时复制。
private extension Summary {
    var hasFullHistory: Bool {
        trendDays != nil && trendByTool != nil && trendByModel != nil &&
        calendarDays != nil && calendarByTool != nil && calendarByModel != nil && habitGrid != nil
    }

    func hasSameHistory(as other: Summary) -> Bool {
        trendDays == other.trendDays && trendByTool == other.trendByTool && trendByModel == other.trendByModel &&
        calendarDays == other.calendarDays && calendarByTool == other.calendarByTool &&
        calendarByModel == other.calendarByModel && habitGrid == other.habitGrid
    }

    mutating func setHistory(from other: Summary?) {
        trendDays = other?.trendDays
        trendByTool = other?.trendByTool
        trendByModel = other?.trendByModel
        calendarDays = other?.calendarDays
        calendarByTool = other?.calendarByTool
        calendarByModel = other?.calendarByModel
        habitGrid = other?.habitGrid
    }
}
#endif
