#if os(macOS)
import AppKit
import ImageIO
import QuartzCore

/// 图集按行排列。每档独立指定周期和取帧步长，避免根据取整后的帧率反推帧数。
struct FlameLayout {
    let columns: Int
    let rows: Int
    let period: TimeInterval
    let step: Int
    let border: Int

    var count: Int { columns * rows }
    var preferredFPS: Double { (Double(count / step) / period).rounded() }
}

/// 图集已按整段动画的可见范围裁齐，播放时只切换取图区域。
@MainActor
final class FlameSheet {
    static let animationKey = "TokenMeter.flame"

    let image: CGImage
    let layout: FlameLayout

    init?(_ tier: AppModel.FlameTier, big: Bool = false, in resources: URL? = Bundle.main.resourceURL) {
        let layout = tier.layout
        let suffix = tier.rawValue + (big ? "_big" : "")
        guard let url = resources?.appendingPathComponent("menubar_flame_\(suffix)@2x.png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              sheet.width.isMultiple(of: layout.columns), sheet.height.isMultiple(of: layout.rows),
              sheet.width / layout.columns == sheet.height / layout.rows,
              sheet.width / layout.columns > 2 * layout.border else { return nil }
        self.image = sheet
        self.layout = layout
    }

    // PNG 从左上角起排。菜单栏和坞的父图层坐标方向不同，取错方向会在换行时倒跳。
    private func pixelRect(_ i: Int, flipped: Bool) -> CGRect {
        let side = image.width / layout.columns
        let row = i / layout.columns, col = i % layout.columns
        let y = flipped ? row : layout.rows - 1 - row
        let rect = CGRect(x: col * side, y: y * side, width: side, height: side)
        // 爆燃有一圈供缩放采样的边缘像素，实际显示区域和手动取帧均为原来的 38 × 38。
        return rect.insetBy(dx: CGFloat(layout.border), dy: CGFloat(layout.border))
    }

    private func cell(_ i: Int, flipped: Bool) -> CGRect {
        let rect = pixelRect(i, flipped: flipped)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return CGRect(x: rect.minX / width, y: rect.minY / height,
                      width: rect.width / width, height: rect.height / height)
    }

    func play(on layer: CALayer, since start: CFTimeInterval) {
        let flipped = layer.contentsAreFlipped()
        let first = cell(0, flipped: flipped)
        let begin = layer.convertTime(start, from: nil)
        if (layer.contents as AnyObject?) === image, layer.contentsRect == first,
           layer.animation(forKey: Self.animationKey)?.beginTime == begin { return }

        // 不在最后补首帧，最后一格与第一格之间也是一个正常的帧间隔。
        let animation = CAKeyframeAnimation(keyPath: "contentsRect")
        animation.values = stride(from: 0, to: layout.count, by: layout.step).map {
            NSValue(rect: cell($0, flipped: flipped))
        }
        animation.calculationMode = .discrete
        animation.duration = layout.period
        animation.repeatCount = .infinity
        animation.beginTime = begin
        let fps = Float(layout.preferredFPS)
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsGravity = .resize
        layer.contents = image
        layer.contentsRect = first
        layer.add(animation, forKey: Self.animationKey)
        CATransaction.commit()
    }

    static func clear(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: animationKey)
        layer.contents = nil
        layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        CATransaction.commit()
    }

    private func frame(_ index: Int) -> NSImage? {
        let rect = pixelRect(index, flipped: true)
        guard let part = image.cropping(to: rect) else { return nil }
        return NSImage(cgImage: part, size: NSSize(width: 19, height: 19))
    }

    lazy var poster = frame(0)
    /// 仅在手动时钟和旧版菜单栏诊断模式中需要单帧位图。
    lazy var frames = (0..<layout.count).compactMap { frame($0) }
}
#endif
