#if os(macOS)
import XCTest
import AppKit
@testable import TokenMeterApp

/// 坞内图标统一尺寸：透明边距不同（WorkBuddy 84%、Antigravity 81%、CodeBuddy 100%…）
/// 经 HarnessIconNormalizer 后，可见内容最长边都应落在画布的同一占比（58/64）。
final class HarnessIconNormalizerTests: XCTestCase {
    /// 量出归一化后图标的可见内容包围盒（alpha > 32）
    private func alphaBBox(_ image: NSImage) -> (w: Int, h: Int, minX: Int, minY: Int, canvas: Int) {
        guard let cg = HarnessIconNormalizer.sourceCGImage(image) else {
            XCTFail("no cgImage"); return (0, 0, 0, 0, 0)
        }
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            for x in 0..<w where buf[(y * w + x) * 4 + 3] > 32 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return (maxX - minX + 1, maxY - minY + 1, minX, minY, w)
    }

    /// 合成图：200×200 画布上只有一块 50×40 的矩形 → 归一化后最长边 = 58、居中、等比
    func testNormalizeCropsAndCentersSyntheticIcon() throws {
        let side = 200
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemRed.setFill()
        NSRect(x: 110, y: 30, width: 50, height: 40).fill()
        NSGraphicsContext.restoreGraphicsState()
        let source = NSImage(size: NSSize(width: side, height: side))
        source.addRepresentation(rep)

        let out = try XCTUnwrap(HarnessIconNormalizer.normalize(source))
        XCTAssertEqual(out.size, NSSize(width: 64, height: 64))
        let box = alphaBBox(out)
        XCTAssertEqual(box.canvas, 64)
        XCTAssertEqual(Double(box.w), 58, accuracy: 1, "最长边 58/64")
        XCTAssertEqual(Double(box.h), 46.4, accuracy: 2, "保持 50:40 宽高比（插值边缘 ±1–2px）")
        XCTAssertEqual(Double(box.minX), 3, accuracy: 1, "水平居中")
        XCTAssertEqual(Double(box.minY), 9, accuracy: 2, "垂直居中")

        // 全透明图不产出假图标
        let empty = NSImage(size: NSSize(width: 64, height: 64))
        XCTAssertNil(HarnessIconNormalizer.normalize(empty))
    }

    /// 全部内置 PNG：归一化后最长边一致（58±1）；WorkBuddy / CodeBuddy 同为方图 → 相同像素高度
    func testAllBundledIconsNormalizeToSameContentSize() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("Sources/TokenMeterApp/Resources/harness")
        let names = ["antigravity", "claude", "codebuddy", "codex", "copilot", "deepseek", "droid",
                     "hermes", "kiro", "minimax", "ohmy_pi", "opencode", "openmausbot", "qoder",
                     "reasonix", "zcode"]
        var sizes: [String: Int] = [:]
        for name in names {
            let url = dir.appendingPathComponent("\(name).png")
            let img = try XCTUnwrap(NSImage(contentsOf: url), "缺少图标 \(name).png")
            let out = try XCTUnwrap(HarnessIconNormalizer.normalize(img), "归一化失败 \(name).png")
            let box = alphaBBox(out)
            XCTAssertEqual(box.canvas, 64)
            XCTAssertEqual(Double(max(box.w, box.h)), 58, accuracy: 1, "\(name) 最长边应统一为 58")
            sizes[name] = max(box.w, box.h)
        }
        XCTAssertEqual(sizes["codebuddy"], sizes["openmausbot"], "满幅图标归一化后应等大")
    }

    /// 系统 App 图标（WorkBuddy）原生只有 84% 内容，归一化后要和 CodeBuddy 一样大
    func testWorkBuddyAppIconMatchesCodeBuddy() throws {
        let app = "/Applications/WorkBuddy.app"
        guard FileManager.default.fileExists(atPath: app) else { throw XCTSkip("本机未安装 WorkBuddy.app") }
        let raw = NSWorkspace.shared.icon(forFile: app)
        let out = try XCTUnwrap(HarnessIconNormalizer.normalize(raw))
        let box = alphaBBox(out)
        XCTAssertEqual(Double(box.w), 58, accuracy: 1, "WorkBuddy 归一化后最长边 58")
        XCTAssertEqual(Double(box.w), Double(box.h), accuracy: 1, "App 图标为方图，归一度后应为正方形")
        XCTAssertGreaterThan(box.h, 54, "不再比 CodeBuddy 小一圈（原 84% 内容 → 约 49px）")
    }
}
#endif
