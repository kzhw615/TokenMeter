#if os(macOS)
import Foundation
import Darwin

enum QuotaCommandOutput {
    enum Failure: Error { case timeout, failed }

    /// 先排空管道再等待退出，二者共用截止时间。退出码及错误响应由各 CLI 分别处理。
    static func collect(_ pipe: Pipe, done: DispatchSemaphore, timeout: TimeInterval, limit: Int) throws -> Data {
        let deadline = DispatchTime.now() + timeout
        let fd = pipe.fileHandleForReading.fileDescriptor
        var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var data = Data()
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { throw Failure.timeout }
            let ms = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
            let ready = poll(&pollFD, 1, Int32(clamping: ms + 1))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { throw Failure.timeout }
            guard ready > 0 else { throw Failure.failed }
            let count = read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, data.count + count <= limit else { throw Failure.failed }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        guard done.wait(timeout: deadline) == .success else { throw Failure.timeout }
        return data
    }
}
#endif
