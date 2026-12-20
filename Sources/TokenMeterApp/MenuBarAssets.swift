#if os(macOS)
import AppKit

/// 菜单栏图标资源（NSStatusItem 使用）
enum MenuBarAssets {
    /// 单色模板图标（Assets/menubar_icon@2x.png），缺失时回退 SF Symbol
    static let barIcon: NSImage? = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("menubar_icon@2x.png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: 20, height: 20)
        img.isTemplate = true
        return img
    }()
}

/// 帧号连续，每个位置只保留当前来源的一张位图。相同尺寸、帧数或首帧都不足以判断命中。
@MainActor
struct FlameFrameCache {
    private var entries: [(source: NSImage, bitmap: CGImage)?] = []

    mutating func image(at frame: Int, from frames: [NSImage]) -> CGImage? {
        // 档位切换可能先于下一次时钟通知。按新序列取模，并立即释放多余的旧帧。
        if entries.count != frames.count {
            entries = Array(repeating: nil, count: frames.count)
        }
        guard !frames.isEmpty else { return nil }
        let index = frame % frames.count
        let source = frames[index]
        if let hit = entries[index], hit.source === source { return hit.bitmap }
        var rect = CGRect(origin: .zero, size: source.size)
        let bitmap = source.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        entries[index] = bitmap.map { (source, $0) }
        return bitmap
    }

    mutating func reset() {
        entries.removeAll()
    }
}
#endif
