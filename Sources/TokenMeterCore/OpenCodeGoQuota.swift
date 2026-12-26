#if os(macOS)
import Foundation
import Darwin

extension SubscriptionQuota {
    /// 让 OpenCode 自己处理当前工作区、登录与续期。GUI 启动时不能依赖 shell 的 PATH。
    static func openCodeExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let paths = [home + "/.opencode/bin/opencode", home + "/.local/bin/opencode",
                     "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode"]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func fetchOpenCodeGo(now: Date = Date(), executable: String? = nil,
                                       timeout: TimeInterval = 22) -> ProviderQuota {
        var out = ProviderQuota(providerID: openCodeGoProviderID, displayName: "OpenCode Go", updatedAt: now)
        guard let path = executable ?? openCodeExecutable() else {
            out.status = .unavailable
            out.message = "未检测到 OpenCode CLI，请先安装并登录"
            return out
        }
        do {
            let data = try readOpenCodeLimits(path: path, timeout: timeout)
            return try parseOpenCodeGo(data, now: now)
        } catch {
            // CLI 原文可能带有工作区名称、账号或其他诊断信息，不写入面板、日志及缓存。
            out.status = .failed
            switch error {
            case GoError.timeout: out.message = "OpenCode Go 额度读取超时"
            case is DecodingError, GoError.invalid: out.message = "OpenCode Go 额度数据解析失败"
            default: out.message = "OpenCode Go 额度读取失败，请检查网络和 OpenCode CLI 版本"
            }
            return out
        }
    }

    /// CLI 的 data.go 仅包含 Go 窗口。单独的 budgets 是工作区费用预算，不能算作订阅额度。
    static func parseOpenCodeGo(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        struct Meter: Decodable {
            let percent: Double
            let limited: Bool
            let resetsAt: Double

            func window(_ id: String, _ kind: QuotaWindowKind, minutes: Int? = nil) throws -> QuotaWindow {
                // CLI 返回 Unix 毫秒。避免把秒或异常时间误当作已重置，也不假定每月固定 30 天。
                guard (0...100).contains(percent), (1e12...253_402_300_799_999).contains(resetsAt) else {
                    throw GoError.invalid
                }
                return QuotaWindow(id: id, kind: kind, windowMinutes: minutes,
                                   remainingPercent: limited ? 0 : 100 - percent, usedPercent: percent,
                                   resetAt: Date(timeIntervalSince1970: resetsAt / 1000))
            }
        }
        struct Allowance: Decodable {
            let rolling, weekly, monthly: Meter
        }
        struct Limits: Decodable {
            struct Workspace: Decodable {}
            let workspace: Workspace?
            let go: Allowance?
        }
        struct Response: Decodable {
            enum Keys: String, CodingKey { case data }
            let limits: Limits?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Keys.self)
                limits = try c.contains(.data) ? c.decodeIfPresent(Limits.self, forKey: .data) : Limits(from: decoder)
            }
        }

        var out = ProviderQuota(providerID: openCodeGoProviderID, displayName: "OpenCode Go", updatedAt: now)
        guard let limits = try JSONDecoder().decode(Response?.self, from: data)?.limits else {
            out.status = .needsLogin
            out.message = "请在 OpenCode 中登录订阅 Go 的工作区"
            return out
        }
        guard let go = limits.go else {
            guard limits.workspace != nil else { throw GoError.invalid }
            out.status = .unavailable
            out.message = "当前 OpenCode 工作区没有 Go 订阅"
            return out
        }
        out.groups = [QuotaGroup(id: openCodeGoProviderID, title: out.displayName, windows: [
            try go.rolling.window("rolling", .fiveHour, minutes: 300),
            try go.weekly.window("weekly", .weekly, minutes: 10_080),
            try go.monthly.window("monthly", .monthly)
        ])]
        return out
    }

    private enum GoError: Error { case timeout, invalid, failed }

    private static func readOpenCodeLimits(path: String, timeout: TimeInterval) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["api", "--standalone", "--log-level", "none", "experimental.usage.limits"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["OPENCODE_DISABLE_AUTOUPDATE"] = "1"
        env["OPENCODE_DISABLE_MODELS_FETCH"] = "1"
        env["OPENCODE_DISABLE_PROJECT_CONFIG"] = "1"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        // 先排空管道再等待退出，避免工作区预算较多时子进程写满管道。两步共用同一截止时间。
        let deadline = DispatchTime.now() + timeout
        let fd = pipe.fileHandleForReading.fileDescriptor
        var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var data = Data()
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { throw GoError.timeout }
            let ms = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
            let ready = poll(&pollFD, 1, Int32(clamping: ms + 1))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { throw GoError.timeout }
            guard ready > 0 else { throw GoError.failed }
            let count = read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, data.count + count <= 1_048_576 else { throw GoError.failed }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        guard done.wait(timeout: deadline) == .success else { throw GoError.timeout }
        guard process.terminationStatus == 0 else { throw GoError.failed }
        return data
    }
}
#endif
