#if os(macOS)
import SwiftUI
import AppKit
import TokenMeterCore

// MARK: - 小票数据

/// 小票内容：从当前 Summary 整理出一张「累计 AI 账单」需要的全部数字。
/// 独立于视图，方便单元测试。
struct ReceiptData {
    struct ToolLine {
        let tool: String
        let cost: Double
        /// 该工具下按费用降序的模型（前 5 个），以及剩余个数
        let models: [(model: String, cost: Double)]
        let moreCount: Int
    }

    var rangeLabel: String
    var startDate: String
    var endDate: String
    var issuedAt: String
    var totalCost: Double
    var requests: Int
    var unpricedCount: Int
    var input: Int64
    var output: Int64
    var total: Int64
    var cacheHitRate: Double
    var activeDays: Int
    var avgPerActiveDay: Double
    var tools: [ToolLine]

    /// 区间起止（按 range 与「现在」推算）
    static func dateRangeLabel(_ range: RangeKind, now: Date = Date(),
                               calendar: Calendar = .current) -> (start: String, end: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy年M月d日"
        let end = now
        var start: Date
        switch range {
        case .today:      start = calendar.startOfDay(for: now)
        case .yesterday:
            start = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
        case .d7:         start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        case .d30:        start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) ?? now
        case .thisMonth:
            start = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        case .lastMonth:
            let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            start = calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? now
        case .all:
            start = now   // 全部历史：调用方用实际最早天数覆盖
        }
        return (fmt.string(from: start), fmt.string(from: end))
    }

    /// 组装小票；topModelsPerTool 控制每个工具列几个模型
    init(summary s: Summary, now: Date = Date(), calendar: Calendar = .current,
         startOverride: String? = nil, topModelsPerTool: Int = 5) {
        let (start, end) = Self.dateRangeLabel(s.range, now: now, calendar: calendar)
        rangeLabel = s.range.label
        startDate = startOverride ?? start
        endDate = end
        let df = DateFormatter()
        df.dateFormat = "yyyy年M月d日 HH:mm"
        issuedAt = df.string(from: now)

        totalCost = s.cost
        requests = s.requests
        unpricedCount = s.unpricedModels.count
        input = s.counts.input
        output = s.counts.output
        total = s.counts.total
        cacheHitRate = s.cacheHitRate
        activeDays = s.days.filter { $0.counts.total > 0 }.count
        avgPerActiveDay = activeDays > 0 ? s.cost / Double(activeDays) : 0

        // 工具 → 模型：优先用 toolModels（每个工具自己的模型明细，费用是本工具内的真实值）。
        // 不能直接用 ModelStat.cost —— 那是跨工具合并的全局费用，
        // 会在每个工具下重复出现同一笔钱，加起来远超总额（上一版就是这个错）。
        let byTool: [String: [StackPart]] = Dictionary(
            uniqueKeysWithValues: (s.toolModels ?? []).map { ($0.tool, $0.parts) })
        tools = s.tools.map { t -> ToolLine in
            if let parts = byTool[t.tool], !parts.isEmpty {
                let sorted = parts.sorted { $0.cost > $1.cost }
                let shown = sorted.prefix(topModelsPerTool).map { (model: $0.name, cost: $0.cost) }
                return ToolLine(tool: t.tool, cost: t.cost, models: Array(shown),
                                moreCount: max(0, sorted.count - topModelsPerTool))
            }
            // 拿不到明细：只列模型名，费用留 0（渲染成空白，不写假金额）
            let names = s.models.filter { $0.tools.contains(t.tool) }
                .sorted { $0.counts.total > $1.counts.total }
            let shown = names.prefix(topModelsPerTool).map { (model: $0.model, cost: 0.0) }
            return ToolLine(tool: t.tool, cost: t.cost, models: Array(shown),
                            moreCount: max(0, names.count - topModelsPerTool))
        }
        .sorted { $0.cost > $1.cost }
    }
}

// MARK: - 小票渲染（图片）

/// 把小票渲染成一张图（仿纸质小票：等宽字、锯齿边、虚线分隔）。
/// 用 NSImage 离屏绘制，既能存 PNG 也能直接复制/预览。
@MainActor
enum ReceiptRenderer {
    static let width: CGFloat = 380
    static let margin: CGFloat = 22

    /// 等宽字体（中文回落到系统字体，等宽数字仍然对齐）
    static func mono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func text(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: mono(size, weight: weight), .foregroundColor: NSColor.black])
    }

    static func draw(_ image: NSImage) -> Data? {
        image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:])
    }

    /// 生成小票图片
    static func render(_ d: ReceiptData, scale: CGFloat = 2) -> NSImage {
        let contentW = width - margin * 2
        // ---- 逐块绘制（先量高度再画，避免两次布局不一致） ----
        let title = "累 计 AI 账 单"
        func measure(_ s: NSAttributedString, width w: CGFloat) -> CGFloat {
            let r = s.boundingRect(with: NSSize(width: w, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading])
            return ceil(r.height)
        }

        var totalH: CGFloat = 30   // 顶部留白
        func add(_ h: CGFloat) { totalH += h }

        // 标题区
        add(measure(text(title, size: 22, weight: .bold), width: contentW) + 6)
        add(measure(text("经 TokenMeter 统计 · 本地数据", size: 10), width: contentW) + 14)

        // 区间 / 开具
        let rows1: [(String, String)] = [("区间", "\(d.startDate) – \(d.endDate)"), ("开具", d.issuedAt)]
        for _ in rows1 { add(16) }
        add(10)   // 虚线

        // 总费用
        add(16)
        add(measure(text("API 总费用", size: 11), width: contentW) + 4)
        add(measure(text(money(d.totalCost), size: 34, weight: .bold), width: contentW) + 4)
        add(measure(text("按 API 价格折算 · 非发票", size: 9), width: contentW) + 12)

        // 概览
        let stats: [(String, String)] = [
            ("请求数", num(d.requests)),
            ("活跃天数", "\(d.activeDays) 天"),
            ("活跃日均", money(d.avgPerActiveDay)),
        ]
        for _ in stats { add(17) }
        add(8)

        // 工具 / 模型
        add(14)
        for t in d.tools {
            add(18)                          // 工具名 + 该工具小计
            for _ in t.models { add(15) }    // 模型行
            if t.moreCount > 0 { add(14) }   // 「还有 N 个」
            add(5)
        }
        if !d.tools.isEmpty { add(6) }

        // Token 汇总
        add(8)
        let toks: [(String, String)] = [
            ("TOKEN 总量", Fmt.tokens(d.total)),
            ("输入", Fmt.tokens(d.input)),
            ("输出", Fmt.tokens(d.output)),
            ("缓存命中率", Fmt.percent(d.cacheHitRate)),
        ]
        for _ in toks { add(17) }

        // 尾注
        add(12)
        add(measure(text("由 TokenMeter 生成 · 数据仅在本机统计", size: 9), width: contentW) + 6)
        add(24)

        let height = max(totalH, 200)
        let img = NSImage(size: NSSize(width: width, height: height))
        img.lockFocus()
        defer { img.unlockFocus() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return img }

        // 纸底（米白）
        NSColor(calibratedWhite: 0.985, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        var y = height - 26
        func drawLine(_ s: NSAttributedString, x: CGFloat, yPos: CGFloat, align: NSTextAlignment = .left, width w: CGFloat? = nil) {
            let ww = w ?? contentW
            let r = s.boundingRect(with: NSSize(width: ww, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading])
            let rect = NSRect(x: x, y: yPos - r.height, width: ww, height: r.height)
            s.draw(in: rect)
        }
        /// 左右两端对齐的一行
        func drawPair(_ left: String, _ right: String, size: CGFloat = 11, weight: NSFont.Weight = .regular,
                      leftColor: NSColor = .black, rightColor: NSColor = .black) {
            let h = 15.0
            let la = NSAttributedString(string: left, attributes: [.font: mono(size, weight: weight), .foregroundColor: leftColor])
            let ra = NSAttributedString(string: right, attributes: [.font: mono(size, weight: weight), .foregroundColor: rightColor])
            la.draw(at: NSPoint(x: margin, y: y - h + 3))
            let rw = ra.size().width
            ra.draw(at: NSPoint(x: width - margin - rw, y: y - h + 3))
            y -= h
        }
        func dashed() {
            y -= 8
            let p = NSBezierPath()
            p.lineWidth = 0.8
            p.setLineDash([3, 3], count: 2, phase: 0)
            NSColor(calibratedWhite: 0.55, alpha: 1).setStroke()
            p.move(to: NSPoint(x: margin, y: y))
            p.line(to: NSPoint(x: width - margin, y: y))
            p.stroke()
            y -= 8
        }
        func centered(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, gap: CGFloat = 4) {
            let a = NSAttributedString(string: s, attributes: [.font: mono(size, weight: weight), .foregroundColor: NSColor.black])
            let w = a.size().width
            a.draw(at: NSPoint(x: (width - w) / 2, y: y - a.size().height))
            y -= a.size().height + gap
        }

        centered(title, size: 22, weight: .bold, gap: 3)
        centered("经 TokenMeter 统计 · 本地数据", size: 10, gap: 10)
        drawPair("区间", "\(d.startDate) – \(d.endDate)", size: 10)
        drawPair("开具", d.issuedAt, size: 10)
        dashed()

        centered("API 总费用", size: 11, gap: 2)
        centered(money(d.totalCost), size: 34, weight: .bold, gap: 2)
        centered("按 API 价格折算 · 非发票", size: 9, gap: 8)

        for (k, v) in stats { drawPair(k, v) }
        dashed()

        for t in d.tools {
            drawPair(t.tool.uppercased(), money(t.cost), size: 12, weight: .bold)
            for m in t.models {
                drawPair("  · " + m.model, m.cost > 0 ? money(m.cost) : "", size: 10,
                         leftColor: NSColor(calibratedWhite: 0.25, alpha: 1),
                         rightColor: NSColor(calibratedWhite: 0.25, alpha: 1))
            }
            if t.moreCount > 0 {
                drawPair("    还有 \(t.moreCount) 个", "", size: 9,
                         leftColor: NSColor(calibratedWhite: 0.55, alpha: 1),
                         rightColor: NSColor(calibratedWhite: 0.55, alpha: 1))
            }
            y -= 3
        }
        if !d.tools.isEmpty { dashed() }

        for (k, v) in toks { drawPair(k, v) }
        y -= 6
        centered("由 TokenMeter 生成 · 数据仅在本机统计", size: 9, gap: 0)

        // 上下锯齿边（撕纸感）
        NSColor(calibratedWhite: 0.985, alpha: 1).setFill()
        let tooth: CGFloat = 7
        for x in stride(from: 0, to: width, by: tooth) {
            // 顶边
            let top = NSBezierPath()
            top.move(to: NSPoint(x: x, y: height))
            top.line(to: NSPoint(x: x + tooth / 2, y: height - 5))
            top.line(to: NSPoint(x: x + tooth, y: height))
            top.close()
            NSColor.white.setFill()
            top.fill()
            // 底边
            let bottom = NSBezierPath()
            bottom.move(to: NSPoint(x: x, y: 0))
            bottom.line(to: NSPoint(x: x + tooth / 2, y: 5))
            bottom.line(to: NSPoint(x: x + tooth, y: 0))
            bottom.close()
            bottom.fill()
        }
        _ = ctx
        return img
    }

    /// 金额格式：$1,234.56
    static func money(_ v: Double) -> String {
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
    static func presentSave(model: AppModel, summary: Summary) {
        let startOverride: String? = nil
        let data = ReceiptData(summary: summary, startOverride: startOverride)
        let img = render(data)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TokenMeter-小票-\(DayKey.key(for: Date())).png"
        panel.canCreateDirectories = true
        panel.title = L10n.t("生成小票")
        panel.message = L10n.t("当前范围：") + summary.range.label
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
    static func copyToPasteboard(summary: Summary) {
        let img = render(ReceiptData(summary: summary))
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
    }
}

// MARK: - 预览窗口

/// 小票预览：看到效果再决定保存或者复制
struct ReceiptPreview: View {
    let summary: Summary
    @EnvironmentObject var model: AppModel
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 380)
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        .padding(18)
                } else {
                    ProgressView().padding(60)
                }
            }
            Divider()
            HStack(spacing: 10) {
                Spacer()
                Button(L10n.t("复制")) {
                    ReceiptRenderer.copyToPasteboard(summary: summary)
                    model.settingsMessage = L10n.t("小票已复制到剪贴板")
                }
                Button(L10n.t("保存 PNG…")) {
                    ReceiptRenderer.presentSave(model: model, summary: summary)
                }
                .keyboardShortcut("s", modifiers: .command)
            }
            .padding(12)
        }
        .frame(width: 420, height: 640)
        .task {
            image = ReceiptRenderer.render(ReceiptData(summary: summary))
        }
    }
}
#endif
