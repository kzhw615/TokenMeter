#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 与面板显隐分开确认，勾选工具不会改写 Claude Code 设置。
struct ClaudeQuotaConnection: View {
    @EnvironmentObject private var model: AppModel
    @State private var preview: ClaudeStatusLine?
    @State private var message: String?
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Claude Code 接入设置")).font(.headline)
            Text(L10n.t("需要 Claude Code 2.1.80 或更新版。接入后，正常对话收到回复时，状态栏会把额度传给本机 TokenMeter。"))
            if let preview {
                switch preview.state {
                case .available:
                    Text(L10n.t("将为 Claude Code 的用户设置添加状态栏命令。只保存额度比例、重置时间和读取时间。"))
                case .existing:
                    Text(L10n.t("将修改 Claude Code 用户设置中的状态栏命令。原命令仍会收到完整输入并照常显示，断开后还原。"))
                case .connected:
                    Text(L10n.t("已接入。没有读数时，请用订阅账号开启新会话。断开会移除接入命令并清除本地额度。"))
                }
            }
            if let message {
                Text(L10n.t(message)).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(L10n.t("返回"), action: back)
                Spacer()
                if let preview, message == nil {
                    Button(L10n.t(preview.state == .connected ? "断开接入" : "确认接入")) {
                        apply(preview)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
        }
        .font(.callout)
        .padding(14)
        .frame(width: 280)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            do {
                guard let cli = Bundle.main.url(forResource: "tokenmeter", withExtension: nil) else {
                    throw ClaudeStatusLine.Failure.missing
                }
                preview = try ClaudeStatusLine(executable: cli)
            } catch ClaudeStatusLine.Failure.missing {
                message = "请先安装并启动 Claude Code，再从已安装的 TokenMeter 中接入。"
            } catch {
                message = "无法安全修改当前 Claude Code 配置，已保留原设置。"
            }
        }
    }

    private func apply(_ configuration: ClaudeStatusLine) {
        do {
            try configuration.apply()
            preview = nil
            if configuration.state == .connected {
                message = "已断开，原状态栏设置已恢复。"
            } else {
                message = "已接入。请用 Claude 订阅账号正常对话一次，等待读数。"
            }
            model.quota.refreshClaude()
        } catch {
            message = "设置已变化或无法写入。请重新打开接入设置。"
        }
    }
}
#endif
