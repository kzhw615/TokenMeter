#if os(macOS)
import SwiftUI
import AppKit
import TokenMeterCore

/// 面板里的实时 Agent 指挥台：运行中的工具、活跃/近期会话、异常提示。
struct LiveCommandCenterView: View {
    @EnvironmentObject private var model: AppModel
    @State private var expanded = true
    @State private var titles: [String: String] = [:]

    private var en: Bool { L10n.isEnglish }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let board = makeBoard(now: context.date)
            VStack(alignment: .leading, spacing: 8) {
                header(board)
                if expanded {
                    if board.activeTools.isEmpty && board.warnings.isEmpty && board.sessions.isEmpty {
                        Text(L10n.t("当前没有运行中的任务"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        activeTools(board, now: context.date)
                        warnings(board)
                        sessions(board, now: context.date)
                    }
                }
            }
            .task(id: taskKey(board.sessions)) {
                await loadTitles(for: board.sessions)
            }
        }
    }

    private func makeBoard(now: Date) -> LiveBoard {
        LiveCommandCenter.snapshot(
            summary: model.summariesByRange[.today],
            index: model.lastSessions,
            activeSources: model.burningSources,
            lastActiveBySource: model.sourceLastActive,
            pricing: model.lastPricing,
            titles: titles,
            now: now)
    }

    private func taskKey(_ sessions: [LiveSessionSummary]) -> String {
        sessions.map { "\($0.id)|\($0.tool)|\($0.localPath ?? "")" }.joined(separator: ";")
    }

    @MainActor
    private func loadTitles(for sessions: [LiveSessionSummary]) async {
        let missing = sessions.compactMap { s -> (String, SessionPreviewLoader.Format, String)? in
            guard let path = s.localPath, titles[path] == nil,
                  let format = SessionPreviewLoader.Format(rawValue: s.tool) else { return nil }
            return (path, format, s.tool)
        }
        guard !missing.isEmpty else { return }
        let loaded = await Task.detached(priority: .utility) { () -> [String: String] in
            var out: [String: String] = [:]
            for (path, format, _) in missing {
                if let snippet = SessionPreviewLoader.snippet(tool: format, paths: [path]) {
                    out[path] = snippet
                }
            }
            return out
        }.value
        if !loaded.isEmpty { titles.merge(loaded) { _, new in new } }
    }

    private func header(_ board: LiveBoard) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(model.theme.primary)
            Text(L10n.t("实时指挥台"))
                .font(.system(size: 13, weight: .semibold))
            if !board.activeTools.isEmpty {
                Text("\(board.activeTools.count)")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(model.theme.primary.opacity(0.18)))
                    .foregroundStyle(model.theme.primary)
            }
            Spacer()
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
        }
        .help(L10n.t("展开或收起实时指挥台"))
    }

    @ViewBuilder
    private func activeTools(_ board: LiveBoard, now: Date) -> some View {
        if !board.activeTools.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(board.activeTools) { tool in
                    HStack(spacing: 6) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                        Text(tool.name).font(.caption.weight(.medium))
                        Text(en ? "running" : "运行中").font(.caption2).foregroundStyle(.orange)
                        Spacer(minLength: 4)
                        Text("\(Fmt.tokens(tool.todayTokens)) · \(Fmt.cost(tool.todayCost))")
                            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        if let last = tool.lastActive {
                            Text(agoText(last, now: now))
                                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func warnings(_ board: LiveBoard) -> some View {
        if !board.warnings.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(board.warnings) { warning in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                        Text(warning.message)
                            .font(.caption2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.10)))
        }
    }

    @ViewBuilder
    private func sessions(_ board: LiveBoard, now: Date) -> some View {
        if !board.sessions.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("活跃与近期会话"))
                    .font(.caption2).foregroundStyle(.secondary)
                ForEach(board.sessions) { session in
                    sessionCard(session, now: now)
                }
            }
        }
    }

    private func sessionCard(_ s: LiveSessionSummary, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(s.isActive ? Color.orange : Color.secondary.opacity(0.35))
                    .frame(width: 6, height: 6)
                Text(s.project == "-" ? (en ? "Unassigned" : "未归属") : s.project)
                    .font(.caption.weight(.medium)).lineLimit(1)
                Text("· \(s.tool)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(agoText(s.lastActive, now: now))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(s.isActive ? Color.orange : Color.secondary)
            }
            if let title = s.title {
                Text("“\(title)”")
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 5) {
                if !s.models.isEmpty {
                    Text(s.models.joined(separator: " / "))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("\(Fmt.tokens(s.tokens)) · \(Fmt.cost(s.cost)) · \(s.requests) \(en ? "calls" : "次")")
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                if s.isActive, let started = s.startedAt, now > started {
                    Text(QuotaText.relativeDuration(now.timeIntervalSince(started)))
                        .font(.caption2).monospacedDigit().foregroundStyle(.orange).lineLimit(1)
                }
                if s.project != "-", let dir = s.projectDirectory {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: dir, isDirectory: true))
                    } label: {
                        Image(systemName: "folder").font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.t("打开项目文件夹") + " · " + dir)
                    .accessibilityLabel(L10n.t("打开项目文件夹"))
                }
                if let path = s.localPath {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: {
                        Image(systemName: "doc.text").font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.t("在 Finder 中显示会话日志"))
                    .accessibilityLabel(L10n.t("在 Finder 中显示会话日志"))
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(s.isActive ? 0.06 : 0.035)))
    }

    private func agoText(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return en ? "\(Int(seconds))s ago" : "\(Int(seconds)) 秒前" }
        let mins = Int(seconds / 60)
        if mins < 60 { return en ? "\(mins)m ago" : "\(mins) 分钟前" }
        let hours = mins / 60
        let rest = mins % 60
        return en ? "\(hours)h \(rest)m ago" : "\(hours) 小时 \(rest) 分钟前"
    }
}
#endif
