#if os(macOS)
import SwiftUI
import AppKit
import TokenMeterCore

// MARK: - 小票数据

/// 小票内容：从当前 Summary 整理出一张热敏机打账单需要的全部数字。
struct ReceiptData {
    struct ToolLine {
        let tool: String
        let cost: Double
        /// 该工具下按费用降序的模型，以及省略个数
        let models: [(model: String, cost: Double)]
        let moreCount: Int
    }

    var title: String
    var rangeLabel: String
    var startDate: String
    var endDate: String
    var issuedAt: String
    var receiptNo: String
    var totalCost: Double
    var requests: Int
    var unpricedCount: Int
    var input: Int64
    var output: Int64
    var cacheRead: Int64
    var total: Int64
    var cacheHitRate: Double
    var streakDays: Int
    var activeDays: Int
    var avgPerActiveDay: Double
    var tools: [ToolLine]

    /// 自定义区间的标题（中文/英文）
    static var customTitle: String { L10n.isEnglish ? "AI BILL" : "AI 账 单" }

    /// yyyy-MM-dd → 2026年11月1日
    static func prettyDay(_ key: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: key) else { return key }
        let out = DateFormatter()
        out.dateFormat = L10n.isEnglish ? "MMM d, yyyy" : "yyyy年M月d日"
        return out.string(from: d)
    }

    static func billTitle(for range: RangeKind) -> String {
        switch range {
        case .today:     return L10n.t("今 日 AI 账 单")
        case .yesterday: return L10n.t("昨 日 AI 账 单")
        case .d7:        return L10n.t("近 7 天 AI 账 单")
        case .d30:       return L10n.t("近 30 天 AI 账 单")
        case .thisMonth: return L10n.t("本 月 AI 账 单")
        case .lastMonth: return L10n.t("上 月 AI 账 单")
        case .all:       return L10n.t("累 计 AI 账 单")
        }
    }

    /// 区间起止（按 range 与「现在」推算；all 使用历史最早有记录日期）
    static func dateRangeLabel(_ range: RangeKind, now: Date = Date(),
                               calendar: Calendar = .current,
                               earliestDayKey: String? = nil) -> (start: String, end: String) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: L10n.isEnglish ? "en_US_POSIX" : "zh_CN")
        fmt.dateFormat = L10n.isEnglish ? "MMM d, yyyy" : "yyyy年M月d日"
        let todayStart = calendar.startOfDay(for: now)
        let start: Date
        let end: Date
        switch range {
        case .today:
            start = todayStart
            end = now
        case .yesterday:
            let y = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? now
            start = y
            end = y
        case .d7:
            start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? now
            end = now
        case .d30:
            start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? now
            end = now
        case .thisMonth:
            start = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            end = now
        case .lastMonth:
            let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            start = calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? now
            end = calendar.date(byAdding: .day, value: -1, to: thisMonth) ?? now
        case .all:
            if let key = earliestDayKey, let d = DayKey.date(from: key, calendar: calendar) {
                start = d
            } else {
                start = todayStart
            }
            end = now
        }
        return (fmt.string(from: start), fmt.string(from: end))
    }

    /// 计算截止今天（或昨天）的连续使用天数
    static func computeStreak(days: [DayStat], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let activeSet = Set(days.filter { $0.counts.total > 0 }.map(\.day))
        guard !activeSet.isEmpty else { return 0 }
        let today = calendar.startOfDay(for: now)
        let todayKey = DayKey.key(for: today, calendar: calendar)
        var cursor: Date
        if activeSet.contains(todayKey) {
            cursor = today
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  activeSet.contains(DayKey.key(for: yesterday, calendar: calendar)) {
            cursor = yesterday
        } else {
            return 0
        }
        var streak = 0
        while activeSet.contains(DayKey.key(for: cursor, calendar: calendar)) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    /// 组装小票。默认把每个工具的模型全部列出；也可传 5 做精简展示。
    /// customStart/customEnd（yyyy-MM-dd）用于手选日期区间，会覆盖 Summary 自带的日期。
    /// 若命中 presetRange（例如本月/上月），则保留该预设账单的标题与区间名。
    init(summary s: Summary, now: Date = Date(), calendar: Calendar = .current,
         startOverride: String? = nil, topModelsPerTool: Int = .max,
         customStart: String? = nil, customEnd: String? = nil,
         presetRange: RangeKind? = nil) {
        let historyDays = s.calendarDays ?? s.days
        let earliestKey = historyDays.first(where: { $0.counts.total > 0 })?.day
        let (start, end) = Self.dateRangeLabel(s.range, now: now, calendar: calendar, earliestDayKey: earliestKey)
        let isCustom = customStart != nil || customEnd != nil
        if let presetRange {
            title = Self.billTitle(for: presetRange)
            rangeLabel = presetRange.label
        } else {
            title = isCustom ? Self.customTitle : Self.billTitle(for: s.range)
            rangeLabel = isCustom ? L10n.t("自定义区间") : s.range.label
        }
        startDate = customStart.map(Self.prettyDay) ?? startOverride ?? start
        endDate = customEnd.map(Self.prettyDay) ?? end

        let df = DateFormatter()
        df.locale = Locale(identifier: L10n.isEnglish ? "en_US_POSIX" : "zh_CN")
        df.dateFormat = L10n.isEnglish ? "yyyy-MM-dd HH:mm" : "yyyy年M月d日 HH:mm"
        issuedAt = df.string(from: now)

        let noFmt = DateFormatter()
        noFmt.locale = Locale(identifier: "en_US_POSIX")
        noFmt.dateFormat = "yyyyMMdd"
        receiptNo = "\(noFmt.string(from: now))-\(String(format: "%04d", s.requests % 10000))"

        totalCost = s.cost
        requests = s.requests
        unpricedCount = s.unpricedModels.count
        input = s.counts.input
        output = s.counts.output
        cacheRead = s.counts.cacheRead
        total = s.counts.total
        cacheHitRate = s.cacheHitRate
        streakDays = Self.computeStreak(days: historyDays, now: now, calendar: calendar)
        activeDays = s.days.filter { $0.counts.total > 0 }.count
        avgPerActiveDay = activeDays > 0 ? s.cost / Double(activeDays) : 0

        // 工具 → 模型：优先用 toolModels（每个工具自己的真实费用）
        let byTool: [String: [StackPart]] = Dictionary(
            uniqueKeysWithValues: (s.toolModels ?? []).map { ($0.tool, $0.parts) })
        tools = s.tools.map { t -> ToolLine in
            if let parts = byTool[t.tool], !parts.isEmpty {
                let sorted = parts.filter { $0.cost > 0 || $0.counts.total > 0 }
                    .sorted { ($0.cost, $0.counts.total) > ($1.cost, $1.counts.total) }
                let shown = sorted.prefix(topModelsPerTool).map { (model: $0.name, cost: $0.cost) }
                return ToolLine(tool: t.tool, cost: t.cost, models: Array(shown),
                                moreCount: max(0, sorted.count - topModelsPerTool))
            }
            let names = s.models.filter { $0.tools.contains(t.tool) }
                .sorted { $0.counts.total > $1.counts.total }
            let shown = names.prefix(topModelsPerTool).map { (model: $0.model, cost: 0.0) }
            return ToolLine(tool: t.tool, cost: t.cost, models: Array(shown),
                            moreCount: max(0, names.count - topModelsPerTool))
        }
        .sorted { $0.cost > $1.cost }
    }
}

// MARK: - 小票渲染（热敏 POS 质感）

/// 把小票渲染成 2x Retina PNG（暖米白热敏纸、细微纸纤维噪点、炭黑等宽字、单色品牌印章、矢量条码与透明锯齿边）。
@MainActor
enum ReceiptRenderer {
    static let width: CGFloat = 380
    static let margin: CGFloat = 24
    static let toothWidth: CGFloat = 8
    static let toothDepth: CGFloat = 4.5

    // 纸张与炭黑墨水色板
    private static let paperTop = NSColor(srgbRed: 0.976, green: 0.968, blue: 0.945, alpha: 1)
    private static let paperBottom = NSColor(srgbRed: 0.962, green: 0.952, blue: 0.924, alpha: 1)
    private static let paperEdge = NSColor(srgbRed: 0.80, green: 0.78, blue: 0.73, alpha: 0.65)
    private static let inkPrimary = NSColor(srgbRed: 0.11, green: 0.105, blue: 0.095, alpha: 1)
    private static let inkSecondary = NSColor(srgbRed: 0.29, green: 0.275, blue: 0.25, alpha: 1)
    private static let inkMuted = NSColor(srgbRed: 0.52, green: 0.50, blue: 0.46, alpha: 1)
    private static let inkRule = NSColor(srgbRed: 0.72, green: 0.70, blue: 0.65, alpha: 1)

    static func mono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func heroFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "Menlo-Bold", size: size) ?? mono(size, weight: .bold)
    }

    static func draw(_ image: NSImage) -> Data? {
        for rep in image.representations {
            if let bmp = rep as? NSBitmapImageRep {
                return bmp.representation(using: .png, properties: [:])
            }
        }
        return image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:])
    }

    private enum Block {
        case spacer(CGFloat)
        case dashed(thin: Bool)
        case centered(String, font: NSFont, color: NSColor, kern: CGFloat, bottomGap: CGFloat)
        case headerMeta(left: String, right: String)
        case pair(left: String, right: String, size: CGFloat, weight: NSFont.Weight,
                  leftColor: NSColor, rightColor: NSColor, indent: CGFloat,
                  icon: NSImage?, rowHeight: CGFloat)
        case barcode(code: String, caption: String)
    }

    /// 把彩色或反白品牌图标转换成与热敏纸融为一体的单色炭黑印章
    private static func thermalStampIcon(from source: NSImage, size: CGFloat) -> NSImage? {
        let px = Int((size * 2).rounded())
        guard px > 0, let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var raw = [UInt8](repeating: 0, count: px * px * 4)
        let ok = raw.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: px, height: px, bitsPerComponent: 8,
                                      bytesPerRow: px * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: px, height: px))
            return true
        }
        guard ok else { return nil }

        // 先统计可见像素的亮度分布，区分三种图标：
        // ① 纯白/极浅单色反白图标（如 Copilot）：直接用 alpha 印成炭黑
        // ② 浅底深前景 App 图标（如 Antigravity / WorkBuddy）：近白底透出纸色，深色前景印成炭黑
        // ③ 深底浅前景或普通图标（如 ZCode / OpenCode / DSH）：按反亮度映射成高对比度单色印章
        var lumSum = 0.0
        var alphaSum = 0.0
        var lightCount = 0
        var darkCount = 0
        var totalOpaque = 0
        for i in stride(from: 0, to: raw.count, by: 4) {
            let a = Double(raw[i + 3]) / 255.0
            guard a > 0.08 else { continue }
            let r = Double(raw[i]) / 255.0 / a
            let g = Double(raw[i + 1]) / 255.0 / a
            let b = Double(raw[i + 2]) / 255.0 / a
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            lumSum += lum * a
            alphaSum += a
            totalOpaque += 1
            if lum > 0.80 { lightCount += 1 }
            else if lum < 0.58 { darkCount += 1 }
        }
        let avgLum = alphaSum > 0 ? (lumSum / alphaSum) : 0
        let isWhiteMonochrome = totalOpaque > 0 && avgLum > 0.82 && darkCount * 20 < totalOpaque
        let isLightCardIcon = !isWhiteMonochrome && totalOpaque > 0
            && Double(lightCount) / Double(totalOpaque) > 0.35
            && Double(darkCount) / Double(totalOpaque) > 0.08

        // 输出炭黑单色图（RGBA: inkPrimary=#24221E），保留抗锯齿透明度
        for i in stride(from: 0, to: raw.count, by: 4) {
            let a = Double(raw[i + 3]) / 255.0
            guard a > 0.02 else {
                raw[i] = 0; raw[i + 1] = 0; raw[i + 2] = 0; raw[i + 3] = 0
                continue
            }
            let r = min(1.0, Double(raw[i]) / 255.0 / a)
            let g = min(1.0, Double(raw[i + 1]) / 255.0 / a)
            let b = min(1.0, Double(raw[i + 2]) / 255.0 / a)
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let inkAlpha: Double
            if isWhiteMonochrome {
                inkAlpha = a
            } else if isLightCardIcon {
                // 浅底透出纸底，仅保留深/中色调前景图形
                let strength = max(0.0, min(1.0, (0.86 - lum) / 0.48))
                inkAlpha = a * strength
            } else {
                // 深底带浅字图标（如 ZCode / OpenCode）：保留清晰镂空反差
                inkAlpha = a * max(0.08, 1.0 - lum * 0.82)
            }
            let outA = UInt8(min(255, max(0, (inkAlpha * 255.0).rounded())))
            raw[i] = UInt8(Double(outA) * 0.14)
            raw[i + 1] = UInt8(Double(outA) * 0.13)
            raw[i + 2] = UInt8(Double(outA) * 0.11)
            raw[i + 3] = outA
        }

        guard let outCtx = raw.withUnsafeMutableBytes({ buf -> CGContext? in
            CGContext(data: buf.baseAddress, width: px, height: px, bitsPerComponent: 8,
                      bytesPerRow: px * 4, space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }), let outCG = outCtx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: size, height: size))
    }

    /// 构造锯齿边缘的小票纸张路径
    private static func receiptPaperPath(width w: CGFloat, height h: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let step = toothWidth
        let depth = toothDepth
        // 从左上齿谷开始，沿顶边锯齿向右，再到右下、底边锯齿向左回到起点
        p.move(to: CGPoint(x: 0, y: h - depth))
        var x: CGFloat = 0
        while x < w - 0.5 {
            let next = min(w, x + step)
            let mid = (x + next) / 2
            p.addLine(to: CGPoint(x: mid, y: h))
            p.addLine(to: CGPoint(x: next, y: h - depth))
            x = next
        }
        p.addLine(to: CGPoint(x: w, y: depth))
        x = w
        while x > 0.5 {
            let prev = max(0, x - step)
            let mid = (x + prev) / 2
            p.addLine(to: CGPoint(x: mid, y: 0))
            p.addLine(to: CGPoint(x: prev, y: depth))
            x = prev
        }
        p.closeSubpath()
        return p
    }

    /// 生成小票图片（默认 2x Retina 清晰输出，透明锯齿边）
    static func render(_ d: ReceiptData, icons: [String: NSImage] = [:], scale: CGFloat = 2) -> NSImage {
        let contentW = width - margin * 2
        var stampCache: [String: NSImage] = [:]
        for (k, v) in icons {
            if let s = thermalStampIcon(from: v, size: 12.5) { stampCache[k] = s }
        }

        // 1. 组装块列表（测高与绘制同源，保证零布局偏移）
        var blocks: [Block] = []
        blocks.append(.spacer(24))
        blocks.append(.headerMeta(left: "TOKENMETER POS #01", right: "NO. \(d.receiptNo)"))
        blocks.append(.spacer(10))
        blocks.append(.centered(d.title, font: mono(21, weight: .bold), color: inkPrimary, kern: 1.0, bottomGap: 4))

        blocks.append(.pair(left: L10n.t("区间"), right: "\(d.startDate) – \(d.endDate)",
                            size: 10, weight: .regular, leftColor: inkSecondary, rightColor: inkPrimary,
                            indent: 0, icon: nil, rowHeight: 16))
        blocks.append(.pair(left: L10n.t("开具"), right: d.issuedAt,
                            size: 10, weight: .regular, leftColor: inkSecondary, rightColor: inkPrimary,
                            indent: 0, icon: nil, rowHeight: 16))
        blocks.append(.dashed(thin: false))

        blocks.append(.centered(L10n.t("API 总费用"), font: mono(10.5, weight: .medium), color: inkSecondary, kern: 0.4, bottomGap: 3))
        blocks.append(.centered(money(d.totalCost), font: heroFont(35), color: inkPrimary, kern: -0.6, bottomGap: 4))
        blocks.append(.dashed(thin: true))

        if d.streakDays > 0 {
            blocks.append(.pair(left: L10n.t("连续使用"), right: "\(d.streakDays) " + L10n.t("天"),
                                size: 10.5, weight: .regular, leftColor: inkSecondary, rightColor: inkPrimary,
                                indent: 0, icon: nil, rowHeight: 17))
        }
        blocks.append(.pair(left: L10n.t("请求数"), right: num(d.requests),
                            size: 10.5, weight: .regular, leftColor: inkSecondary, rightColor: inkPrimary,
                            indent: 0, icon: nil, rowHeight: 17))
        blocks.append(.pair(left: L10n.t("活跃天数"), right: "\(d.activeDays) " + L10n.t("天"),
                            size: 10.5, weight: .regular, leftColor: inkSecondary, rightColor: inkPrimary,
                            indent: 0, icon: nil, rowHeight: 17))
        blocks.append(.pair(left: L10n.t("活跃日均"), right: money(d.avgPerActiveDay),
                            size: 10.5, weight: .regular, leftColor: inkSecondary, rightColor: inkPrimary,
                            indent: 0, icon: nil, rowHeight: 17))

        if !d.tools.isEmpty {
            blocks.append(.dashed(thin: false))
            blocks.append(.pair(left: L10n.t("AGENT / 模型"), right: L10n.t("费用"),
                                size: 9.5, weight: .medium, leftColor: inkMuted, rightColor: inkMuted,
                                indent: 0, icon: nil, rowHeight: 15))
            blocks.append(.spacer(5))
            for (idx, t) in d.tools.enumerated() {
                blocks.append(.pair(left: t.tool.uppercased(), right: money(t.cost),
                                    size: 11.5, weight: .bold, leftColor: inkPrimary, rightColor: inkPrimary,
                                    indent: 0, icon: stampCache[t.tool], rowHeight: 19))
                for m in t.models {
                    blocks.append(.pair(left: "• " + m.model.uppercased(), right: m.cost > 0 ? money(m.cost) : "",
                                        size: 9.8, weight: .regular, leftColor: inkSecondary, rightColor: inkSecondary,
                                        indent: 8, icon: nil, rowHeight: 15))
                }
                if t.moreCount > 0 {
                    blocks.append(.pair(left: L10n.t("还有") + " \(t.moreCount) " + L10n.t("个"), right: "",
                                        size: 9, weight: .regular, leftColor: inkMuted, rightColor: inkMuted,
                                        indent: 16, icon: nil, rowHeight: 14))
                }
                if idx < d.tools.count - 1 {
                    blocks.append(.spacer(8))
                }
            }
        }

        blocks.append(.dashed(thin: false))
        let toks: [(String, String)] = [
            (L10n.t("TOKEN 总量"), Fmt.tokens(d.total)),
            (L10n.t("输入"), Fmt.tokens(d.input)),
            (L10n.t("输出"), Fmt.tokens(d.output)),
            (L10n.t("缓存读"), Fmt.tokens(d.cacheRead)),
            (L10n.t("缓存命中率"), Fmt.percent(d.cacheHitRate)),
        ]
        for (k, v) in toks {
            blocks.append(.pair(left: k, right: v, size: 10.5, weight: .regular,
                                leftColor: inkSecondary, rightColor: inkPrimary,
                                indent: 0, icon: nil, rowHeight: 17))
        }
        if d.unpricedCount > 0 {
            blocks.append(.spacer(2))
            blocks.append(.pair(left: "* \(d.unpricedCount) " + L10n.t("个模型暂无公开定价"), right: "",
                                size: 9, weight: .regular, leftColor: inkMuted, rightColor: inkMuted,
                                indent: 0, icon: nil, rowHeight: 14))
        }

        blocks.append(.dashed(thin: true))
        blocks.append(.barcode(code: "\(d.receiptNo)-\(Int((d.totalCost * 100).rounded()))",
                               caption: "* TM-\(d.receiptNo) *"))
        blocks.append(.spacer(8))
        blocks.append(.centered("*** THANK YOU ***", font: mono(9, weight: .medium), color: inkMuted, kern: 0.9, bottomGap: 3))
        blocks.append(.spacer(22))

        // 2. 精确计算总高度
        func blockHeight(_ b: Block) -> CGFloat {
            switch b {
            case .spacer(let h): return h
            case .dashed: return 16
            case .headerMeta: return 13
            case .pair(_, _, _, _, _, _, _, _, let rh): return rh
            case .barcode: return 48
            case .centered(let s, let font, _, let kern, let gap):
                let attr = NSAttributedString(string: s, attributes: [.font: font, .kern: kern])
                let r = attr.boundingRect(with: NSSize(width: contentW, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading])
                return ceil(r.height) + gap
            }
        }
        let height = max(240, blocks.reduce(0) { $0 + blockHeight($1) })

        // 3. 创建 2x Retina 位图上下文（透明背景 + 锯齿纸边）
        let pxW = Int((width * scale).rounded())
        let pxH = Int((height * scale).rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW, pixelsHigh: pxH,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: width, height: height))
        }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            let img = NSImage(size: NSSize(width: width, height: height))
            img.addRepresentation(rep)
            return img
        }
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext
        // 注意：NSGraphicsContext(bitmapImageRep:) + rep.size=逻辑点尺寸 已自带 scale 倍率 CTM，不要重复 scaleBy

        // 纸张锯齿裁切 + 热敏纸纵向微渐变底色
        let paperPath = receiptPaperPath(width: width, height: height)
        ctx.saveGState()
        ctx.addPath(paperPath)
        ctx.clip()

        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [paperTop.cgColor, paperBottom.cgColor] as CFArray,
                                 locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
        } else {
            paperTop.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        // 确定性纸纤维微粒噪点（营造真实热敏纸表面质感）
        var seed: UInt64 = 0x5EED_91A7
        func nextRand() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFFFF) / 65535.0
        }
        let grainCount = Int(width * height * 0.018)
        for _ in 0..<grainCount {
            let gx = nextRand() * width
            let gy = nextRand() * height
            let dark = nextRand() > 0.35
            ctx.setFillColor(red: dark ? 0.35 : 1.0, green: dark ? 0.32 : 1.0, blue: dark ? 0.25 : 0.98,
                             alpha: dark ? 0.028 : 0.04)
            ctx.fill(CGRect(x: gx, y: gy, width: 1.0, height: 1.0))
        }

        // 4. 顺序绘制每个 Block
        var y = height
        for b in blocks {
            switch b {
            case .spacer(let h):
                y -= h

            case .dashed(let thin):
                y -= 8
                ctx.saveGState()
                ctx.setStrokeColor(inkRule.withAlphaComponent(thin ? 0.65 : 0.9).cgColor)
                ctx.setLineWidth(thin ? 0.65 : 0.9)
                ctx.setLineDash(phase: 0, lengths: thin ? [2, 3] : [3.5, 3])
                ctx.move(to: CGPoint(x: margin, y: y))
                ctx.addLine(to: CGPoint(x: width - margin, y: y))
                ctx.strokePath()
                ctx.restoreGState()
                y -= 8

            case .headerMeta(let left, let right):
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: mono(8.2, weight: .medium),
                    .foregroundColor: inkMuted,
                    .kern: 0.4,
                ]
                let la = NSAttributedString(string: left, attributes: attrs)
                let ra = NSAttributedString(string: right, attributes: attrs)
                la.draw(at: NSPoint(x: margin, y: y - 11))
                ra.draw(at: NSPoint(x: width - margin - ra.size().width, y: y - 11))
                y -= 13

            case .centered(let s, let font, let color, let kern, let gap):
                let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .kern: kern])
                let sz = a.size()
                a.draw(at: NSPoint(x: (width - sz.width) / 2, y: y - sz.height))
                y -= ceil(sz.height) + gap

            case .pair(let left, let right, let size, let weight, let leftColor, let rightColor, let indent, let icon, let rowHeight):
                let font = mono(size, weight: weight)
                let ra = NSAttributedString(string: right, attributes: [.font: font, .foregroundColor: rightColor])
                let rSize = ra.size()
                let iconW: CGFloat = icon != nil ? 16 : 0
                let rightReserve = right.isEmpty ? 0 : (ceil(rSize.width) + 10)
                let maxLeftW = max(40, contentW - indent - iconW - rightReserve)

                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                let la = NSAttributedString(string: left, attributes: [
                    .font: font,
                    .foregroundColor: leftColor,
                    .paragraphStyle: para,
                ])
                let lSize = la.size()
                let baseY = y - rowHeight + (rowHeight - lSize.height) / 2
                if let icon {
                    let iconSize: CGFloat = 12.5
                    let iy = y - rowHeight + (rowHeight - iconSize) / 2
                    icon.draw(in: NSRect(x: margin + indent, y: iy, width: iconSize, height: iconSize),
                              from: .zero, operation: .sourceOver, fraction: 0.92)
                }
                la.draw(in: NSRect(x: margin + indent + iconW, y: baseY, width: maxLeftW, height: ceil(lSize.height) + 2))
                if !right.isEmpty {
                    let rBaseY = y - rowHeight + (rowHeight - rSize.height) / 2
                    ra.draw(at: NSPoint(x: width - margin - rSize.width, y: rBaseY))
                }
                y -= rowHeight

            case .barcode(let code, let caption):
                drawBarcode(code: code, caption: caption, centerX: width / 2, topY: y, ctx: ctx)
                y -= 48
            }
        }
        ctx.restoreGState()

        // 外缘微描边，让浅色背景预览或分享时锯齿轮廓更立体
        ctx.saveGState()
        ctx.addPath(paperPath)
        ctx.setStrokeColor(paperEdge.cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()
        ctx.restoreGState()

        let img = NSImage(size: NSSize(width: width, height: height))
        img.addRepresentation(rep)
        return img
    }

    /// 确定性生成类 Code128 风格矢量热敏条形码 + 底部编码
    private static func drawBarcode(code: String, caption: String, centerX: CGFloat, topY: CGFloat, ctx: CGContext) {
        let barW: CGFloat = 216
        let barH: CGFloat = 30
        let startX = centerX - barW / 2
        let bottomY = topY - barH

        // 依据编码字节序列确定性生成宽窄条模式（起止保护符 + 数据条）
        var hash: UInt64 = 14695981039346656037
        for byte in code.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        var modules: [CGFloat] = [2, 1, 1, 2, 1, 3] // 起始码
        for i in 0..<28 {
            let bit = (hash >> (i % 64)) ^ UInt64(i * 131)
            let w: CGFloat = [1, 2, 1, 3, 1, 2, 1, 1][Int(bit & 7)]
            modules.append(w)
            hash = hash &* 6364136223846793005 &+ 1
        }
        modules += [2, 1, 3, 1, 1, 2] // 终止码

        let totalUnits = modules.reduce(0, +)
        let unitW = barW / max(1, totalUnits)
        var x = startX
        ctx.saveGState()
        ctx.setFillColor(inkPrimary.withAlphaComponent(0.88).cgColor)
        for (idx, units) in modules.enumerated() {
            let w = units * unitW
            if idx % 2 == 0 {
                ctx.fill(CGRect(x: x, y: bottomY, width: w, height: barH))
            }
            x += w
        }
        ctx.restoreGState()

        let capAttr = NSAttributedString(string: caption, attributes: [
            .font: mono(8.5, weight: .regular),
            .foregroundColor: inkMuted,
            .kern: 1.2,
        ])
        let csz = capAttr.size()
        capAttr.draw(at: NSPoint(x: centerX - csz.width / 2, y: bottomY - csz.height - 3))
    }

    /// 金额格式：$1,234.56；极小正金额显示 <$0.01
    static func money(_ v: Double) -> String {
        if v > 0 && v < 0.01 { return "<$0.01" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        f.groupingSeparator = ","
        f.usesGroupingSeparator = true
        let s = f.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v)
        return "$" + s
    }

    static func num(_ v: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    /// 弹保存面板存 PNG
    @MainActor
    static func presentSave(model: AppModel, summary: Summary, topModelsPerTool: Int = .max,
                            startLabel: String? = nil, endLabel: String? = nil,
                            presetRange: RangeKind? = nil) {
        let data = ReceiptData(summary: summary, topModelsPerTool: topModelsPerTool,
                               customStart: startLabel, customEnd: endLabel,
                               presetRange: presetRange)
        let img = render(data, icons: model.harnessIcons)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TokenMeter-\(L10n.t("小票"))-\(DayKey.key(for: Date())).png"
        panel.canCreateDirectories = true
        panel.title = L10n.t("生成小票")
        panel.message = L10n.t("当前范围：") + data.rangeLabel
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if let png = draw(img) { try png.write(to: url) }
            model.settingsMessage = L10n.t("已生成小票") + " \(url.lastPathComponent)"
        } catch {
            model.settingsMessage = L10n.t("导出失败：") + error.localizedDescription
        }
    }

    /// 复制到剪贴板（直接粘到聊天/文档里）
    @MainActor
    static func copyToPasteboard(summary: Summary, icons: [String: NSImage] = [:], topModelsPerTool: Int = .max,
                                 startLabel: String? = nil, endLabel: String? = nil,
                                 presetRange: RangeKind? = nil) {
        let img = render(ReceiptData(summary: summary, topModelsPerTool: topModelsPerTool,
                                     customStart: startLabel, customEnd: endLabel,
                                     presetRange: presetRange), icons: icons)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
    }
}

// MARK: - 预览窗口

/// 小票预览：看到效果再决定保存或者复制
struct ReceiptPreview: View {
    private enum DateEdge { case start, end }

    @EnvironmentObject var model: AppModel
    @State private var image: NSImage?
    @State private var compactMode = false

    @State private var startDate: Date
    @State private var endDate: Date
    @State private var editingEdge: DateEdge? = nil
    @State private var hoveredPreset: RangeKind? = nil
    @State private var hoveredEdge: DateEdge? = nil

    /// 自定义区间的汇总（改日期后重算）
    @State private var custom: Summary?
    @State private var computing = false
    private let initialEarliestKey: String?

    private static let presets: [RangeKind] = [.today, .d7, .thisMonth, .lastMonth, .all]
    private var topLimit: Int { compactMode ? 5 : .max }

    private static func dayKey(_ d: Date) -> String {
        DayKey.key(for: d)
    }

    /// 按预设范围推算起止日期
    private static func presetDates(_ r: RangeKind, now: Date = Date(), earliestKey: String?) -> (Date, Date) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let s: Date = {
            if let k = r.startDayKey(now: now, calendar: cal),
               let d = DayKey.date(from: k, calendar: cal) { return d }
            if let earliestKey, let d = DayKey.date(from: earliestKey, calendar: cal) { return d }
            return today
        }()
        let e: Date = {
            if let k = r.endDayKey(now: now, calendar: cal),
               let d = DayKey.date(from: k, calendar: cal) { return d }
            return today
        }()
        return (min(s, e), min(e, today))
    }

    init(initialRange: RangeKind = .thisMonth, earliestDayKey: String? = nil) {
        self.initialEarliestKey = earliestDayKey
        let now = Date()
        let (presetStart, presetEnd) = Self.presetDates(initialRange, now: now, earliestKey: earliestDayKey)
        // 自测用：TOKENMETER_RECEIPT_FROM / _TO 可指定初始起止日（yyyy-MM-dd）
        let env = ProcessInfo.processInfo.environment
        let from = env["TOKENMETER_RECEIPT_FROM"].flatMap { DayKey.date(from: $0) } ?? presetStart
        let to = env["TOKENMETER_RECEIPT_TO"].flatMap { DayKey.date(from: $0) } ?? presetEnd
        let clampedTo = min(to, now)
        _startDate = State(initialValue: min(from, clampedTo))
        _endDate = State(initialValue: clampedTo)
    }

    private var resolvedEarliestKey: String? {
        if let minBucketDay = model.lastBuckets.min(by: { $0.day < $1.day })?.day {
            return minBucketDay
        }
        if let firstCal = model.summary?.calendarDays?.first(where: { $0.counts.total > 0 })?.day {
            return firstCal
        }
        return initialEarliestKey
    }

    /// 判断当前选中的起止日期是否正好命中某个快捷预设
    private var activePreset: RangeKind? {
        let curS = Self.dayKey(startDate)
        let curE = Self.dayKey(endDate)
        let now = Date()
        let earliest = resolvedEarliestKey
        for p in Self.presets {
            let (ps, pe) = Self.presetDates(p, now: now, earliestKey: earliest)
            if Self.dayKey(ps) == curS && Self.dayKey(pe) == curE {
                return p
            }
        }
        return nil
    }

    private var dayCount: Int {
        let cal = Calendar.current
        let s = cal.startOfDay(for: startDate)
        let e = cal.startOfDay(for: endDate)
        let diff = cal.dateComponents([.day], from: s, to: e).day ?? 0
        return max(1, diff + 1)
    }

    private var dayCountBadge: String {
        L10n.isEnglish ? "\(dayCount)d" : "\(dayCount) 天"
    }

    private func applyPreset(_ r: RangeKind) {
        let (ps, pe) = Self.presetDates(r, now: Date(), earliestKey: resolvedEarliestKey)
        startDate = ps
        endDate = pe
        withAnimation(.easeInOut(duration: 0.16)) {
            editingEdge = nil
        }
    }

    private func toggleEdge(_ edge: DateEdge) {
        withAnimation(.easeInOut(duration: 0.18)) {
            editingEdge = (editingEdge == edge) ? nil : edge
        }
    }

    private func bindingForEdge(_ edge: DateEdge) -> Binding<Date> {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return Binding<Date>(
            get: { edge == .start ? startDate : endDate },
            set: { picked in
                let clamped = min(cal.startOfDay(for: picked), today)
                if edge == .start {
                    startDate = clamped
                    if clamped > endDate { endDate = clamped }
                } else {
                    endDate = clamped
                    if clamped < startDate { startDate = clamped }
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部日期控制区：快捷预设胶囊 + 一体化起止日期条 + 按需展开内联日历
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(Self.presets, id: \.self) { preset in
                        let selected = activePreset == preset
                        let hovered = hoveredPreset == preset
                        Button {
                            applyPreset(preset)
                        } label: {
                            Text(preset.tabLabel)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(
                                        selected ? Color.accentColor.opacity(0.15)
                                            : (hovered ? Color.primary.opacity(0.06) : Color.clear)
                                    )
                                )
                                .overlay(
                                    Capsule().stroke(
                                        selected ? Color.accentColor.opacity(0.35) : Color.clear,
                                        lineWidth: 0.5
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            hoveredPreset = inside ? preset : (hoveredPreset == preset ? nil : hoveredPreset)
                        }
                    }
                    Spacer(minLength: 0)
                }

                // 一体化起止日期胶囊条
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    dateEdgePill(edge: .start, text: Self.dayKey(startDate))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                    dateEdgePill(edge: .end, text: Self.dayKey(endDate))
                    Spacer(minLength: 4)
                    if computing {
                        ProgressView().controlSize(.mini)
                    }
                    Text(dayCountBadge)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )

                // 按需展开的内联图形日历抽屉（避免嵌套 Popover 与外层弹窗冲突）
                if let edge = editingEdge {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            calendarTabButton(edge: .start, label: L10n.t("开始日期"), active: edge == .start)
                            calendarTabButton(edge: .end, label: L10n.t("结束日期"), active: edge == .end)
                            Spacer(minLength: 0)
                            Button(L10n.t("完成")) {
                                withAnimation(.easeInOut(duration: 0.16)) { editingEdge = nil }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                        DatePicker(
                            "",
                            selection: bindingForEdge(edge),
                            in: ...Date(),
                            displayedComponents: .date
                        )
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .environment(\.locale, Locale(identifier: L10n.isEnglish ? "en_US_POSIX" : "zh_CN"))
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            Divider()

            ScrollView {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 380)
                        .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
                        .padding(20)
                } else {
                    ProgressView().padding(60)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            Divider()
            HStack(spacing: 10) {
                Picker("", selection: $compactMode) {
                    Text(L10n.t("完整展示")).tag(false)
                    Text(L10n.t("只展示前 5 模型")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 210)
                Spacer()
                Button(L10n.t("复制")) {
                    guard let custom else { return }
                    ReceiptRenderer.copyToPasteboard(summary: custom, icons: model.harnessIcons,
                                                     topModelsPerTool: topLimit,
                                                     startLabel: Self.dayKey(startDate),
                                                     endLabel: Self.dayKey(endDate),
                                                     presetRange: activePreset)
                    model.settingsMessage = L10n.t("小票已复制到剪贴板")
                }
                .disabled(custom == nil)
                Button(L10n.t("保存 PNG…")) {
                    guard let custom else { return }
                    ReceiptRenderer.presentSave(model: model, summary: custom, topModelsPerTool: topLimit,
                                                startLabel: Self.dayKey(startDate),
                                                endLabel: Self.dayKey(endDate),
                                                presetRange: activePreset)
                }
                .disabled(custom == nil)
                .keyboardShortcut("s", modifiers: .command)
            }
            .padding(12)
        }
        .frame(width: 430, height: 700)
        .task(id: "\(Self.dayKey(startDate))-\(Self.dayKey(endDate))-\(compactMode)") {
            await recompute()
        }
    }

    @ViewBuilder
    private func dateEdgePill(edge: DateEdge, text: String) -> some View {
        let active = editingEdge == edge
        let hovered = hoveredEdge == edge
        Button {
            toggleEdge(edge)
        } label: {
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5).fill(
                        active ? Color.accentColor.opacity(0.16)
                            : (hovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5).stroke(
                        active ? Color.accentColor.opacity(0.45) : Color.clear,
                        lineWidth: 0.5
                    )
                )
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredEdge = inside ? edge : (hoveredEdge == edge ? nil : hoveredEdge)
        }
    }

    @ViewBuilder
    private func calendarTabButton(edge: DateEdge, label: String, active: Bool) -> some View {
        Button {
            editingEdge = edge
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    /// 按手选区间重新汇总（复用内存里的 buckets，不再扫盘）
    private func recompute() async {
        computing = true
        defer { computing = false }
        image = nil
        let start = Calendar.current.startOfDay(for: startDate)
        let end = Calendar.current.startOfDay(for: endDate)
        guard start <= end else { return }
        let buckets = model.lastBuckets
        let pricing = model.lastPricing
        let statuses = model.summary?.sourceStatuses ?? []
        let sKey = Self.dayKey(start)
        let eKey = Self.dayKey(end)
        let preset = activePreset
        let sum = await Task.detached(priority: .userInitiated) { () -> Summary in
            Aggregator.summarizeCustom(buckets: buckets, startKey: sKey, endKey: eKey,
                                       pricing: pricing, statuses: statuses)
        }.value
        custom = sum
        image = ReceiptRenderer.render(
            ReceiptData(summary: sum, topModelsPerTool: topLimit,
                        customStart: sKey, customEnd: eKey,
                        presetRange: preset),
            icons: model.harnessIcons
        )
    }
}
#endif
