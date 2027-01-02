#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 亮底玻璃用较深的颜色。警戒线与面板一致，不随用户的橙色或粉色主题改变含义。
private func quotaTint(_ percent: Double, dark: Bool) -> Color {
    if percent <= 10 { return dark ? Color(red: 1, green: 0.39, blue: 0.38) : Color(red: 0.79, green: 0.09, blue: 0.12) }
    if percent <= 30 { return dark ? Color(red: 1, green: 0.69, blue: 0.21) : Color(red: 0.7, green: 0.32, blue: 0.02) }
    return dark ? Color(red: 0.30, green: 0.93, blue: 0.81) : Color(red: 0, green: 0.45, blue: 0.40)
}

/// 刷新时或到点才格式化读屏文案，避免扫描和拖动频繁重算时间。
struct DockQuotaRow<Content: View>: View {
    let quota: DockQuota?
    let detail: String
    @ViewBuilder let content: (_ historical: Bool) -> Content
    @State private var asOf = Date()
    @State private var voice = ""

    var body: some View {
        if let quota {
            content(quota.isHistorical(at: asOf))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(detail))
                .accessibilityValue(Text(voice))
                .task(id: quota) {
                    let deadlines = quota.items.compactMap(\.window.resetAt) + [quota.staleAt]
                    while !Task.isCancelled {
                        asOf = Date()
                        voice = quota.accessibilityText(now: asOf)
                        guard let next = deadlines.filter({ $0 > asOf }).min() else { return }
                        do { try await Task.sleep(for: .seconds(next.timeIntervalSince(asOf))) } catch { return }
                    }
                }
        } else {
            content(false).help(detail)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(detail))
        }
    }
}

/// 仅作为图标的 overlay，不参与坞的布局或拖动命中。
struct DockQuotaRing: View {
    let quota: DockQuota
    let historical: Bool
    let dark: Bool
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var sweep = 0

    var body: some View {
        arc
            .frame(width: diameter, height: diameter)
            .onAppear { appeared = true }
            .overlay {
                DockQuotaHoverArea(quota: quota, dark: dark, reduceMotion: reduceMotion) {
                    if !reduceMotion { sweep &+= 1 }
                }
            }
            .accessibilityHidden(true)
    }

    private var arc: some View {
        QuotaRingMark(quota: quota, diameter: diameter, dark: dark, historical: historical,
                      appeared: appeared, sweep: sweep)
    }
}

/// 两个模型组从十二点分别沿左、右半圈向下走。每段有独立的底轨和动画。
struct QuotaRingMark: View {
    let quota: DockQuota
    let diameter: CGFloat
    let dark: Bool
    var panelTint: Color?
    var historical = false
    var appeared = true
    var sweep = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(quota.limits.indices, id: \.self) { index in
                segment(index)
            }
        }
        .frame(width: diameter, height: diameter)
        .opacity(historical ? 0.52 : 1)
        .allowsHitTesting(false)
    }

    private func segment(_ index: Int) -> some View {
        let count = quota.limits.count
        let value = quota.limits[index].percent
        let compact = panelTint != nil
        let width: CGFloat = compact ? (count == 1 ? 2.5 : 2) : (diameter > 32 ? 2.25 : 2)
        let gap = count == 1 ? 0.0 : compact ? 0.061 : 0.024
        let span = 1.0 / Double(count) - 2 * gap
        let fraction = appeared || reduceMotion ? (value ?? 0) / 100 : 0
        let empty = value == 0
        let tint: Color = if let value, let panelTint {
            value <= 10 ? .red : value <= 30 ? .orange : panelTint
        } else if let value {
            quotaTint(value, dark: dark)
        } else { .secondary }
        let track = empty ? tint.opacity(0.76)
            : compact ? tint.opacity(0.22) : (dark ? Color.white : .black).opacity(0.22)
        let dash: [CGFloat] = empty ? (compact ? [1.4, 1.2] : [1.5, 2]) : []
        return ZStack {
            Circle().trim(from: 0, to: span)
                .stroke(track, style: StrokeStyle(lineWidth: width, dash: dash))
            Circle().trim(from: 0, to: span * fraction)
                .stroke(LinearGradient(colors: [tint, tint.opacity(compact ? 1 : 0.71), tint],
                                       startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .animation(reduceMotion ? nil : .easeInOut(duration: compact ? 0.3 : 0.52), value: fraction)
            if !compact && !reduceMotion && !historical && (value ?? 0) > 0 {
                Circle().fill(.white)
                    .frame(width: width + 0.5, height: width + 0.5)
                    .shadow(color: tint, radius: 2.5)
                    .offset(x: (diameter - width) / 2)
                    .keyframeAnimator(initialValue: 0.0, trigger: sweep) { spark, progress in
                        spark.rotationEffect(.degrees(360 * progress * span * fraction))
                            .opacity(sin(.pi * progress))
                    } keyframes: { _ in
                        MoveKeyframe(0)
                        CubicKeyframe(1, duration: 0.58)
                    }
            }
        }
        .padding(width / 2)
        .rotationEffect(.degrees(-90 + 360 * (gap + (count == 2 ? 0 : Double(index) / Double(count)))))
        .scaleEffect(x: count == 2 && index == 0 ? -1 : 1, y: 1)
    }
}

/// 右侧只改变底板的轮廓。文字按最终尺寸排版，面板在展开期间保持原位置。
private struct DockQuotaReveal: ViewModifier, Animatable {
    var progress: CGFloat
    let tint: Color
    let dark: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(1, max(0, progress))
        // 宽度先展开，高度随后跟上，右缘始终贴近图标。
        let width = 1 - pow(1 - p, 4)
        let height = 1 - pow(1 - p * p, 6)
        let t = min(1, max(0, (p - 0.33) / 0.52))
        let clarity = t * t * (3 - 2 * t)
        let glow = pow(1 - p, 3)
        let shell = RoundedRectangle(cornerRadius: 15 + 11 * (1 - height), style: .continuous)

        content
            .opacity(clarity)
            .blur(radius: 2 * (1 - clarity))
            .mask {
                shell.scaleEffect(x: width, y: height, anchor: .trailing)
                    .blur(radius: 6 * (1 - clarity))
            }
            .background {
                GeometryReader { proxy in
                    let w = 28 + (proxy.size.width - 28) * width
                    let h = 28 + (proxy.size.height - 28) * height
                    shell.fill(dark ? Color(white: 0.095) : Color(white: 0.99))
                        .overlay(LinearGradient(colors: [tint.opacity(0.10 + 0.40 * glow), .clear],
                                                startPoint: .topTrailing, endPoint: .center))
                        .clipShape(shell)
                        .overlay(shell.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                        .overlay(shell.strokeBorder(tint.opacity(0.85 * glow), lineWidth: 1.4))
                        .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                        .frame(width: w, height: h)
                        .position(x: proxy.size.width - w / 2, y: proxy.size.height / 2)
                }
            }
            .opacity(min(1, p * 8))
    }
}

/// 只在悬停时创建。每个重置时间始终与服务返回的同一行额度配对。
struct DockQuotaTip: View {
    let quota: DockQuota
    let dark: Bool
    let dockOnRight: Bool
    let reduceMotion: Bool
    @State private var revealed = false

    private var tint: Color {
        quota.limits.count == 1 ? quotaTint(quota.limits[0].percent ?? 0, dark: dark) : .accentColor
    }
    private var visible: Bool { reduceMotion || revealed }

    var body: some View {
        Group {
            if dockOnRight {
                contents
                    .modifier(DockQuotaReveal(progress: visible ? 1 : 0, tint: tint, dark: dark))
                    .animation(reduceMotion ? nil : .linear(duration: 0.30), value: visible)
                    .environment(\.colorScheme, dark ? .dark : .light)
            } else {
                leftCard.opacity(visible ? 1 : 0)
                    .scaleEffect(visible ? 1 : 0.94, anchor: .leading)
                    .offset(x: visible ? 0 : -6)
                    .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.87), value: visible)
            }
        }
        .padding(10)
        .fixedSize()
        .onAppear { revealed = true }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(quota.name).font(.system(size: 13, weight: .semibold))
                if let plan = quota.plan {
                    Text(plan).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(QuotaText.updatedText(quota.updatedAt))
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize()
            }
            Divider()
            TimelineView(.periodic(from: .now, by: 1)) { time in
                VStack(alignment: .leading, spacing: 9) {
                    let advices = QuotaAdvisor.advice(for: quota.provider, now: time.date)
                    ForEach(quota.items.indices, id: \.self) { i in
                        let item = quota.items[i]
                        if let group = item.heading {
                            Text(group).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary).padding(.top, i == 0 ? 0 : 3)
                        }
                        row(item.window, index: i, now: time.date,
                            advice: advices.first { $0.window == item.window })
                    }
                }
            }
            if quota.refreshFailed {
                Label(L10n.t("刷新失败，显示上次结果"), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: L10n.isEnglish ? 284 : 264)
    }

    private var leftCard: some View {
        contents.background {
            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
            shape.fill(dark ? Color(white: 0.095) : Color(white: 0.99))
                .overlay(shape.fill(LinearGradient(colors: [tint.opacity(0.10), .clear],
                                                   startPoint: .topLeading,
                                                   endPoint: .center)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        }
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    private func row(_ window: QuotaWindow, index: Int, now: Date, advice: QuotaAdvice?) -> some View {
        let selected = quota.limits.contains { $0.index == index && $0.percent != nil }
        let value = QuotaText.remainingText(window.remainingPercent)
        let reset = QuotaText.resetLine(window.resetAt, remaining: window.remainingPercent, now: now, countdown: .live)
        let expired = window.resetAt.map { $0 <= now } ?? false
        let color = window.remainingPercent.map { quotaTint($0, dark: dark) } ?? .secondary
        let showReset = dockOnRight || visible
        let motion: Animation? = reduceMotion || dockOnRight ? nil
            : .easeOut(duration: 0.30).delay(0.045 + Double(index) * 0.035)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(QuotaText.windowTitle(window)).font(.system(size: 12, weight: .medium))
                Spacer()
                if selected && quota.items.count > 1 {
                    ZStack {
                        Circle().stroke(color.opacity(0.3), lineWidth: 1.5)
                        Circle().trim(from: 0, to: (window.remainingPercent ?? 0) / 100)
                            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 10, height: 10)
                }
                Text(value).font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected || (window.remainingPercent ?? 100) <= 30 ? color : .primary)
                    .rolling(value)
            }
            HStack(spacing: 5) {
                Image(systemName: "clock").font(.system(size: 10))
                    .rotationEffect(.degrees(showReset ? 0 : -90))
                Text(reset).font(.system(size: 11)).rolling(reset)
            }
            .foregroundStyle(expired ? Color.orange : .secondary)
            .opacity(showReset ? 1 : 0)
            .offset(y: showReset ? 0 : 4)
            .animation(motion, value: showReset)
            if let advice, let line = QuotaText.advisorLine(advice) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: advice.unusedRisk ? "hourglass"
                          : (advice.pace == .tight ? "exclamationmark.triangle" : "speedometer"))
                        .font(.system(size: 9, weight: .semibold))
                    Text(line).font(.system(size: 10.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(advice.unusedRisk || advice.pace == .tight ? Color.orange : .secondary)
            }
        }
    }
}
#endif
