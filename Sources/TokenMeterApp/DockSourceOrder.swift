#if os(macOS)
import Foundation

/// 悬浮坞工具的显示顺序（纯函数，便于测试）。
///
/// 默认按扫描到的源顺序；用户拖过/上下移动过后，`dockSourceOrder` 记录完整顺序并存到
/// UserDefaults。新装工具不在已保存顺序里时补在末尾，卸载/改名的旧名字自动忽略。
enum DockSourceOrder {
    /// 已安装的源 + 保存过的自定义顺序 → 完整显示顺序。
    static func ordered(installed: [String], saved: [String]) -> [String] {
        guard !saved.isEmpty else { return installed }
        let installedSet = Set(installed)
        var out: [String] = []
        var seen = Set<String>()
        for name in saved where installedSet.contains(name) && seen.insert(name).inserted {
            out.append(name)
        }
        for name in installed where seen.insert(name).inserted {
            out.append(name)
        }
        return out
    }

    /// 上移/下移一格（delta = -1 / +1）：和相邻的「可见」项交换，跳过隐藏项，
    /// 避免用户点了上移却因为上面一项被隐藏而看起来没反应。
    /// 已在可见序列的边界或找不到该名字时返回 nil。
    static func moving(_ order: [String], name: String, by delta: Int,
                       isHidden: (String) -> Bool) -> [String]? {
        guard delta != 0, let i = order.firstIndex(of: name) else { return nil }
        let step = delta > 0 ? 1 : -1
        var j = i + step
        while j >= 0, j < order.count, isHidden(order[j]) { j += step }
        guard j >= 0, j < order.count else { return nil }
        var out = order
        out.swapAt(i, j)
        return out
    }

    /// 拖动排序：把 `name` 放到 `target` 所在的位置。
    /// 向下拖时落在 target 之后，向上拖时落在 target 之前——与列表拖动的直觉一致，
    /// 拖到最后一项上即可置底（用「插到 target 之前」的语义永远无法把元素移到末尾）。
    static func moving(_ order: [String], name: String, to target: String) -> [String]? {
        guard name != target,
              let from = order.firstIndex(of: name),
              let to = order.firstIndex(of: target) else { return nil }
        var out = order
        out.remove(at: from)
        out.insert(name, at: min(to, out.count))
        return out == order ? nil : out
    }
}
#endif
