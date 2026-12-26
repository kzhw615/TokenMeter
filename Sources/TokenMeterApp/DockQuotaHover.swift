#if os(macOS)
import AppKit
import SwiftUI

/// 玻璃坞会裁掉所有越界内容，提示用不接收鼠标、不激活应用的子面板。
struct DockQuotaHoverArea: NSViewRepresentable {
    let quota: DockQuota
    let dark: Bool
    let reduceMotion: Bool
    let onReveal: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor(self) }

    func updateNSView(_ view: Anchor, context: Context) {
        view.update(self)
    }

    final class Anchor: NSView {
        private var info: DockQuotaHoverArea
        private var pending: Task<Void, Never>?
        private var tip: NSPanel?

        init(_ info: DockQuotaHoverArea) {
            self.info = info
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError() }

        // 只跟踪位置，点击、右键和拖拽仍然交给 SwiftUI 的工具行。
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseEntered(with event: NSEvent) {
            guard let dock = window as? DockPanel, NSEvent.pressedMouseButtons == 0 else { return }
            dock.quotaAnchor?.dismiss()
            dock.quotaAnchor = self
            pending = Task { @MainActor [weak self, weak dock] in
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard let self, let dock, self.window === dock, dock.quotaAnchor === self,
                      dock.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
                self.present(in: dock)
                self.info.onReveal()
            }
        }

        override func mouseExited(with event: NSEvent) { dismiss() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { dismiss() }
            super.viewWillMove(toWindow: newWindow)
        }

        func dismiss() {
            pending?.cancel()
            pending = nil
            if let dock = window as? DockPanel, dock.quotaAnchor === self { dock.quotaAnchor = nil }
            if let tip {
                tip.parent?.removeChildWindow(tip)
                tip.orderOut(nil)
                tip.contentView = nil
                self.tip = nil
            }
        }

        func update(_ next: DockQuotaHoverArea) {
            let changed = info.quota != next.quota || info.dark != next.dark || info.reduceMotion != next.reduceMotion
            info = next
            if changed, tip != nil, let dock = window as? DockPanel { present(in: dock) }
        }

        private func present(in dock: DockPanel) {
            guard let screen = dock.screen else { return }
            let right = dock.frame.midX > screen.visibleFrame.midX
            let card = DockQuotaTip(quota: info.quota, dark: info.dark, dockOnRight: right, reduceMotion: info.reduceMotion)
            let host: NSHostingView<DockQuotaTip>
            if let current = tip?.contentView as? NSHostingView<DockQuotaTip> {
                host = current
                host.rootView = card
            } else {
                host = NSHostingView(rootView: card)
            }
            let anchor = dock.convertToScreen(convert(bounds, to: nil))
            let frame = DockQuotaHoverArea.frame(size: host.fittingSize, dock: dock.frame,
                                                 centerY: anchor.midY, visible: screen.visibleFrame)
            if let tip {
                tip.setFrame(frame, display: true, animate: false)
                return
            }

            // 先定好宿主和面板的尺寸。挂到零尺寸面板会让 SwiftUI 把首次居中布局也做成入场动画。
            host.setFrameSize(frame.size)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            if right { panel.animationBehavior = .none }
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.level = dock.level
            panel.collectionBehavior = dock.collectionBehavior
            panel.contentView = host
            tip = panel
            dock.addChildWindow(panel, ordered: .above)
        }
    }

    /// AppKit 全局坐标，支持副屏负坐标和屏幕上下沿。
    static func frame(size: CGSize, dock: CGRect, centerY: CGFloat, visible: CGRect) -> CGRect {
        let x = dock.midX > visible.midX ? dock.minX - size.width : dock.maxX
        let y = centerY - size.height / 2
        return CGRect(x: max(visible.minX, min(x, visible.maxX - size.width)),
                      y: max(visible.minY, min(y.rounded(), visible.maxY - size.height)),
                      width: size.width, height: size.height)
    }
}
#endif
