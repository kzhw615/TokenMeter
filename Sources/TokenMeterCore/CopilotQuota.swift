#if os(macOS)
import Foundation
import Darwin

extension SubscriptionQuota {
    static func copilotExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = environment["HOME"] ?? NSHomeDirectory()
        var paths: [String] = []
        if let cli = environment["COPILOT_CLI_PATH"], cli.hasPrefix("/") { paths.append(cli) }
        let bins = [home + "/.local/bin", home + "/.npm-global/bin", home + "/.copilot/bin"]
        paths += bins.map { $0 + "/copilot" }
        // 仅接受绝对目录，不在项目目录寻找可执行文件。
        paths += (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { String($0) + "/copilot" }
        paths += ["/opt/homebrew/bin/copilot", "/usr/local/bin/copilot"]
        return paths.first {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory)
                && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    public static func fetchCopilot(now: Date = Date(), executable: String? = nil,
                                    timeout: TimeInterval = 18) -> ProviderQuota {
        var result = ProviderQuota(providerID: copilotProviderID, displayName: "Copilot CLI",
                                   status: .unavailable, updatedAt: now)
        guard let path = executable ?? copilotExecutable() else {
            result.message = "未检测到 GitHub Copilot CLI，请先安装并登录"
            return result
        }
        do {
            let data = try CopilotRPC.getQuota(path: path, timeout: timeout)
            return try parseCopilot(data, now: now)
        } catch CopilotRPC.Failure.signedOut {
            result.status = .needsLogin
            result.message = "请先登录 GitHub Copilot CLI"
        } catch {
            result.status = .failed
            result.message = (error as? CopilotRPC.Failure) == .timeout
                ? "Copilot CLI 额度读取超时" : "无法读取 Copilot 额度，请检查网络和 CLI 版本"
        }
        return result
    }

    /// 官方 account.getQuota 的新版本返回 meters，早期 SDK 只返回每月的 quotaSnapshots。
    /// percentRemaining 已是剩余百分比。无限套餐也可能有有限共享窗口，缺失的读数不能当成 0%。
    static func parseCopilot(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        struct Meter: Decodable {
            let id: String
            let windowDuration: String?
            let percentRemaining: Double?
            let resetsAt: String?
        }
        struct Monthly: Decodable {
            let isUnlimitedEntitlement: Bool
            let entitlementRequests: Double
            let remainingPercentage: Double?
            let resetDate: String?
        }
        struct Response: Decodable {
            struct Result: Decodable {
                let meters: [Meter]?
                let quotaSnapshots: [String: Monthly]?
            }
            let result: Result
        }
        let value = try JSONDecoder().decode(Response.self, from: data).result
        var result = ProviderQuota(providerID: copilotProviderID, displayName: "Copilot CLI", updatedAt: now)
        var windows: [QuotaWindow] = []
        func add(_ kind: QuotaWindowKind, _ remaining: Double?, _ timestamp: String?) {
            guard let remaining, (0...100).contains(remaining) else { return }
            var reset: Date?
            if let timestamp {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                reset = formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
                if let reset, reset <= now { return }
            }
            windows.append(QuotaWindow(id: "copilot-\(windows.count)", kind: kind, remainingPercent: remaining,
                                       usedPercent: 100 - remaining, resetAt: reset))
        }
        if let meters = value.meters {
            for meter in meters {
                // 代码补全与当前 CLI 对话不是同一额度。
                guard meter.id != "completions" else { continue }
                let kind: QuotaWindowKind
                switch meter.windowDuration {
                case "PT5H": kind = .fiveHour
                case "P1W", "P7D": kind = .weekly
                case "P1M": kind = .monthly
                case "P1D": kind = .daily
                case "PT1H": kind = .hourly
                default: kind = .other
                }
                add(kind, meter.percentRemaining, meter.resetsAt)
            }
        } else if let snapshots = value.quotaSnapshots {
            if let premium = snapshots["premium_interactions"],
               !premium.isUnlimitedEntitlement, premium.entitlementRequests > 0 {
                add(.monthly, premium.remainingPercentage, premium.resetDate)
            }
        } else {
            throw CopilotRPC.Failure.protocolError
        }
        if windows.isEmpty {
            result.status = .unavailable
            result.message = "Copilot 未返回可显示的有限额度"
        } else {
            result.groups = [QuotaGroup(id: "copilot", title: result.displayName, windows: windows)]
        }
        return result
    }
}

/// 与 GitHub Copilot SDK 一样通过 stdio 发送两个 JSON-RPC 请求。不创建会话、调用模型或传入凭据。
private enum CopilotRPC {
    enum Failure: Error { case timeout, protocolError, signedOut }
    private struct Envelope: Decodable {
        struct Fault: Decodable { let message: String }
        let id: Int?
        let error: Fault?
    }

    static func getQuota(path: String, timeout: TimeInterval) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--headless", "--no-auto-update", "--stdio", "--disable-client-telemetry",
                             "--no-custom-instructions", "--disable-builtin-mcps"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        let bin = URL(fileURLWithPath: path).deletingLastPathComponent().path
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin:" + bin
        process.environment = env
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        let writer = input.fileHandleForWriting
        defer {
            try? writer.close()
            if done.wait(timeout: .now() + 0.25) == .timedOut, process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            try? output.fileHandleForReading.close()
        }
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let end = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = Data()
        var budget = 1_048_576
        func request(_ id: Int, _ method: String, params: [String: Any]) throws -> Data {
            let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
            let body = try JSONSerialization.data(withJSONObject: message)
            try writer.write(contentsOf: Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body)
            while true {
                let data = try nextFrame(output.fileHandleForReading.fileDescriptor, end: end,
                                         buffer: &buffer, budget: &budget)
                let response = try JSONDecoder().decode(Envelope.self, from: data)
                guard response.id == id else { continue } // 可能夹有 account.authChanged 等通知
                if let fault = response.error {
                    if fault.message.localizedCaseInsensitiveContains("not authenticated") {
                        throw Failure.signedOut
                    }
                    throw Failure.protocolError
                }
                return data
            }
        }
        struct Handshake: Decodable {
            struct Result: Decodable { let protocolVersion: Int }
            let result: Result
        }
        let hello = try request(1, "connect", params: ["supportedTaskKinds": [String]()])
        let handshake = try JSONDecoder().decode(Handshake.self, from: hello)
        guard handshake.result.protocolVersion >= 3 else { throw Failure.protocolError }
        return try request(2, "account.getQuota", params: [:])
    }

    /// 一次 read 可能只收到半条消息，也可能同时收到通知和响应。限定总字节数和总耗时。
    private static func nextFrame(_ fd: Int32, end: TimeInterval, buffer: inout Data, budget: inout Int) throws -> Data {
        let separator = Data("\r\n\r\n".utf8)
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            if let range = buffer.range(of: separator) {
                let header = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                let fields = header.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("content-length:") }
                guard fields.count == 1, let length = Int(fields[0].dropFirst(15).trimmingCharacters(in: .whitespaces)),
                      (1...1_048_576).contains(length) else { throw Failure.protocolError }
                let last = range.upperBound + length
                if buffer.endIndex >= last {
                    let frame = Data(buffer[range.upperBound..<last])
                    buffer.removeSubrange(..<last)
                    return frame
                }
            } else if buffer.count > 8192 { throw Failure.protocolError }
            guard budget > 0 else { throw Failure.protocolError }
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { throw Failure.timeout }
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, Int32(min(30000, ceil(left * 1000))))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { throw Failure.timeout }
            guard ready > 0 else { throw Failure.protocolError }
            let n = Darwin.read(fd, &bytes, min(bytes.count, budget))
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw Failure.protocolError }
            buffer.append(contentsOf: bytes.prefix(n))
            budget -= n
        }
    }
}
#endif
