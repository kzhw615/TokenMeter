#if os(macOS)
import Foundation
import Combine
import TokenMeterCore

/// 订阅额度状态：后台低频刷新，并缓存最近一次成功结果。
/// - Codex：直连官方接口（约 1 秒），60 秒内不重复请求
/// - Antigravity：调 `agy usage --json`（约 10 秒），5 分钟内不重复请求
/// - OpenCode Go：通过本机 CLI 每 5 分钟查询一次，窗口到期在下一次检查时重查
/// - Claude Code：读取状态栏上报的本机快照；接收变更通知，并在计时器上复核过期时间
/// - Copilot CLI：每 5 分钟通过官方 CLI 查询一次账号额度
/// - 只缓存额度快照（百分比 / 重置时间 / 套餐名），不保存登录凭据或账号标识
@MainActor
final class QuotaStore: ObservableObject {
    @Published private(set) var providers: [ProviderQuota] = []
    @Published private(set) var refreshing = false

    private struct CacheFile: Codable {
        var version: Int
        var providers: [ProviderQuota]
    }
    private static let cacheVersion = 1
    private var lastAttempt: [String: Date] = [:]
    private var inFlight = Set<String>()
    private var timer: Timer?
    private var claudeUpdates: AnyCancellable?
    private var started = false

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TokenMeter", isDirectory: true)
        return dir.appendingPathComponent("quota-v1.json")
    }

    nonisolated static func freshInterval(_ id: String) -> TimeInterval {
        id == SubscriptionQuota.codexProviderID ? 60 : 300
    }
    private func retryInterval(_ id: String) -> TimeInterval {
        if id == SubscriptionQuota.openCodeGoProviderID || id == SubscriptionQuota.copilotProviderID { return 300 }
        return id == SubscriptionQuota.antigravityProviderID ? 120 : 45
    }

    func start() {
        guard !started else { return }
        started = true
        loadCache()
        claudeUpdates = DistributedNotificationCenter.default().publisher(for: ClaudeQuota.changed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshClaude() }
        refreshIfStale()
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshIfStale() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 手动刷新（面板「刷新」按钮）：立刻重新查询所有来源；实际请求在后台线程，不阻塞界面。
    func refreshNow() { refresh(force: true) }

    /// 按各自的新鲜度节流后刷新（扫描刷新、打开面板、定时器都会调到这里）
    func refreshIfStale() { refresh(force: false) }

    func refreshClaude() {
        guard started else { return }
        lastAttempt[SubscriptionQuota.claudeProviderID] = Date()
        finish(ClaudeQuota.read())
    }

    private func refresh(force: Bool) {
        // 未启动后台服务的模型（离线预览、隔离测试）不应因刷新用量顺带查询账号。
        guard started else { return }
        let now = Date()
        for id in SubscriptionQuota.providerOrder where !inFlight.contains(id) {
            if id == SubscriptionQuota.claudeProviderID {
                if force || now.timeIntervalSince(lastAttempt[id] ?? .distantPast) >= 30 { refreshClaude() }
                continue
            }
            if !force {
                if let existing = providers.first(where: { $0.providerID == id }),
                   existing.status == .ok, !existing.groups.isEmpty {
                    let last = lastAttempt[id] ?? existing.updatedAt
                    if now.timeIntervalSince(last) < Self.freshInterval(id),
                       !Self.resetDue(existing, since: last, now: now) { continue }
                } else if let last = lastAttempt[id], now.timeIntervalSince(last) < retryInterval(id) {
                    continue
                }
            }
            startFetch(id, at: now)
        }
    }

    private func startFetch(_ id: String, at now: Date) {
        inFlight.insert(id)
        lastAttempt[id] = now
        if !refreshing { refreshing = true }
        Task.detached(priority: .utility) { [weak self] in
            let result = SubscriptionQuota.fetch(id)
            await self?.finish(result)
        }
    }

    nonisolated static func resetDue(_ quota: ProviderQuota, since last: Date, now: Date) -> Bool {
        [SubscriptionQuota.openCodeGoProviderID, SubscriptionQuota.copilotProviderID].contains(quota.providerID)
        && quota.groups.contains { group in
            group.windows.contains { window in
                guard let reset = window.resetAt else { return false }
                return reset > last && reset <= now
            }
        }
    }

    nonisolated static func invalidatesCache(_ result: ProviderQuota) -> Bool {
        // 已退出登录、切换工作区或本地读数失效时，不沿用旧额度。
        [SubscriptionQuota.openCodeGoProviderID, SubscriptionQuota.claudeProviderID,
         SubscriptionQuota.copilotProviderID].contains(result.providerID)
            && (result.status == .needsLogin || result.status == .unavailable)
    }

    private func finish(_ result: ProviderQuota) {
        let id = result.providerID
        inFlight.remove(id)
        if inFlight.isEmpty && refreshing { refreshing = false }
        let clearsCache = Self.invalidatesCache(result) && providers.contains { $0.providerID == id && $0.status == .ok }
        if result.status != .ok, !clearsCache, let idx = providers.firstIndex(where: { $0.providerID == id }),
           providers[idx].status == .ok, !providers[idx].groups.isEmpty {
            // 刷新失败但手上有上次的成功数据：保留旧数据，只挂刷新失败提示
            var kept = providers[idx]
            kept.warning = result.message ?? "刷新失败，显示上次结果"
            providers[idx] = kept
            return
        }
        if let idx = providers.firstIndex(where: { $0.providerID == id }) {
            providers[idx] = result
        } else {
            providers.append(result)
            providers.sort {
                (SubscriptionQuota.providerOrder.firstIndex(of: $0.providerID) ?? 99)
                    < (SubscriptionQuota.providerOrder.firstIndex(of: $1.providerID) ?? 99)
            }
        }
        if id != SubscriptionQuota.claudeProviderID, result.status == .ok || clearsCache { saveCache() }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data),
              file.version == Self.cacheVersion else { return }
        providers = file.providers
            .filter { $0.status == .ok && $0.providerID != SubscriptionQuota.claudeProviderID }
            .sorted {
                (SubscriptionQuota.providerOrder.firstIndex(of: $0.providerID) ?? 99)
                    < (SubscriptionQuota.providerOrder.firstIndex(of: $1.providerID) ?? 99)
            }
        for p in providers { lastAttempt[p.providerID] = p.updatedAt }
    }

    private func saveCache() {
        let file = CacheFile(version: Self.cacheVersion, providers: providers.filter {
            $0.status == .ok && $0.providerID != SubscriptionQuota.claudeProviderID
        })
        guard let data = try? JSONEncoder().encode(file) else { return }
        let url = cacheURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
#endif
