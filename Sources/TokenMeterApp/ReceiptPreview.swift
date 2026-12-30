#if os(macOS)
import SwiftUI
import AppKit
import TokenMeterCore

/// 小票预览：支持快捷预设、起止日历调整、按工具/按项目视角切换，看到效果再决定保存或者复制
struct ReceiptPreview: View {
    private enum DateEdge { case start, end }

    @EnvironmentObject var model: AppModel
    @State private var image: NSImage?
    @State private var compactMode = false
    @State private var breakdown: ReceiptData.BreakdownMode = .tool

    @State private var startDate: Date
    @State private var endDate: Date
    @State private var editingEdge: DateEdge? = nil
    @State private var hoveredPreset: RangeKind? = nil
    @State private var hoveredEdge: DateEdge? = nil

    @State private var renderedKey: String?
    @State private var computing = false
    private let snapshot: ReportSnapshot
    private var renderKey: String { "\(Self.dayKey(startDate))-\(Self.dayKey(endDate))-\(compactMode)-\(breakdown.rawValue)" }
    private var previewLabel: String {
        "\(Self.dayKey(startDate)) – \(Self.dayKey(endDate)) · \(snapshot.label)"
    }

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

    init(snapshot: ReportSnapshot) {
        self.snapshot = snapshot
        let now = snapshot.asOf
        let (presetStart, presetEnd) = Self.presetDates(snapshot.range, now: now, earliestKey: snapshot.earliest)
        let env = ProcessInfo.processInfo.environment
        let from = env["TOKENMETER_RECEIPT_FROM"].flatMap { DayKey.date(from: $0) } ?? presetStart
        let to = env["TOKENMETER_RECEIPT_TO"].flatMap { DayKey.date(from: $0) } ?? presetEnd
        let clampedTo = min(to, now)
        _startDate = State(initialValue: min(from, clampedTo))
        _endDate = State(initialValue: clampedTo)
    }

    /// 判断当前选中的起止日期是否正好命中某个快捷预设
    private var activePreset: RangeKind? {
        let curS = Self.dayKey(startDate)
        let curE = Self.dayKey(endDate)
        let now = snapshot.asOf
        let earliest = snapshot.earliest
        for p in [snapshot.range] + Self.presets {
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
        let (ps, pe) = Self.presetDates(r, now: snapshot.asOf, earliestKey: snapshot.earliest)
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
        let today = cal.startOfDay(for: snapshot.asOf)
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

                // 按需展开的内联图形日历抽屉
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
                            in: ...snapshot.asOf,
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
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Picker("", selection: $breakdown) {
                        Text(L10n.t("按工具")).tag(ReceiptData.BreakdownMode.tool)
                        Text(L10n.t("按项目")).tag(ReceiptData.BreakdownMode.project)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150)
                    Spacer()
                    Picker("", selection: $compactMode) {
                        Text(L10n.t("完整展示")).tag(false)
                        Text(L10n.t("只展示前 5 模型")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 210)
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button(L10n.t("复制")) {
                        guard let image, renderedKey == renderKey else { return }
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        if pb.writeObjects([image]) { model.settingsMessage = L10n.t("小票已复制到剪贴板") }
                    }
                    .disabled(image == nil || renderedKey != renderKey)
                    .help(previewLabel)
                    Button(L10n.t("保存 PNG…")) {
                        guard let image, renderedKey == renderKey else { return }
                        ReceiptRenderer.presentSave(model: model, image: image, label: previewLabel)
                    }
                    .disabled(image == nil || renderedKey != renderKey)
                    .help(previewLabel)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(width: 430, height: 700)
        .task(id: renderKey) {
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
        renderedKey = nil
        image = nil
        let key = renderKey
        let sKey = Self.dayKey(startDate)
        let eKey = Self.dayKey(endDate)
        let preset = activePreset
        let mode = breakdown
        let data = snapshot
        let sum = await Task.detached(priority: .userInitiated) {
            data.summary(start: sKey, end: eKey, series: false)
        }.value
        guard !Task.isCancelled, key == renderKey else { return }
        image = ReceiptRenderer.render(
            ReceiptData(summary: sum, now: data.asOf, topModelsPerTool: topLimit, customStart: sKey, customEnd: eKey,
                        presetRange: preset, scope: data.scope, breakdown: mode),
            icons: model.harnessIcons
        )
        renderedKey = key
        computing = false
    }
}
#endif
