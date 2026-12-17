#if os(macOS)
import AppKit
import TokenMeterCore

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
                let strength = max(0.0, min(1.0, (0.86 - lum) / 0.48))
                inkAlpha = a * strength
            } else {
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
        if d.breakdown == .tool {
            for (k, v) in icons {
                if let s = thermalStampIcon(from: v, size: 12.5) { stampCache[k] = s }
            }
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

        let scopeLabel = d.filtered ? (L10n.isEnglish ? " · Filtered" : " · 已筛选") : ""
        blocks.append(.centered(L10n.t("API 总费用") + scopeLabel, font: mono(10.5, weight: .medium), color: inkSecondary, kern: 0.4, bottomGap: 3))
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
            let sectionTitle = d.breakdown == .project ? L10n.t("PROJECT / 模型") : L10n.t("AGENT / 模型")
            blocks.append(.pair(left: sectionTitle, right: L10n.t("费用"),
                                size: 9.5, weight: .medium, leftColor: inkMuted, rightColor: inkMuted,
                                indent: 0, icon: nil, rowHeight: 15))
            blocks.append(.spacer(5))
            for (idx, t) in d.tools.enumerated() {
                let heading = d.breakdown == .tool ? t.tool.uppercased() : t.tool
                let icon = d.breakdown == .tool ? stampCache[t.tool] : nil
                blocks.append(.pair(left: heading, right: money(t.cost),
                                    size: 11.5, weight: .bold, leftColor: inkPrimary, rightColor: inkPrimary,
                                    indent: 0, icon: icon, rowHeight: 19))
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
            (d.includeCache ? L10n.t("TOKEN 总量") : (L10n.isEnglish ? "TOKENS (EXCL. CACHE)" : "TOKEN 总量（不含缓存）"), Fmt.tokens(d.total)),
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

        // 确定性纸纤维微粒噪点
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

        var hash: UInt64 = 14695981039346656037
        for byte in code.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        var modules: [CGFloat] = [2, 1, 1, 2, 1, 3]
        for i in 0..<28 {
            let bit = (hash >> (i % 64)) ^ UInt64(i * 131)
            let w: CGFloat = [1, 2, 1, 3, 1, 2, 1, 1][Int(bit & 7)]
            modules.append(w)
            hash = hash &* 6364136223846793005 &+ 1
        }
        modules += [2, 1, 3, 1, 1, 2]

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
    static func presentSave(model: AppModel, image: NSImage, label: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TokenMeter-\(L10n.t("小票"))-\(DayKey.key(for: Date())).png"
        panel.canCreateDirectories = true
        panel.title = L10n.t("生成小票")
        panel.message = label
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let png = draw(image) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url, options: .atomic)
            model.settingsMessage = L10n.t("已生成小票") + " \(url.lastPathComponent)"
        } catch {
            model.settingsMessage = L10n.t("导出失败：") + error.localizedDescription
        }
    }
}
#endif
