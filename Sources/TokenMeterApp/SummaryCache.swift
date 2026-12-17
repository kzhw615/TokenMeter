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
    // v2 可能是近期文件的部分结果，不能作为历史依据。文件级扫描缓存独立保留。
    private static let schemaVersion = 3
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
        guard RangeKind.allCases.allSatisfy({
            guard let s = summaries[$0] else { return false }
            return s.calendarDays != nil && !s.sourceStatuses.contains(where: \.hasReadFailure)
        }) else { return }
        var map: [String: Summary] = [:]
        for (k, v) in summaries { map[k.rawValue] = v }
        let payload = Payload(version: schemaVersion, savedAt: date, timeZone: TimeZone.current.identifier,
                              prices: pricing.prices, summaries: map)
        // 编码 + 写盘放到后台：1.3MB 的 JSON 编码在主线程会造成可感知的卡顿
        let target = url
        queue.async {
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
              payload.version == schemaVersion,
              payload.prices == pricing.prices,
              payload.timeZone == TimeZone.current.identifier,
              payload.savedAt <= now,
              Calendar.current.isDate(payload.savedAt, inSameDayAs: now),
              now.timeIntervalSince(payload.savedAt) < maxAge else { return nil }
        var out: [RangeKind: Summary] = [:]
        for (k, v) in payload.summaries {
            if let r = RangeKind(rawValue: k) { out[r] = v }
        }
        guard RangeKind.allCases.allSatisfy({ out[$0]?.calendarDays != nil }) else { return nil }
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
#endif
