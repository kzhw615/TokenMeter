#if os(macOS)
import SwiftUI

/// 记忆/恢复面板滚动位置：直接观察 NSScrollView 的 contentView bounds。
/// 之前用 PreferenceKey 试过，在这个层级拿不到（onPreferenceChange 不触发），
/// 改成 AppKit 观察更直接也更准。
struct ScrollOffsetSaver: NSViewRepresentable {
    // 额度卡改为单行后，旧布局的绝对偏移可能跳过整段用量。新布局单独记忆，回退仍可用旧值。
    private static let offsetKey = "panelScrollY.compactQuota"
    static var savedOffset: CGFloat { CGFloat(UserDefaults.standard.double(forKey: offsetKey)) }

    /// 内容高度变化时用于判断「可滚动范围」
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            guard let view, let sv = view.enclosingScrollView else { return }
            context.coordinator.attach(sv)
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let sv = nsView.enclosingScrollView { context.coordinator.attach(sv) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        private weak var scrollView: NSScrollView?
        private var observer: NSObjectProtocol?
        private var lastSaved: CGFloat = -1

        func attach(_ sv: NSScrollView) {
            guard scrollView !== sv else { return }
            scrollView = sv
            sv.contentView.postsBoundsChangedNotifications = true
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: sv.contentView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.persist() }
            }
        }

        private func persist() {
            guard let sv = scrollView else { return }
            let y = sv.contentView.bounds.origin.y
            guard abs(y - lastSaved) > 4 else { return }
            lastSaved = y
            UserDefaults.standard.set(Double(y), forKey: ScrollOffsetSaver.offsetKey)
        }
    }
}

struct SlidingTabs<Option: Hashable>: View {
    let options: [(option: Option, label: String)]
    @Binding var selection: Option
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let opt = options[i]
                let selected = selection == opt.option
                Button {
                    guard !selected else { return }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.86)) {
                        selection = opt.option
                    }
                } label: {
                    Text(opt.label)
                        .font(.callout)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color.primary.opacity(0.16))
                                    .matchedGeometryEffect(id: "thumb", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
    }
}

/// 数字滚动：内容过渡 + 仅该文本参与的动画（避免整页重绘动画导致的抖动）
struct RollingNumber: ViewModifier {
    let value: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: value)
    }
}

extension View {
    func rolling(_ value: String) -> some View { modifier(RollingNumber(value: value)) }
}
#endif
