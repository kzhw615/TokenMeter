#if os(macOS)
import AppKit
import XCTest
@testable import TokenMeterApp

final class FlamePlaybackTests: XCTestCase {
    private let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Assets")

    @MainActor
    func testRateUsesAllFiveTiersWhileBurning() async {
        let model = AppModel(startServices: false)
        XCTAssertEqual(model.flameTier, .calm)
        model.burningSources = ["Codex"]
        defer { model.burningSources = [] }
        let cases: [(Int64?, AppModel.FlameTier, Double)] = [
            (nil, .warm, 30), (0, .warm, 30), (1, .calm, 30), (3_999, .calm, 30),
            (4_000, .warm, 30), (14_999, .warm, 30), (15_000, .hot, 60),
            (29_999, .hot, 60), (30_000, .inferno, 60), (49_999, .inferno, 60),
            (50_000, .blast, 30), (1, .calm, 30)
        ]
        for (rate, tier, fps) in cases {
            model.burnRate = rate
            XCTAssertEqual(model.flameTier, tier, "rate \(String(describing: rate))")
            XCTAssertEqual(model.flameTier.layout.preferredFPS, fps)
        }
    }

    @MainActor
    func testClockCrossesSeamAndChangesCadenceWithoutReset() async {
        let ticker = FlameTicker()
        let layout = AppModel.FlameTier.inferno.layout
        let period = layout.period, count = layout.count
        XCTAssertEqual(Double(count) / period, 60)
        ticker.advance(elapsed: period - 1.0 / 30, period: period, count: count)
        XCTAssertEqual(ticker.frame, count - 2)
        ticker.advance(elapsed: 1.0 / 60, period: period, count: count)
        XCTAssertEqual(ticker.frame, count - 1)
        ticker.advance(elapsed: 1.0 / 60, period: period, count: count)
        XCTAssertEqual(ticker.frame, 0)
        ticker.advance(elapsed: 1.0 / 60, period: period, count: count)
        ticker.advance(elapsed: 1.0 / 30, period: period, count: count)
        XCTAssertEqual(ticker.frame, 3)
    }

    @MainActor
    func testManualClockReusesElapsedTimeAcrossDifferentPeriods() async {
        let ticker = FlameTicker()
        let fast = AppModel.FlameTier.inferno.layout
        let blast = AppModel.FlameTier.blast.layout
        ticker.advance(elapsed: 359.0 / 60, layout: fast)
        XCTAssertEqual(ticker.frame, 359)
        ticker.advance(elapsed: 0, layout: blast)
        XCTAssertEqual(ticker.frame, 2)
        ticker.advance(elapsed: 0, layout: fast)
        XCTAssertEqual(ticker.frame, 359)
        ticker.advance(elapsed: 1.48, layout: blast)
        XCTAssertEqual(ticker.frame, 2)
        ticker.advance(elapsed: 0, layout: AppModel.FlameTier.calm.layout)
        XCTAssertEqual(ticker.frame, 88)
    }

    @MainActor
    func testSheetsLoadAtNativeResolution() async throws {
        let sizes = ["calm": 52, "warm": 52, "hot": 52, "inferno": 32,
                     "inferno_big": 52, "blast": 38, "blast_big": 38]
        for (name, side) in sizes {
            let tier = try XCTUnwrap(AppModel.FlameTier(rawValue: String(name.prefix { $0 != "_" })))
            let sheet = try XCTUnwrap(FlameSheet(tier, big: name.hasSuffix("_big"), in: assets))
            let frames = sheet.frames
            XCTAssertEqual(frames.count, tier == .blast ? 45 : 360, name)
            for frame in frames {
                let cg = try XCTUnwrap(frame.cgImage(forProposedRect: nil, context: nil, hints: nil))
                XCTAssertEqual(cg.width, side, name)
                XCTAssertEqual(cg.height, side, name)
                XCTAssertFalse(frame.isTemplate)
            }
        }
        XCTAssertNil(FlameSheet(.calm, in: nil))
        XCTAssertNil(FlameSheet(.calm, big: true, in: assets))
        // A single image packaged in place of a sheet must not create partial frames.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(at: assets.appendingPathComponent("menubar_flame@2x.png"),
                                         to: dir.appendingPathComponent("menubar_flame_calm@2x.png"))
        XCTAssertNil(FlameSheet(.calm, in: dir))
    }

    @MainActor
    func testSwitchingClocksOrRemovingViewStopsPreviousPlayback() async throws {
        let manual = FlameTicker(), automatic = FlameTicker(automatic: true)
        let sheet = try XCTUnwrap(FlameSheet(.warm, in: assets))
        let coordinator = FrameSequenceView.Coordinator()
        let layer = CALayer(), view = NSView(frame: .zero)
        let parent = CALayer()
        parent.addSublayer(layer)
        defer { parent.sublayers = nil }
        coordinator.flameLayer = layer
        coordinator.display(view, sheet: sheet, ticker: automatic)
        XCTAssertTrue(layer.contents as AnyObject? === sheet.image)
        layer.removeAllAnimations()
        coordinator.display(view, sheet: sheet, ticker: manual)
        XCTAssertNil(layer.animation(forKey: FlameSheet.animationKey))
        XCTAssertEqual(layer.contentsRect, CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertNotNil(layer.contents)
        XCTAssertFalse(layer.contents as AnyObject? === sheet.image)
        coordinator.display(view, sheet: sheet, ticker: automatic)
        manual.advance(elapsed: 1, layout: sheet.layout)
        XCTAssertTrue(layer.contents as AnyObject? === sheet.image)
        XCTAssertNotNil(layer.animation(forKey: FlameSheet.animationKey))
        coordinator.stop()
        XCTAssertNil(layer.contents)
        XCTAssertNil(layer.animation(forKey: FlameSheet.animationKey))
    }

    @MainActor
    func testSystemPlaybackFollowsRowsInBothCoordinateSystems() async throws {
        let start = CACurrentMediaTime() - 3
        let sheet = try XCTUnwrap(FlameSheet(.blast, big: true, in: assets))
        let small = try XCTUnwrap(FlameSheet(.blast, in: assets))
        let fierce = try XCTUnwrap(FlameSheet(.inferno, big: true, in: assets))
        let calm = try XCTUnwrap(FlameSheet(.calm, in: assets))
        for flipped in [false, true] {
            let parent = CALayer(), layer = CALayer()
            parent.isGeometryFlipped = flipped
            parent.addSublayer(layer)
            for current in [fierce, sheet, fierce, small, calm, sheet] {
                let blast = current === sheet || current === small
                let columns = blast ? 9 : 20, rows = blast ? 5 : 18
                current.play(on: layer, since: start)
                XCTAssertTrue(layer.contents as AnyObject? === current.image)
                let animation = try XCTUnwrap(layer.animation(forKey: FlameSheet.animationKey) as? CAKeyframeAnimation)
                let cells = try XCTUnwrap(animation.values as? [NSValue])
                XCTAssertEqual(animation.calculationMode, .discrete)
                XCTAssertEqual(animation.beginTime, start, accuracy: 0.001)
                XCTAssertEqual(animation.duration, blast ? 1.48 : 6)
                XCTAssertEqual(cells.count, blast ? 45 : current === calm ? 180 : 360)
                for (i, value) in cells.enumerated() {
                    let rect = value.rectValue
                    let fraction: CGFloat = blast ? 38.0 / 40 : 1
                    XCTAssertEqual(rect.width, fraction / CGFloat(columns), accuracy: 0.00001)
                    XCTAssertEqual(rect.height, fraction / CGFloat(rows), accuracy: 0.00001)
                    if blast {
                        XCTAssertEqual((rect.minX * 360).rounded().truncatingRemainder(dividingBy: 40), 1)
                        XCTAssertEqual((rect.minY * 200).rounded().truncatingRemainder(dividingBy: 40), 1)
                    }
                    let y = Int((rect.minY * CGFloat(rows)).rounded())
                    let row = flipped ? y : rows - 1 - y
                    let col = Int((rect.minX * CGFloat(columns)).rounded())
                    XCTAssertEqual(row * columns + col, i * (current === calm ? 2 : 1))
                }
            }
            FlameSheet.clear(layer)
            XCTAssertNil(layer.contents)
            XCTAssertNil(layer.animation(forKey: FlameSheet.animationKey))
        }
    }
}
#endif
