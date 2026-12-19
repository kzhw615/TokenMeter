#if os(macOS)
import AppKit
import CoreGraphics

/// 把坞内各工具图标统一成同一视觉尺寸。
///
/// 原始图标的透明边距差别很大，直接 `scaledToFit` 到 26pt 会一大一小：
/// - WorkBuddy 取系统 App 图标（NSWorkspace），内容只占 216/256 ≈ 84%
/// - Antigravity 内容占 81%，Codex / OpenCode 等占 97%
/// - CodeBuddy 官方 icon.png 是满幅 100%
/// - DSH / Oh My Pi 等白底透明 logo 只有 ~78–91%
///
/// 这里按 alpha 裁出可见内容，再把最长边缩放到画布的固定占比（默认 58/64）并居中，
/// 使坞里每个图标的可见宽度/高度一致（方形图标等大，透明 logo 等宽）。
enum HarnessIconNormalizer {
    /// 可见内容的判定阈值（alpha 0–255）：滤掉几乎不可见的抗锯齿/阴影边。
    static let alphaThreshold: UInt8 = 32

    /// - Parameters:
    ///   - canvas: 输出画布边长（像素）
    ///   - content: 可见内容最长边占画布的比例（0…1）
    static func normalize(_ image: NSImage, canvas: Int = 64, content: CGFloat = 58.0 / 64.0) -> NSImage? {
        guard canvas > 0, content > 0, let source = sourceCGImage(image) else { return nil }
        let w = source.width, h = source.height
        guard w > 0, h > 0 else { return nil }

        // ① 先把原图按原生像素画进 RGBA 位图，量出可见内容的包围盒。
        //    直接在位图里读 alpha，避免 NSBitmapImageRep.colorAt 逐像素取色的开销。
        var probe = [UInt8](repeating: 0, count: w * h * 4)
        let drew = probe.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }

        var minX = w, maxX = -1, minRow = h, maxRow = -1
        probe.withUnsafeBufferPointer { p in
            for row in 0..<h {
                let base = row * w * 4
                for col in 0..<w where p[base + col * 4 + 3] > alphaThreshold {
                    if col < minX { minX = col }
                    if col > maxX { maxX = col }
                    if row < minRow { minRow = row }
                    if row > maxRow { maxRow = row }
                }
            }
        }
        guard maxX >= minX, maxRow >= minRow else { return nil }
        let bw = maxX - minX + 1, bh = maxRow - minRow + 1

        // ② 裁出可见内容（CGImage.cropping 的像素原点在左上，行号即 y）。
        guard let crop = source.cropping(to: CGRect(x: minX, y: minRow, width: bw, height: bh)) else { return nil }

        // ③ 最长边 → 画布的 content 占比，等比缩放后居中。
        let side = CGFloat(canvas)
        let scale = side * content / CGFloat(max(bw, bh))
        let dw = CGFloat(bw) * scale, dh = CGFloat(bh) * scale
        var out = [UInt8](repeating: 0, count: canvas * canvas * 4)
        let rendered = out.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: canvas, height: canvas, bitsPerComponent: 8,
                                      bytesPerRow: canvas * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.draw(crop, in: CGRect(x: (side - dw) / 2, y: (side - dh) / 2, width: dw, height: dh))
            return ctx.makeImage()
        }
        guard let rendered else { return nil }
        return NSImage(cgImage: rendered, size: NSSize(width: canvas, height: canvas))
    }

    /// 取最合适分辨率的位图：优先 ≥256px 里最小的（系统 App 图标有多档，
    /// 取最小够用的 256，避开 1x 的 32px 小图也避开 2048 的超大图）；否则取最大的一张。
    static func sourceCGImage(_ image: NSImage) -> CGImage? {
        let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }.compactMap { $0.cgImage }
        if let pick = reps.filter({ $0.width >= 256 }).min(by: { $0.width < $1.width }) { return pick }
        if let best = reps.max(by: { $0.width * $0.height < $1.width * $1.height }) { return best }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
#endif
