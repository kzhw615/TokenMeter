import Foundation
import TokenMeterCore

/// 「非项目会话」原因的中英文标签、说明文案，以及会话排行里项目列的显示。
enum UnassignedReasonLabel {
    /// 短标签（按项目列表里的一列）
    static func title(_ r: UnassignedReason) -> String {
        switch r {
        case .ephemeral: return L10n.t("临时目录")
        case .home: return L10n.t("家目录")
        case .toolDir: return L10n.t("工具/任务目录")
        case .unknown: return L10n.t("未知项目")
        }
    }

    /// 悬停说明：为什么归到这里 + 怎么让以后的会话正常归属
    static func help(_ r: UnassignedReason) -> String {
        switch r {
        case .ephemeral:
            return L10n.t("会话在 /tmp、/var/folders 等临时目录启动，不属于某个项目。做项目时从项目目录启动工具（例如 omp --cwd <项目目录>），就会自动归属。")
        case .home:
            return L10n.t("会话在主目录（~）启动，没有指定项目目录。从项目目录启动工具就会自动归属。")
        case .toolDir:
            return L10n.t("会话在工具自己的数据目录或任务工作区里运行，不是某个项目仓库（如 OpenMausBot 任务工作区）。")
        case .unknown:
            return L10n.t("日志里没有记录工作目录或工作区信息，无法判断所属项目。")
        }
    }

    /// 会话排行一行里的项目列：["-"] 时显示原因标签而不是「未归属」；推断项目加「（推断）」。
    static func sessionProjects(projects: [String], unassigned: UnassignedReason?, inferred: Bool) -> String {
        var label: String
        if projects == ["-"] {
            label = title(unassigned ?? .unknown)
        } else {
            label = projects.map { $0 == "-" ? L10n.t("未归属") : $0 }.joined(separator: ", ")
        }
        if inferred { label += L10n.t("（推断）") }
        return label
    }
}
