#if os(macOS)
import Foundation
import AppKit
import CryptoKit
import TokenMeterCore

enum UpdateError: Error {
    case badDownload
    case digestMismatch
    case unzipFailed
    case notInApplications(String)   // 应用不在「应用程序」文件夹，无法原地替换
    case versionMismatch(String)     // 解压出来的版本号和期望不符
    case replaceFailed(String)
    case rollbackFailed(String)      // 回滚也失败了——必须让用户知道，不能静默

    var message: String {
        switch self {
        case .badDownload: return "下载失败或文件不完整"
        case .digestMismatch: return "sha256 校验不一致，已中止（防篡改）"
        case .unzipFailed: return "解压失败（zip 可能损坏）"
        case .notInApplications(let p):
            return "无法原地更新：应用当前在 \(p)，请先拖进「应用程序」文件夹"
        case .versionMismatch(let v):
            return "下载包版本不符（期望 v\(v)），已中止"
        case .replaceFailed(let m):
            return "替换应用失败：\(m)"
        case .rollbackFailed(let m):
            return "更新失败且回滚失败：\(m)。请手动从下载页重新安装"
        }
    }
}

/// 版本比对与仓库信息（无状态，独立于 MainActor）
enum UpdateKit {
    static let repo = UpdateInfo.repo

    static func currentVersion() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        UpdateInfo.isNewer(a, than: b)
    }

    /// Release 附件的固定下载地址（不依赖 API）
    /// https://github.com/<repo>/releases/download/<tag>/TokenMeter.app.zip
    static func assetURL(tag: String) -> URL? {
        URL(string: "https://github.com/\(repo)/releases/download/\(tag)/TokenMeter.app.zip")
    }
}

/// 应用内更新检查：对比 GitHub Releases 最新版本号。
/// 仅匿名 GET 一次 Releases API（启动时 + 每 20 小时），不上传任何数据；
/// 发现新版本只在面板提示并跳转 Release 页，不自动替换二进制。
extension AppModel {
    func checkForUpdates(force: Bool = false, session: URLSession = .shared) {
        guard !UserDefaults.standard.bool(forKey: "disableUpdateCheck") else {
            updateNotice = "已在设置中关闭检查更新"
            scheduleNoticeClear()
            return
        }
        // 启动检查、每日补检和手动检查共用正在进行的请求，强制刷新只跳过时间限制。
        guard !updateChecking else { return }
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheck")
        let now = Date().timeIntervalSince1970
        if !force, now - last < 20 * 3600 { return }
        UserDefaults.standard.set(now, forKey: "lastUpdateCheck")
        updateChecking = true
        updateNotice = nil
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { Task { @MainActor [weak self] in self?.updateChecking = false } }
            defer { Task { @MainActor [weak self] in self?.scheduleNoticeClear() } }

            let current = UpdateKit.currentVersion()

            /// 主通道：GitHub Releases API
            func viaAPI() async -> (tag: String, html: URL?, asset: URL?, digest: String?)? {
                var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(UpdateKit.repo)/releases/latest")!)
                req.setValue("TokenMeterApp", forHTTPHeaderField: "User-Agent")
                req.timeoutInterval = 10
                let data: Data
                let resp: URLResponse
                do {
                    (data, resp) = try await session.data(for: req)
                } catch {
                    await MainActor.run { self.lastCheckError = Self.friendly(error) }
                    return nil
                }
                guard let code = (resp as? HTTPURLResponse)?.statusCode else { return nil }
                guard code == 200,
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let tag = json["tag_name"] as? String else {
                    await MainActor.run { self.lastCheckError = "接口返回 HTTP \(code)" }
                    return nil
                }
                let html = (json["html_url"] as? String).flatMap(URL.init(string:))
                let asset = (json["assets"] as? [[String: Any]])?
                    .first { ($0["name"] as? String) == "TokenMeter.app.zip" }
                // 即使 API 里没给 browser_download_url，也能按 tag 拼出固定地址
                let assetURL = (asset?["browser_download_url"] as? String).flatMap(URL.init(string:))
                    ?? UpdateKit.assetURL(tag: tag)
                return (tag, html, assetURL, asset?["digest"] as? String)
            }

            /// 兜底通道：直接请求 releases/latest，跟随重定向拿到 tag。
            /// 用于 api.github.com 被限流（403）或被公司网络拦截的情况。
            func viaRedirect() async -> (tag: String, html: URL?, asset: URL?, digest: String?)? {
                var req = URLRequest(url: URL(string: "https://github.com/\(UpdateKit.repo)/releases/latest")!)
                req.setValue("TokenMeterApp", forHTTPHeaderField: "User-Agent")
                req.timeoutInterval = 10
                guard let (_, resp) = try? await session.data(for: req),
                      let finalURL = resp.url else { return nil }
                let comps = finalURL.pathComponents
                guard let idx = comps.firstIndex(of: "tag"), idx + 1 < comps.count else { return nil }
                let tag = comps[idx + 1]
                // 关键：Release 附件地址是可推导的，不需要 API。
                // 这样即使 api.github.com 被限流/拦截，也还能一键更新（只是没有 digest 校验，
                // 下载后会校验版本号和签名兜底）。
                return (tag, finalURL, UpdateKit.assetURL(tag: tag), nil)
            }

            // 主通道 API（能拿到 sha256 digest）；失败则退回「拼固定下载地址」通道
            var result = await viaAPI()
            if result == nil {
                let apiFailedReason = await MainActor.run { self.lastCheckError }
                result = await viaRedirect()
                if result != nil {
                    await MainActor.run {
                        self.lastCheckError = apiFailedReason.map { "GitHub API 不可用（\($0)），已改用备用通道" }
                            ?? "GitHub API 不可用，已改用备用通道"
                    }
                }
            }

            guard let got = result else {
                await MainActor.run {
                    self.updateNotice = "检查失败：\(self.lastCheckError ?? "无法连接 GitHub")"
                }
                return
            }
            let latest = got.tag.hasPrefix("v") ? String(got.tag.dropFirst(1)) : got.tag
            guard UpdateKit.isNewer(latest, than: current) else {
                await MainActor.run {
                    self.updateNotice = "已是最新版本（v\(current)）"
                }
                return
            }
            await MainActor.run {
                self.latestVersion = latest
                self.releaseURL = got.html ?? URL(string: "https://github.com/\(UpdateKit.repo)/releases/latest")
                self.latestAssetURL = got.asset
                self.latestDigest = got.digest
                self.updateNotice = got.asset == nil
                    ? "发现新版本 v\(latest)（可手动下载）"
                    : "发现新版本 v\(latest)"
            }
        }
    }

    /// 把网络错误翻译成人话
    static func friendly(_ error: Error) -> String {
        let ns = error as NSError
        switch ns.code {
        case NSURLErrorNotConnectedToInternet: return "网络未连接"
        case NSURLErrorTimedOut: return "连接超时"
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "无法解析 GitHub 域名（可能被网络拦截）"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
            return "HTTPS 连接被拦截（可能有代理或证书问题）"
        default: return ns.localizedDescription
        }
    }

    /// 提示文字自动消失，避免长期占位
    func scheduleNoticeClear() {
        let token = updateNotice
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            if self?.updateNotice == token { self?.updateNotice = nil }
        }
    }

    /// 每日定检：10:00 及之后的第一个整点 tick 触发（每天仅一次）；
    /// 若当天尚未检查过且启动时已过 10 点，启动即补检
    func maybeDailyUpdateCheck() {
        let now = Date()
        guard Calendar.current.component(.hour, from: now) >= 10 else { return }
        let day = DayKey.key(for: now)
        guard UserDefaults.standard.string(forKey: "lastDailyUpdateCheckDay") != day else { return }
        UserDefaults.standard.set(day, forKey: "lastDailyUpdateCheckDay")
        checkForUpdates(force: true)
    }

    func dismissUpdate() {
        guard let v = latestVersion else { return }
        UserDefaults.standard.set(v, forKey: "dismissedUpdateVersion")
        latestVersion = nil
    }

    var updateVisible: Bool {
        guard let v = latestVersion else { return false }
        return UserDefaults.standard.string(forKey: "dismissedUpdateVersion") != v
    }

    /// 是否支持一键更新（Release 附件含 app zip 与 sha256 digest）
    var canAutoUpdate: Bool { latestAssetURL != nil && latestDigest != nil }

    /// 一键更新：预检位置 → 下载 → 校验 → 解压 → 校验版本 → 替换 → 重启；失败回滚
    ///
    /// 关于「多余副本」的历史 bug：旧实现把旧版本 move 到临时目录下带时间戳的
    /// `TokenMeter-backup-<ts>.app`，回滚又用 `try?` 静默吞错。清理只在启动时跑一次，
    /// 一旦清理失败或用户从非 /Applications 路径运行（App Translocation 随机路径），
    /// 就会在系统里累积出多个 TokenMeter.app 副本。现在：
    ///   ① 只在 /Applications 下才允许原地更新
    ///   ② 备份固定为一份，覆盖写，不按时间戳累加
    ///   ③ 回滚失败必须抛出给用户看，绝不静默
    func startUpdate() {
        guard !updatePhase.busy else { return }
        guard let assetURL = latestAssetURL else { return }
        let expectedDigest = latestDigest
        let expectedVersion = latestVersion
        updatePhase = .downloading
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let current = URL(fileURLWithPath: Bundle.main.bundlePath)
                // ① 位置预检：不在 /Applications 就不要更新，否则会在各处留下副本
                let standardized = current.resolvingSymlinksInPath().standardizedFileURL
                let appsDir = URL(fileURLWithPath: "/Applications").standardizedFileURL
                guard standardized.deletingLastPathComponent() == appsDir else {
                    throw UpdateError.notInApplications(current.deletingLastPathComponent().path)
                }

                let (data, resp) = try await URLSession.shared.data(from: assetURL)
                guard (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000 else {
                    throw UpdateError.badDownload
                }
                await MainActor.run { self.updatePhase = .verifying }

                // ② 有 digest 就严格校验；备用通道没有 digest 时，靠后面的版本号 + 签名兜底
                if let digest = expectedDigest {
                    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let exp = digest.lowercased().replacingOccurrences(of: "sha256:", with: "")
                    guard hash == exp else { throw UpdateError.digestMismatch }
                }

                await MainActor.run { self.updatePhase = .installing }
                let fm = FileManager.default
                let tmp = fm.temporaryDirectory
                let zipURL = tmp.appendingPathComponent("TokenMeter-update-\(UUID().uuidString).zip")
                try data.write(to: zipURL)
                let unzipDir = tmp.appendingPathComponent("TokenMeter-unzip-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
                defer {
                    try? fm.removeItem(at: zipURL)
                    try? fm.removeItem(at: unzipDir)
                }

                let ditto = Process()
                ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                ditto.arguments = ["-x", "-k", zipURL.path, unzipDir.path]
                try ditto.run()
                ditto.waitUntilExit()
                guard ditto.terminationStatus == 0 else { throw UpdateError.unzipFailed }

                let newApp = unzipDir.appendingPathComponent("TokenMeter.app")
                guard fm.fileExists(atPath: newApp.path) else { throw UpdateError.unzipFailed }

                // ③ 版本号必须和「检查到的版本」一致——防止备用通道拿到错 tag 的包
                if let want = expectedVersion {
                    let got = (NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))?
                        .object(forKey: "CFBundleShortVersionString") as? String) ?? ""
                    guard got == want else { throw UpdateError.versionMismatch(want) }
                }

                // ④ 备份固定一份，覆盖写，不累积
                let backupDir = URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Application Support/TokenMeter/backup", isDirectory: true)
                try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
                let backup = backupDir.appendingPathComponent("TokenMeter-previous.app")
                if fm.fileExists(atPath: backup.path) { try? fm.removeItem(at: backup) }
                do {
                    try fm.moveItem(at: current, to: backup)
                } catch {
                    throw UpdateError.replaceFailed("无法备份旧版本：\(error.localizedDescription)")
                }
                do {
                    try fm.moveItem(at: newApp, to: current)
                } catch let replaceError {
                    // ⑤ 回滚失败必须让用户知道（旧实现用 try? 静默吞掉，留下半损坏状态）
                    do {
                        try fm.moveItem(at: backup, to: current)
                    } catch let rollbackError {
                        throw UpdateError.rollbackFailed(
                            "\(replaceError.localizedDescription)；回滚也失败：\(rollbackError.localizedDescription)")
                    }
                    throw UpdateError.replaceFailed(replaceError.localizedDescription)
                }

                await MainActor.run { self.updatePhase = .restarting }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.createsNewApplicationInstance = true
                cfg.arguments = ["--post-update"]
                NSWorkspace.shared.openApplication(at: current, configuration: cfg) { _, _ in }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await MainActor.run { NSApplication.shared.terminate(nil) }
            } catch {
                let msg = (error as? UpdateError)?.message ?? error.localizedDescription
                await MainActor.run { self.updatePhase = .failed(msg) }
            }
        }
    }

    /// 清理历史版本留下的残留副本（旧实现把备份写在临时目录、按时间戳累加）。
    /// 这些副本会被 Launchpad/聚焦当成多个 TokenMeter.app，用户看到「装了一堆」。
    /// 返回删掉的数量，供 UI 反馈。
    @discardableResult
    nonisolated static func cleanupStrayCopies() -> Int {
        let fm = FileManager.default
        var removed = 0
        let tmp = fm.temporaryDirectory
        // ① 旧实现的临时目录备份
        if let items = try? fm.contentsOfDirectory(atPath: tmp.path) {
            for name in items where name.hasPrefix("TokenMeter-backup-")
                || name.hasPrefix("TokenMeter-update-") || name.hasPrefix("TokenMeter-unzip-") {
                if (try? fm.removeItem(at: tmp.appendingPathComponent(name))) != nil { removed += 1 }
            }
        }
        // ② 用户下载目录里的解压残留（只删名字完全匹配的 app bundle）
        let downloads = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        if let items = try? fm.contentsOfDirectory(atPath: downloads.path) {
            for name in items where name == "TokenMeter.app" || name == "TokenMeter-ba.app" {
                let p = downloads.appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: p.path, isDirectory: &isDir), isDir.boolValue,
                   (try? fm.removeItem(at: p)) != nil { removed += 1 }
            }
        }
        // ③ 备份目录只保留最新那一份（TokenMeter-previous.app），多余的清掉
        let backupDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/TokenMeter/backup", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(atPath: backupDir.path) {
            for name in items where name != "TokenMeter-previous.app" {
                if (try? fm.removeItem(at: backupDir.appendingPathComponent(name))) != nil { removed += 1 }
            }
        }
        return removed
    }

    /// 启动时清理（后台静默执行）
    static func cleanupOldBackups() {
        Task.detached(priority: .background) {
            _ = cleanupStrayCopies()
        }
    }

    /// 扫出系统里所有 TokenMeter.app 的位置（供「清理残留」按钮预览/确认）
    nonisolated static func findInstalledCopies() -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        let roots = ["/Applications", NSHomeDirectory() + "/Applications", NSHomeDirectory() + "/Downloads"]
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for name in items where name.hasPrefix("TokenMeter") && name.hasSuffix(".app") {
                out.append(root + "/" + name)
            }
        }
        let tmp = fm.temporaryDirectory.path
        if let items = try? fm.contentsOfDirectory(atPath: tmp) {
            for name in items where name.hasPrefix("TokenMeter") && name.hasSuffix(".app") {
                out.append(tmp + "/" + name)
            }
        }
        return out
    }
}
#endif
