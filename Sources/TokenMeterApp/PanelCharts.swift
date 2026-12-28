#if os(macOS)
import SwiftUI
import Charts
import TokenMeterCore

extension PanelView {
    /// 选中/悬停格子的描边（两层画布共用）
    func drawHighlight(_ ctx: inout GraphicsContext, i: Int, firstWeekday: Int,
                       cell: CGFloat, gap: CGFloat) {
        let col = (firstWeekday + i) / 7
        let row = (firstWeekday + i) % 7
        let rect = CGRect(x: CGFloat(col) * (cell + gap), y: CGFloat(row) * (cell + gap),
                          width: cell, height: cell)
        let path = Path(roundedRect: rect, cornerRadius: 2.5)
        ctx.stroke(path, with: .color(.primary), lineWidth: 1.5)
    }

    /// 日历点选后显示的当天明细：总量 + 按当前维度（模型/工具）的前 5 项
    @ViewBuilder
    func dayDetail(day: String, stack: DayStack?) -> some View {
        let parts = (stack?.parts ?? [])
            .filter { disp($0.counts) > 0 }
            .sorted { disp($0.counts) > disp($1.counts) }
        let total = parts.reduce(Int64(0)) { $0 + disp($1.counts) }
        let cost = parts.reduce(0.0) { $0 + $1.cost }
        let weekday: String = {
            guard let d = DayKey.date(for: day) else { return "" }
            let names = L10n.isEnglish ? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                                    : ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let idx = Calendar.current.component(.weekday, from: d) - 1
            return (0..<7).contains(idx) ? names[idx] : ""
        }()
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("\(String(day.dropFirst(5))) \(weekday)").font(.system(size: 11, weight: .medium))
                Spacer()
                Text(Fmt.tokens(total)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                Text(Fmt.cost(cost)).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
            }
            if parts.isEmpty {
                Text(L10n.t("当天没有用量记录")).font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                ForEach(Array(parts.prefix(5).enumerated()), id: \.offset) { i, p in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.theme.palette[i % model.theme.palette.count])
                            .frame(width: 5, height: 5)
                        Text(p.name).font(.system(size: 10)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(Fmt.tokens(disp(p.counts))).font(.system(size: 10)).monospacedDigit()
                        Text(Fmt.percent(total > 0 ? Double(disp(p.counts)) / Double(total) : 0))
                            .font(.system(size: 10)).monospacedDigit().foregroundStyle(.tertiary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
        .transition(.opacity)
    }

    /// 使用习惯：7 行（周日…周六）× 24 列（小时）的用量热力图。
    /// 回答「一周里什么时候最烧钱」，数据来自 Summary.habitGrid（168 个格子）。
    /// 注意：这一块统计**全部历史**，不跟随上方范围切换（和日历热力图一致）——
    /// 只算当天的话整张图只有一个格子会亮，看不出习惯。
    func habitSection(_ s: Summary) -> some View {
        let cells = (s.habitGrid?.count == 168) ? (s.habitGrid ?? []) : []
        let nonZero = cells.filter { $0 > 0 }.sorted()
        let levelCount = 6
        let thresholds: [Int64] = (1...levelCount).map { k in
            guard !nonZero.isEmpty else { return 0 }
            let idx = min(nonZero.count - 1, Int(Double(nonZero.count) * Double(k) / Double(levelCount)))
            return nonZero[idx]
        }
        let base = (colorScheme == .dark ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.90, alpha: 1))
            .usingColorSpace(.sRGB) ?? .gray
        let solid = model.theme.primary.stableSRGB(dark: colorScheme == .dark)
        let tints: [Color] = (0..<levelCount).map { i in
            let lv = 0.14 + 0.86 * Double(i) / Double(levelCount - 1)
            return Color(nsColor: base.blended(withFraction: CGFloat(lv), of: solid) ?? solid)
        }
        let emptyColor = Color(nsColor: colorScheme == .light ? NSColor(white: 0.86, alpha: 1)
                                                                : NSColor(white: 0.30, alpha: 1))
        let gap: CGFloat = 2
        let cell = min(16, max(5, (352 - 16 - gap * 23) / 24))
        let gridW = 24 * (cell + gap) - gap
        let gridH = 7 * (cell + gap) - gap
        let weekdayNames = L10n.isEnglish ? ["S", "M", "T", "W", "T", "F", "S"]
                                        : ["日", "一", "二", "三", "四", "五", "六"]

        return VStack(alignment: .leading, spacing: 8) {
            let dayCount = (s.calendarDays ?? []).filter { $0.counts.total > 0 }.count
            HStack(spacing: 8) {
                collapsibleTitle(L10n.t("使用习惯 · 周几 × 小时"), key: "habit")
                Text(L10n.t("全部历史") + " · \(dayCount)" + L10n.t("天有数据"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 6)
                    .fixedSize()
            }
            if !isCollapsed("habit") {
                if cells.isEmpty {
                    emptyNote
                } else {
                    HStack(alignment: .top, spacing: 4) {
                        VStack(spacing: gap) {
                            ForEach(0..<7, id: \.self) { wd in
                                Text(weekdayNames[wd])
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 12, height: cell)
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Canvas { ctx, _ in
                                for wd in 0..<7 {
                                    for h in 0..<24 {
                                        let rect = CGRect(x: CGFloat(h) * (cell + gap),
                                                          y: CGFloat(wd) * (cell + gap),
                                                          width: cell, height: cell)
                                        let path = Path(roundedRect: rect, cornerRadius: 2)
                                        let v = cells[wd * 24 + h]
                                        if v <= 0 {
                                            ctx.fill(path, with: .color(emptyColor))
                                        } else {
                                            let idx = thresholds.firstIndex(where: { v <= $0 }) ?? (levelCount - 1)
                                            ctx.fill(path, with: .color(tints[idx]))
                                        }
                                    }
                                }
                            }
                            .frame(width: gridW, height: gridH)
                            ZStack(alignment: .leading) {
                                ForEach([0, 6, 12, 18], id: \.self) { h in
                                    Text("\(h)" + L10n.t("时"))
                                        .font(.system(size: 8))
                                        .foregroundStyle(.tertiary)
                                        .offset(x: CGFloat(h) * (cell + gap))
                                }
                            }
                            .frame(width: gridW, height: 10, alignment: .leading)
                        }
                    }
                    Text(L10n.t("颜色越深表示那个时段用量越大；横向是小时，纵向是周几"))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    /// 悬浮框站位：放到鼠标对侧，避免挡光标和被悬停的柱子。
    func tooltipX(cursor: CGFloat, width: CGFloat, halfWidth: CGFloat) -> CGFloat {
        let gap: CGFloat = 10
        if cursor < width / 2 {
            return max(halfWidth + gap, width - halfWidth - gap)
        }
        return min(width - halfWidth - gap, halfWidth + gap)
    }

    /// 图表配色：同一模型在所有图表里颜色一致，且不同模型不会撞色。
    func seriesColors(_ names: [String], globalOrder: [String]) -> [String: Color] {
        var ordered = globalOrder.filter { names.contains($0) }
        ordered += names.filter { !ordered.contains($0) }.sorted()
        var map: [String: Color] = [:]
        let board = AppTheme.distinct
        let usePalette = ordered.count <= board.count
        for (i, name) in ordered.enumerated() {
            if usePalette {
                map[name] = board[i]
            } else {
                let hue = (Double(i) * 0.6180339887 + 0.13).truncatingRemainder(dividingBy: 1)
                map[name] = Color(hue: hue, saturation: 0.72, brightness: 0.95)
            }
        }
        return map
    }

    func hoursSection(_ s: Summary) -> some View {
        let stacks = s.hoursByModel ?? []
        let data: [HourStack] = stacks.isEmpty
            ? s.hours.map { HourStack(hour: $0.hour, parts: $0.counts.total > 0
                ? [StackPart(name: L10n.t("全部模型"), counts: $0.counts, cost: $0.cost)] : []) }
            : stacks
        var seriesTotals: [String: Int64] = [:]
        for h in data { for p in h.parts { seriesTotals[p.name, default: 0] += disp(p.counts) } }
        let series = seriesTotals.sorted { $0.value > $1.value }.map(\.key)
        let colorMap = seriesColors(series, globalOrder: s.models.map(\.model))
        let totalTokens = seriesTotals.values.reduce(0, +)
        let grandTotal = max(1, totalTokens)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                collapsibleTitle(L10n.t("逐小时用量") + " · " + s.hoursMode, key: "hours", fill: false, selfHighlight: false)
                Spacer(minLength: 8)
                Text(L10n.t("总计") + " " + Fmt.tokens(totalTokens))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }
            .background(rowTapLayer("hours"))
            if !isCollapsed("hours") {
                Chart {
                    ForEach(data, id: \.hour) { h in
                        BarMark(x: .value("小时", Self.hourKey(h.hour)), y: .value("Tokens", 0))
                            .foregroundStyle(.clear)
                    }
                    ForEach(data, id: \.hour) { h in
                        ForEach(h.parts, id: \.name) { part in
                            BarMark(
                                x: .value("小时", Self.hourKey(h.hour)),
                                y: .value("Tokens", Double(disp(part.counts)))
                            )
                            .foregroundStyle(by: .value("模型", part.name))
                            .cornerRadius(2)
                            .opacity(hoveredHour == nil || hoveredHour == h.hour ? 1 : 0.35)
                        }
                    }
                }
                .chartForegroundStyleScale(domain: series, range: series.map { colorMap[$0] ?? .gray })
                .chartLegend(.hidden)
                .chartXScale(domain: (0..<24).map(Self.hourKey))
                .chartXAxis {
                    AxisMarks(values: ["03", "09", "15", "21"]) { value in
                        AxisValueLabel {
                            if let key = value.as(String.self), let h = Int(key) {
                                Text("\(h)" + L10n.t("时")).font(.caption2)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(Fmt.compactTokens(Int64(v))).font(.caption2)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            Rectangle().fill(.clear).contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        guard let plotAnchor = proxy.plotFrame else { hoveredHour = nil; return }
                                        let frame = geo[plotAnchor]
                                        if let key: String = proxy.value(atX: loc.x - frame.origin.x),
                                           let hour = Int(key) {
                                            hoveredHour = (0...23).contains(hour) ? hour : nil
                                        } else {
                                            hoveredHour = nil
                                        }
                                    case .ended:
                                        hoveredHour = nil
                                    }
                                }
                            if let hh = hoveredHour,
                               let stat = data.first(where: { $0.hour == hh }),
                               let plotAnchor = proxy.plotFrame,
                               let xPos = proxy.position(forX: Self.hourKey(hh)) {
                                let frame = geo[plotAnchor]
                                let total = stat.parts.reduce(Int64(0)) { $0 + disp($1.counts) }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(format: "%02d:00 – %02d:59", hh, hh))
                                        .font(.caption2).foregroundStyle(.secondary)
                                    HStack(spacing: 4) {
                                        Text(Fmt.tokens(total)).font(.caption).bold().monospacedDigit()
                                        Text("tokens").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    ForEach(stat.parts.prefix(3), id: \.name) { part in
                                        HStack(spacing: 4) {
                                            Circle().fill(colorMap[part.name] ?? .gray).frame(width: 5, height: 5)
                                            Text(part.name).font(.caption2).lineLimit(1)
                                            Spacer(minLength: 6)
                                            Text(Fmt.compactTokens(disp(part.counts)))
                                                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(6)
                                .frame(width: 165)
                                .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                                .position(x: tooltipX(cursor: xPos + frame.origin.x, width: geo.size.width, halfWidth: 88), y: 34)
                                .allowsHitTesting(false)
                            }
                        }
                    }
                }
                .frame(height: 96)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                    GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 3) {
                    ForEach(series.prefix(4), id: \.self) { name in
                        HStack(spacing: 4) {
                            Circle().fill(colorMap[name] ?? .gray).frame(width: 6, height: 6)
                            Text(name)
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .minimumScaleFactor(0.85)
                                .help(name)
                            Text(Fmt.percent(Double(seriesTotals[name] ?? 0) / Double(grandTotal)))
                                .font(.system(size: 10)).monospacedDigit().foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    func trendSection(_ s: Summary) -> some View {
        let byModel = trendStackMode == "model"
        let stacks: [DayStack] = byModel ? (s.trendByModel ?? []) : (s.trendByTool ?? [])
        let fallback: [DayStack] = (s.trendDays ?? []).map { d in
            DayStack(day: d.day, parts: d.counts.total > 0
                ? [StackPart(name: L10n.t(byModel ? "全部模型" : "全部工具"), counts: d.counts, cost: d.cost)] : [])
        }
        let data = stacks.isEmpty ? fallback : stacks
        var seriesTotals: [String: Int64] = [:]
        for d in data { for p in d.parts { seriesTotals[p.name, default: 0] += disp(p.counts) } }
        let series = seriesTotals.sorted { $0.value > $1.value }.map(\.key)
        let colorMap = seriesColors(series, globalOrder: s.models.map(\.model))
        let totalTokens = seriesTotals.values.reduce(0, +)
        let grandTotal = max(1, totalTokens)
        let calStacks: [DayStack] = byModel ? (s.calendarByModel ?? []) : (s.calendarByTool ?? [])
        let calendarStacks = calStacks.isEmpty ? data : calStacks
        var calendarTotals: [String: Int64] = [:]
        for d in calendarStacks { calendarTotals[d.day] = d.parts.reduce(Int64(0)) { $0 + disp($1.counts) } }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                collapsibleTitle(L10n.t(byModel ? "每日用量 · 按模型" : "每日用量 · 按工具"), key: "trend",
                                 fill: false, selfHighlight: false)
                Spacer()
                Text(L10n.t("总计") + " " + Fmt.tokens(totalTokens))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                Picker("", selection: Binding(
                    get: { trendViewMode },
                    set: { v in
                        withAnimation(.easeInOut(duration: animDuration)) { trendViewMode = v }
                        UserDefaults.standard.set(v, forKey: "trendViewMode")
                    }
                )) {
                    Text(L10n.t("趋势")).tag("bars")
                    Text(L10n.t("日历")).tag("calendar")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 84)
                Picker("", selection: Binding(
                    get: { trendStackMode },
                    set: { v in
                        withAnimation(.easeInOut(duration: animDuration)) { trendStackMode = v }
                        UserDefaults.standard.set(v, forKey: "trendStackMode")
                    }
                )) {
                    Text(L10n.t("工具")).tag("tool")
                    Text(L10n.t("模型")).tag("model")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 84)
            }
            .background(rowTapLayer("trend"))
            if !isCollapsed("trend") {
                Group {
                    if data.allSatisfy({ $0.parts.isEmpty }) {
                        emptyNote.transition(.opacity)
                    } else if trendViewMode == "calendar" {
                        trendCalendar(data: calendarStacks, dayTotals: calendarTotals, tint: model.theme.primary)
                            .transition(.opacity)
                    } else {
                        let labelDays = [0, 7, 14, 21, 29].compactMap { data.indices.contains($0) ? data[$0].day : nil }
                        Chart {
                            ForEach(data, id: \.day) { d in
                                ForEach(d.parts, id: \.name) { part in
                                    BarMark(
                                        x: .value("日期", d.day),
                                        y: .value("Tokens", Double(disp(part.counts)))
                                    )
                                    .foregroundStyle(by: .value("系列", part.name))
                                    .cornerRadius(2)
                                    .opacity(hoveredDay == nil || hoveredDay == d.day ? 1 : 0.35)
                                }
                            }
                        }
                        .chartForegroundStyleScale(domain: series, range: series.map { colorMap[$0] ?? .gray })
                        .chartLegend(.hidden)
                        .chartXAxis {
                            AxisMarks(values: labelDays) { value in
                                AxisValueLabel {
                                    if let str = value.as(String.self) {
                                        Text(String(str.dropFirst(5))).font(.caption2)
                                    }
                                }
                            }
                        }
                        .chartYAxis {
                            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                                AxisValueLabel {
                                    if let v = value.as(Double.self) {
                                        Text(Fmt.compactTokens(Int64(v))).font(.caption2)
                                    }
                                }
                            }
                        }
                        .chartOverlay { proxy in
                            GeometryReader { geo in
                                ZStack(alignment: .topLeading) {
                                    Rectangle().fill(.clear).contentShape(Rectangle())
                                        .onContinuousHover { phase in
                                            switch phase {
                                            case .active(let loc):
                                                guard let plotAnchor = proxy.plotFrame else { hoveredDay = nil; return }
                                                let frame = geo[plotAnchor]
                                                if let day: String = proxy.value(atX: loc.x - frame.origin.x) {
                                                    hoveredDay = day
                                                } else {
                                                    hoveredDay = nil
                                                }
                                            case .ended:
                                                hoveredDay = nil
                                            }
                                        }
                                    if let hd = hoveredDay,
                                       let d = data.first(where: { $0.day == hd }),
                                       let plotAnchor = proxy.plotFrame,
                                       let xPos = proxy.position(forX: hd) {
                                        let frame = geo[plotAnchor]
                                        let total = d.parts.reduce(Int64(0)) { $0 + disp($1.counts) }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(d.day.dropFirst(5)) · \(Fmt.tokens(total))")
                                                .font(.caption2).foregroundStyle(.secondary)
                                            ForEach(d.parts.prefix(4), id: \.name) { part in
                                                HStack(spacing: 4) {
                                                    Circle().fill(colorMap[part.name] ?? .gray).frame(width: 5, height: 5)
                                                    Text(part.name).font(.caption2).lineLimit(1)
                                                    Spacer(minLength: 6)
                                                    Text(Fmt.tokens(disp(part.counts))).font(.caption2).monospacedDigit()
                                                }
                                            }
                                        }
                                        .padding(6)
                                        .frame(width: 155)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
                                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                                        .position(x: tooltipX(cursor: xPos + frame.origin.x, width: geo.size.width, halfWidth: 82), y: 36)
                                        .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .frame(height: 96)
                        .transition(.opacity)
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(series.prefix(6), id: \.self) { name in
                                HStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(colorMap[name] ?? .gray)
                                        .frame(width: 8, height: 8)
                                    Text(name).font(.caption2).lineLimit(1).help(name)
                                    Spacer(minLength: 4)
                                    Text(Fmt.compactTokens(seriesTotals[name] ?? 0))
                                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                                    Text(Fmt.percent(Double(seriesTotals[name] ?? 0) / Double(grandTotal)))
                                        .font(.caption2).monospacedDigit()
                                        .foregroundStyle(colorScheme == .light ? Color.secondary : Color.secondary.opacity(0.45))
                                        .frame(width: 42, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                .animation(.easeInOut(duration: animDuration), value: trendStackMode)
                .animation(.easeInOut(duration: animDuration), value: trendViewMode)
            }
        }
    }

    func trendCalendar(data: [DayStack], dayTotals: [String: Int64], tint: Color) -> some View {
        let cal = Calendar.current
        let dates: [(day: String, date: Date)] = data.compactMap { d in
            DayKey.date(for: d.day).map { (d.day, $0) }
        }
        let levelCount = 8
        let sortedNonZero = dayTotals.values.filter { $0 > 0 }.sorted()
        let thresholds: [Int64] = (1...levelCount).map { k in
            guard !sortedNonZero.isEmpty else { return 0 }
            let idx = min(sortedNonZero.count - 1,
                          Int(Double(sortedNonZero.count) * Double(k) / Double(levelCount)))
            return sortedNonZero[idx]
        }
        let firstWeekday = dates.first.map { cal.component(.weekday, from: $0.date) - 1 } ?? 0
        let gap: CGFloat = 2
        let weekCount = max(1, Int(ceil(Double(firstWeekday + dates.count) / 7.0)))
        let available: CGFloat = 352
        let cell = min(20, max(6, (available - gap * CGFloat(weekCount - 1)) / CGFloat(weekCount)))
        let gridW = CGFloat(weekCount) * (cell + gap) - gap
        let gridH = 7 * (cell + gap) - gap

        let base = (colorScheme == .dark ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.90, alpha: 1))
            .usingColorSpace(.sRGB) ?? .gray
        let solid = tint.stableSRGB(dark: colorScheme == .dark)
        let tints: [Color] = (0..<levelCount).map { i in
            let lv = 0.16 + 0.84 * Double(i) / Double(levelCount - 1)
            return Color(nsColor: base.blended(withFraction: CGFloat(lv), of: solid) ?? solid)
        }
        let emptyColor = Color(nsColor: colorScheme == .light
            ? NSColor(white: 0.86, alpha: 1)
            : NSColor(white: 0.30, alpha: 1))

        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for i in dates.indices {
                        let col = (firstWeekday + i) / 7
                        let row = (firstWeekday + i) % 7
                        let rect = CGRect(x: CGFloat(col) * (cell + gap),
                                          y: CGFloat(row) * (cell + gap),
                                          width: cell, height: cell)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(emptyColor))
                    }
                }
                Canvas { ctx, _ in
                    for (i, item) in dates.enumerated() {
                        let tokens = dayTotals[item.day] ?? 0
                        guard tokens > 0 else {
                            if selectedDay == item.day || hoveredDay == item.day {
                                drawHighlight(&ctx, i: i, firstWeekday: firstWeekday, cell: cell, gap: gap)
                            }
                            continue
                        }
                        let col = (firstWeekday + i) / 7
                        let row = (firstWeekday + i) % 7
                        let rect = CGRect(x: CGFloat(col) * (cell + gap),
                                          y: CGFloat(row) * (cell + gap),
                                          width: cell, height: cell)
                        let path = Path(roundedRect: rect, cornerRadius: 2.5)
                        let idx = thresholds.firstIndex(where: { tokens <= $0 }) ?? (thresholds.count - 1)
                        ctx.fill(path, with: .color(tints[idx]))
                        if selectedDay == item.day || hoveredDay == item.day {
                            drawHighlight(&ctx, i: i, firstWeekday: firstWeekday, cell: cell, gap: gap)
                        }
                    }
                }
            }
            .frame(width: gridW, height: gridH)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let col = Int(p.x / (cell + gap))
                    let row = Int(p.y / (cell + gap))
                    let idx = col * 7 + row - firstWeekday
                    hoveredDay = (idx >= 0 && idx < dates.count) ? dates[idx].day : nil
                case .ended:
                    hoveredDay = nil
                }
            }
            .onAppear {
                guard selectedDay == nil else { return }
                let todayKey = DayKey.key(for: Date())
                if dates.contains(where: { $0.day == todayKey }) {
                    selectedDay = todayKey
                } else if let last = dates.last?.day {
                    selectedDay = last
                }
                if let d = ProcessInfo.processInfo.environment["TOKENMETER_SELECT_DAY"],
                   dates.contains(where: { $0.day == d }) {
                    selectedDay = d
                }
            }
            .gesture(SpatialTapGesture().onEnded { v in
                let col = Int(v.location.x / (cell + gap))
                let row = Int(v.location.y / (cell + gap))
                let idx = col * 7 + row - firstWeekday
                guard idx >= 0, idx < dates.count else { selectedDay = nil; return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedDay = (selectedDay == dates[idx].day) ? nil : dates[idx].day
                }
            })
            HStack(spacing: 4) {
                Text(L10n.t("少")).font(.system(size: 9)).foregroundStyle(.tertiary)
                ForEach(Array(tints.enumerated()), id: \.offset) { i, _ in
                    RoundedRectangle(cornerRadius: 2).fill(tints[i]).frame(width: 9, height: 9)
                }
                Text(L10n.t("多")).font(.system(size: 9)).foregroundStyle(.tertiary)
                Spacer()
                Text("\(dayTotals.values.filter { $0 > 0 }.count)" + L10n.t(" 天有记录"))
                    .font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            if let sel = selectedDay {
                dayDetail(day: sel, stack: data.first { $0.day == sel })
            } else {
                Text(hoveredDay.flatMap { d in dayTotals[d].map { "\(String(d.dropFirst(5))) · \(Fmt.tokens($0))" } }
                     ?? L10n.t("点按格子查看当天明细"))
                    .font(.system(size: 10))
                    .foregroundStyle(hoveredDay == nil ? .tertiary : .secondary)
            }
        }
    }
}
#endif
