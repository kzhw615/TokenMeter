#if os(macOS)
import XCTest
@testable import TokenMeterApp

/// 悬浮坞工具排序的纯逻辑：自定义顺序合并、右键上下移（跳过隐藏项）、设置页拖动排序。
final class DockSourceOrderTests: XCTestCase {
    private let installed = ["Codex", "DSH", "WorkBuddy", "OpenCode", "OpenMausBot", "Oh My Pi", "CodeBuddy", "Antigravity"]

    // MARK: 合并顺序

    func testOrderedDefaultsWhenNoCustomOrder() {
        XCTAssertEqual(DockSourceOrder.ordered(installed: installed, saved: []), installed)
        XCTAssertEqual(DockSourceOrder.ordered(installed: [], saved: []), [])
    }

    func testOrderedPrefersSavedThenAppendsNewSources() {
        // 用户只把 CodeBuddy / DSH 拖到前面；其余按默认顺序补在后面
        let got = DockSourceOrder.ordered(installed: installed, saved: ["CodeBuddy", "DSH"])
        XCTAssertEqual(got, ["CodeBuddy", "DSH", "Codex", "WorkBuddy", "OpenCode", "OpenMausBot", "Oh My Pi", "Antigravity"])
        XCTAssertEqual(Set(got), Set(installed), "不能丢也不能多出工具")
    }

    func testOrderedIgnoresStaleUnknownAndDuplicates() {
        // 已卸载/改名的旧名字忽略；重复项只留第一次；新装的源（Oh My Pi）补在末尾
        let got = DockSourceOrder.ordered(installed: ["Codex", "DSH", "Oh My Pi"],
                                          saved: ["已卸载的工具", "DSH", "Codex", "DSH", "Ghost"])
        XCTAssertEqual(got, ["DSH", "Codex", "Oh My Pi"])
    }

    func testOrderedFullCustomOrderIsExact() {
        let reversed = Array(installed.reversed())
        XCTAssertEqual(DockSourceOrder.ordered(installed: installed, saved: reversed), reversed)
    }

    // MARK: 右键上移 / 下移（可见项之间，跳过隐藏）

    func testMoveBySwapsWithAdjacentVisibleSource() {
        let down = DockSourceOrder.moving(installed, name: "DSH", by: 1, isHidden: { _ in false })
        XCTAssertEqual(down, ["Codex", "WorkBuddy", "DSH", "OpenCode", "OpenMausBot", "Oh My Pi", "CodeBuddy", "Antigravity"])
        let up = DockSourceOrder.moving(installed, name: "DSH", by: -1, isHidden: { _ in false })
        XCTAssertEqual(up, ["DSH", "Codex", "WorkBuddy", "OpenCode", "OpenMausBot", "Oh My Pi", "CodeBuddy", "Antigravity"])
    }

    func testMoveBySkipsHiddenNeighbours() {
        // WorkBuddy / OpenCode / CodeBuddy 被隐藏：
        // 可见序列是 Codex, DSH, OpenMausBot, Oh My Pi, Antigravity
        // DSH 下移跨过隐藏的两个源，与下一个可见的 OpenMausBot 交换槽位
        let hidden: Set<String> = ["WorkBuddy", "OpenCode", "CodeBuddy"]
        let moved = DockSourceOrder.moving(installed, name: "DSH", by: 1, isHidden: { hidden.contains($0) })
        XCTAssertEqual(moved, ["Codex", "OpenMausBot", "WorkBuddy", "OpenCode", "DSH", "Oh My Pi", "CodeBuddy", "Antigravity"],
                       "DSH 跨过两个隐藏项，与下一个可见的 OpenMausBot 交换槽位")
        // 隐藏项的相对顺序与全部名字都不丢
        XCTAssertEqual(Set(moved ?? []), Set(installed))
        // 上移同理：Antigravity 上移跨过隐藏的 CodeBuddy，与上一个可见的 Oh My Pi 交换槽位
        let up = DockSourceOrder.moving(installed, name: "Antigravity", by: -1, isHidden: { hidden.contains($0) })
        XCTAssertEqual(up, ["Codex", "DSH", "WorkBuddy", "OpenCode", "OpenMausBot", "Antigravity", "CodeBuddy", "Oh My Pi"])
    }

    func testMoveByAtBoundaryOrInvalidReturnsNil() {
        XCTAssertNil(DockSourceOrder.moving(installed, name: "Codex", by: -1, isHidden: { _ in false }), "已在最上")
        XCTAssertNil(DockSourceOrder.moving(installed, name: "Antigravity", by: 1, isHidden: { _ in false }), "已在最下")
        // 后面只剩隐藏项 → 无法下移（不产生「点了没反应」的重排）
        XCTAssertNil(DockSourceOrder.moving(["Codex", "DSH", "HiddenTail"], name: "DSH", by: 1,
                                            isHidden: { $0 == "HiddenTail" }))
        XCTAssertNil(DockSourceOrder.moving(installed, name: "不存在", by: 1, isHidden: { _ in false }))
        XCTAssertNil(DockSourceOrder.moving(installed, name: "DSH", by: 0, isHidden: { _ in false }))
    }

    // MARK: 设置页拖动

    func testDragDownLandsAfterTarget() {
        // 向下拖 A 经过 C：落在 C 之后（A 占 C 原来的槽位）
        XCTAssertEqual(DockSourceOrder.moving(["A", "B", "C", "D"], name: "A", to: "C"),
                       ["B", "C", "A", "D"])
        // 相邻向下 = 交换
        XCTAssertEqual(DockSourceOrder.moving(["A", "B", "C", "D"], name: "A", to: "B"),
                       ["B", "A", "C", "D"])
    }

    func testDragUpLandsBeforeTarget() {
        XCTAssertEqual(DockSourceOrder.moving(["A", "B", "C", "D"], name: "D", to: "B"),
                       ["A", "D", "B", "C"])
        XCTAssertEqual(DockSourceOrder.moving(["A", "B", "C", "D"], name: "D", to: "C"),
                       ["A", "B", "D", "C"])
    }

    func testDragCanMoveToBottomAndTop() {
        // 向下拖到最后一个上 → 置底（之前「插到 target 之前」的语义做不到这点）
        XCTAssertEqual(DockSourceOrder.moving(["A", "B", "C", "D"], name: "A", to: "D"),
                       ["B", "C", "D", "A"])
        // 向上拖到第一个上 → 置顶
        XCTAssertEqual(DockSourceOrder.moving(["A", "B", "C", "D"], name: "D", to: "A"),
                       ["D", "A", "B", "C"])
    }

    func testDragNoOpOrUnknownReturnsNil() {
        XCTAssertNil(DockSourceOrder.moving(["A", "B", "C"], name: "B", to: "B"), "拖到自己身上不变")
        XCTAssertNil(DockSourceOrder.moving(["A", "B", "C"], name: "A", to: "不存在"))
        XCTAssertNil(DockSourceOrder.moving(["A", "B", "C"], name: "不存在", to: "A"))
        XCTAssertNil(DockSourceOrder.moving([], name: "A", to: "B"))
    }

    /// 连续拖动（模拟拖过多个目标）始终是同一个集合的排列
    func testRepeatedDragPreservesAllSources() {
        var order = installed
        for target in ["Antigravity", "Oh My Pi", "Codex", "WorkBuddy", "Antigravity"] {
            order = DockSourceOrder.moving(order, name: "CodeBuddy", to: target) ?? order
            XCTAssertEqual(Set(order), Set(installed))
            XCTAssertEqual(order.count, installed.count)
        }
        // 最后一次把 CodeBuddy 拖到 Antigravity 上 → 落在最后；Codex 仍在最前
        XCTAssertEqual(order.last, "CodeBuddy")
        XCTAssertEqual(order.first, "Codex")
    }
}
#endif
