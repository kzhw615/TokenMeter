#if os(macOS)
import AppKit
import XCTest
@testable import TokenMeterApp

final class FlameFrameCacheTests: XCTestCase {
    private func frame(red: CGFloat) throws -> NSImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0, blue: 1 - red, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 19, height: 19))
    }

    private func isRed(_ image: CGImage) throws -> Bool {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(pixel[3], 200)
        XCTAssertGreaterThan(max(pixel[0], pixel[2]), 200)
        return pixel[0] > pixel[2]
    }

    private func isRed(_ layer: CALayer) throws -> Bool {
        let contents = try XCTUnwrap(layer.contents as AnyObject?)
        let image = try XCTUnwrap(CFGetTypeID(contents) == CGImage.typeID ? contents : nil, "图层内容应为 CGImage")
        return try isRed(image as! CGImage)
    }

    @MainActor
    func testSameSizeFramesSwitchBothWaysWithoutReusingThePreviousTier() async throws {
        let red = try frame(red: 1), blue = try frame(red: 0)
        var cache = FlameFrameCache()
        let original = try XCTUnwrap(cache.image(at: 0, from: [red]))
        XCTAssertTrue(try isRed(original))
        XCTAssertTrue(cache.image(at: 0, from: [red]) === original)
        let high = try XCTUnwrap(cache.image(at: 0, from: [blue]))
        XCTAssertFalse(try isRed(high))
        XCTAssertTrue(cache.image(at: 0, from: [blue]) === high)
        XCTAssertTrue(try isRed(XCTUnwrap(cache.image(at: 0, from: [red]))))
        cache.reset()
        XCTAssertTrue(try isRed(XCTUnwrap(cache.image(at: 0, from: [red]))))
    }

    @MainActor
    func testRepeatedTierChangesKeepOnlyOneSequenceOfSources() async throws {
        struct Source { weak var image: NSImage? }
        var seen: [Source] = []
        var cache = FlameFrameCache()
        for turn in 0..<20 {
            let red = turn.isMultiple(of: 2)
            let count = red ? 33 : 45
            try autoreleasepool {
                let frames = try (0..<count).map { _ in try frame(red: red ? 1 : 0) }
                seen.append(contentsOf: frames.map { Source(image: $0) })
                for index in frames.indices {
                    let bitmap = try XCTUnwrap(cache.image(at: index, from: frames))
                    XCTAssertEqual(try isRed(bitmap), red)
                }
            }
            XCTAssertEqual(seen.filter { $0.image != nil }.count, count)
        }
        cache.reset()
        XCTAssertTrue(seen.allSatisfy { $0.image == nil })
    }

    @MainActor
    func testDockRepaintsAtSameTickWhenSequenceChanges() async throws {
        let coordinator = FrameSequenceView.Coordinator()
        let ticker = FlameTicker()
        let view = NSView(frame: .zero)
        let layer = CALayer()
        coordinator.flameLayer = layer
        let red = try frame(red: 1), blue = try frame(red: 0)
        coordinator.observe(view, frames: [red, red], ticker: ticker)
        XCTAssertTrue(try isRed(layer))
        coordinator.observe(view, frames: [blue, blue], ticker: ticker)
        XCTAssertFalse(try isRed(layer), "同帧号、同帧数也应该立即切换素材")
        coordinator.observe(view, frames: [red, red, red], ticker: ticker)
        XCTAssertTrue(try isRed(layer), "只切换档位时也要更新第 0 帧")
        coordinator.observe(view, frames: [], ticker: ticker)
        XCTAssertNil(layer.contents)
    }

    @MainActor
    func testDockClearsMissingBitmapAndRetriesAtSameTick() async throws {
        let coordinator = FrameSequenceView.Coordinator()
        let ticker = FlameTicker()
        let view = NSView(frame: .zero)
        let layer = CALayer()
        coordinator.flameLayer = layer
        let red = try frame(red: 1), blue = try frame(red: 0)
        let pending = NSImage(size: red.size)
        coordinator.observe(view, frames: [red], ticker: ticker)
        XCTAssertTrue(try isRed(layer))
        coordinator.observe(view, frames: [pending], ticker: ticker)
        XCTAssertNil(layer.contents, "缺图时不应残留上一档")
        pending.addRepresentations(blue.representations)
        coordinator.observe(view, frames: [pending], ticker: ticker)
        XCTAssertFalse(try isRed(layer), "素材恢复后无需等时钟推进")
    }

    @MainActor
    func testDockUsesCurrentIndexWhenSequencesShareTheFirstFrame() async throws {
        let coordinator = FrameSequenceView.Coordinator()
        let ticker = FlameTicker()
        let view = NSView(frame: .zero)
        let layer = CALayer()
        coordinator.flameLayer = layer
        let red = try frame(red: 1), blue = try frame(red: 0)
        ticker.advance(elapsed: 0.5, period: 1, count: 2)
        XCTAssertEqual(ticker.frame, 1)
        coordinator.observe(view, frames: [red, red], ticker: ticker)
        XCTAssertTrue(try isRed(layer))
        coordinator.observe(view, frames: [red, blue], ticker: ticker)
        XCTAssertFalse(try isRed(layer))
        coordinator.observe(view, frames: [red], ticker: ticker)
        XCTAssertTrue(try isRed(layer))
        coordinator.observe(view, frames: [], ticker: ticker)
        XCTAssertNil(layer.contents)
        coordinator.observe(view, frames: [red, blue], ticker: ticker)
        XCTAssertFalse(try isRed(layer))
    }

    @MainActor
    func testDockRestoresFrameOnReplacementLayerWithoutAnotherTick() async throws {
        let coordinator = FrameSequenceView.Coordinator()
        let ticker = FlameTicker()
        let view = NSView(frame: .zero)
        let red = try frame(red: 1), blue = try frame(red: 0)
        coordinator.flameLayer = CALayer()
        coordinator.observe(view, frames: [red], ticker: ticker)

        let replacement = CALayer()
        replacement.contents = try XCTUnwrap(blue.cgImage(forProposedRect: nil, context: nil, hints: nil))
        coordinator.flameLayer = replacement
        coordinator.observe(view, frames: [red], ticker: ticker)
        XCTAssertTrue(try isRed(replacement), "换层后应立即覆盖旧图")
    }

    @MainActor
    func testDockFollowsOnlyTheCurrentTicker() async throws {
        let coordinator = FrameSequenceView.Coordinator()
        let old = FlameTicker(), current = FlameTicker()
        let view = NSView(frame: .zero)
        let layer = CALayer()
        coordinator.flameLayer = layer
        let red = try frame(red: 1), blue = try frame(red: 0)
        coordinator.observe(view, frames: [red, blue], ticker: old)
        coordinator.observe(view, frames: [blue, red], ticker: current)
        XCTAssertFalse(try isRed(layer))
        old.advance(elapsed: 0.5, period: 1, count: 2)
        XCTAssertFalse(try isRed(layer), "旧时钟不应再改动当前火焰")
        current.advance(elapsed: 0.5, period: 1, count: 2)
        XCTAssertTrue(try isRed(layer))
    }

    @MainActor
    func testMenuCacheReleasesUnusedFramesWhenTierShrinks() async throws {
        var cache = FlameFrameCache()
        weak var tail: NSImage?
        try autoreleasepool {
            let blast = try (0..<45).map { _ in try frame(red: 1) }
            tail = blast.last
            for index in blast.indices {
                _ = try XCTUnwrap(cache.image(at: index, from: blast))
            }
        }
        XCTAssertNotNil(tail)
        let inferno = try (0..<33).map { _ in try frame(red: 0) }
        let first = try XCTUnwrap(cache.image(at: 44, from: inferno))
        XCTAssertTrue(first === cache.image(at: 11, from: inferno))
        XCTAssertNil(tail, "45 帧切到 33 帧后，不应继续持有超出新序列的帧")
    }
}
#endif
