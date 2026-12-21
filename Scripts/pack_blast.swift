// 复用 0.22.11 的 AppKit 裁剪与缩放方式，在导出时完成，避免运行时重新处理 90 张图。
import AppKit

let columns = 9, rows = 5
let frame = 38, border = 1
let cell = frame + border * 2
let width = columns * cell, height = rows * cell

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    guard let input = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
          input.width % columns == 0, input.height % rows == 0, input.width / columns == input.height / rows,
          let mask = CGContext(data: nil, width: input.width, height: input.height, bitsPerComponent: 8,
                               bytesPerRow: input.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let rgba = mask.data?.assumingMemoryBound(to: UInt8.self) else { fatalError("Invalid blast sheet: \(path)") }
    let side = input.width / columns
    mask.draw(input, in: CGRect(x: 0, y: 0, width: input.width, height: input.height))
    var bounds = CGRect.null
    for y in 0..<input.height {
        for x in 0..<input.width where rgba[y * mask.bytesPerRow + 4 * x + 3] > 16 {
            bounds = bounds.union(CGRect(x: x % side, y: y % side, width: 1, height: 1))
        }
    }
    guard !bounds.isNull else { fatalError("Empty blast sheet: \(path)") }
    let d = max(bounds.width, bounds.height)
    let crop = CGRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d).integral

    guard let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width,
                                         pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: width * 4, bitsPerPixel: 32),
          let data = output.bitmapData else { fatalError("Cannot create bitmap") }
    output.size = NSSize(width: width / 2, height: height / 2)
    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: output) else { fatalError("Cannot create context") }
    NSGraphicsContext.current = context
    for row in 0..<rows {
        for col in 0..<columns {
            let rect = crop.offsetBy(dx: CGFloat(col * side), dy: CGFloat(row * side))
            guard let tile = input.cropping(to: rect) else { fatalError("Cannot crop blast frame") }
            let x = CGFloat(col * cell + border) / 2
            let y = CGFloat((rows - row - 1) * cell + border) / 2
            let target = NSRect(x: x, y: y, width: CGFloat(frame) / 2, height: CGFloat(frame) / 2)
            NSImage(cgImage: tile, size: target.size).draw(in: target)
        }
    }
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    // 原版火焰可触及画面边缘。重复最外一圈像素，放大时双线性采样不会混入相邻帧。
    for y in 0..<height {
        let dy = y % cell == 0 ? 1 : y % cell == cell - 1 ? -1 : 0
        for x in 0..<width {
            let dx = x % cell == 0 ? 1 : x % cell == cell - 1 ? -1 : 0
            if dx == 0 && dy == 0 { continue }
            let pixel = data.advanced(by: (y * width + x) * 4)
            pixel.update(from: pixel.advanced(by: (dy * width + dx) * 4), count: 4)
        }
    }
    guard let png = output.representation(using: .png, properties: [:]) else { fatalError("Cannot encode sheet") }
    try png.write(to: url, options: .atomic)
}
