import Foundation

/// 逐行流式读取大文件（避免一次性载入 6.9GB 的 codex 日志）
public final class LineReader {
    private let handle: FileHandle
    private let delim: UInt8 = 0x0A
    private var buffer = Data()
    private let chunkSize = 1 << 20
    /// 单行上限。日志里可能夹带 base64 图片/超大工具输出（实测有数百 MB 的单行），
    /// 逐行解析这类记录既无用又会让内存冲到 GB 级，直接跳过。
    public var maxLineBytes = 4 << 20

    public init?(path: String) {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        self.handle = h
    }

    /// 从指定偏移开始逐行读（append-only 日志的增量解析）
    public init?(path: String, offset: UInt64) {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        do { try h.seek(toOffset: offset) } catch { return nil }
        self.handle = h
    }

    /// 从 offset 读到 endOffset（不含），用于增量解析时排除末尾未写完的半行
    public init?(path: String, offset: UInt64, endOffset: UInt64) {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        do { try h.seek(toOffset: offset) } catch { return nil }
        self.handle = h
        self.remaining = endOffset > offset ? Int64(endOffset - offset) : 0
    }

    private var remaining: Int64 = -1
    private var skippingOversizedLine = false
    private(set) var readSucceeded = true
    private(set) var endedOnNewline = true

    init(handle: FileHandle) { self.handle = handle }

    /// 只检查枚举文件时截取的快照。长尾行可能跨多块，不能把块首当成行首。
    public static func lastCompleteLineBoundary(path: String, limit: Int64? = nil,
                                                acceptFinalJSON: Bool = false) -> Int64? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let end = try? fh.seekToEnd() else { return nil }
        let size = limit ?? Int64(end)
        guard size >= 0, size <= Int64(end) else { return nil }
        var cursor = size
        while cursor > 0 {
            let count = min(Int64(64 << 10), cursor)
            cursor -= count
            guard (try? fh.seek(toOffset: UInt64(cursor))) != nil,
                  let data = try? fh.read(upToCount: Int(count)), data.count == count else { return nil }
            let boundary = data.lastIndex(of: 0x0a).map { cursor + Int64($0 - data.startIndex + 1) }
            if boundary == nil, cursor > 0 { continue }
            let pos = boundary ?? 0
            // 已闭合但没有尾换行的 JSON 也应计入；残缺记录留到下次补齐。
            if acceptFinalJSON, size > pos, size - pos <= 4 << 20,
               (try? fh.seek(toOffset: UInt64(pos))) != nil,
               let tail = try? fh.read(upToCount: Int(size - pos)), tail.count == size - pos,
               (try? JSONSerialization.jsonObject(with: tail)) is [String: Any] {
                return size
            }
            return pos
        }
        return 0
    }

    public func forEachLine(_ body: (String) -> Void) {
        forEachLine(where: nil, body)
    }

    /// 字节级谓词过滤：先在原始字节上判断这行是否值得解码，再做 UTF-8 解码。
    /// 日志里绝大多数行与统计无关（实测 codex 552MB 文件里 88% 的行不含 token_count），
    /// 旧写法对每一行都 `String(decoding:)`，等于为这些行白付一次分配 + UTF-8 校验。
    /// 谓词必须在字节层（ASCII 关键字不会与 UTF-8 多字节序列误匹配），返回 false 的行直接跳过。
    public func forEachLine(where keep: ((UnsafeRawBufferPointer) -> Bool)?, _ body: (String) -> Void) {
        while true {
            // 关键：read(upToCount:) 返回的 Data 是自动释放对象，必须和解析一起放进
            // autoreleasepool，否则整份日志的块会在池里累积（实测 1.4GB 文件 → 1.5GB 内存，
            // 修正后仅 8MB）。
            let finished: Bool = autoreleasepool {
                let want = remaining >= 0 ? Int(min(Int64(chunkSize), remaining)) : chunkSize
                guard want > 0 else { return true }
                let chunk: Data
                do {
                    guard let data = try handle.read(upToCount: want), !data.isEmpty else {
                        if remaining > 0 { readSucceeded = false }
                        return true
                    }
                    chunk = data
                } catch {
                    readSucceeded = false
                    return true
                }
                endedOnNewline = chunk.last == delim
                if remaining > 0 { remaining -= Int64(chunk.count) }
                buffer.append(chunk)
                flush(complete: false, where: keep, body)
                return false
            }
            if finished { break }
        }
        autoreleasepool {
            flush(complete: true, where: keep, body)
        }
        try? handle.close()
    }

    /// buffer 里「已消费到」的位置。每次 flush 从这里开始扫，而不是从头，
    /// 否则延迟压缩会让已吐出的行在下一块到来时被重复吐一遍。
    private var consumed = 0

    private func flush(complete: Bool, where keep: ((UnsafeRawBufferPointer) -> Bool)?, _ body: (String) -> Void) {
        let base = buffer.startIndex
        var start = base + consumed
        if skippingOversizedLine {
            if let idx = buffer[start...].firstIndex(of: delim) {
                start = buffer.index(after: idx)
                skippingOversizedLine = false
            } else {
                buffer.removeAll(keepingCapacity: false)
                consumed = 0
                return
            }
        }
        while let idx = buffer[start...].firstIndex(of: delim) {
            let line = buffer[start..<idx]
            if !line.isEmpty, line.count <= maxLineBytes {
                emit(line, where: keep, body)
            }
            start = buffer.index(after: idx)
        }
        if !complete, start == base + consumed, buffer.count - consumed > maxLineBytes {
            // 尚未遇到换行且已超上限：进入跳过模式直到遇到下一个换行，避免截断残片污染下一行
            skippingOversizedLine = true
            buffer.removeAll(keepingCapacity: false)
            consumed = 0
            return
        }
        if complete {
            if start < buffer.endIndex {
                let line = buffer[start...]
                if !line.isEmpty, line.count <= maxLineBytes { emit(line, where: keep, body) }
            }
            buffer = Data()
            consumed = 0
        } else {
            consumed = start - base
            // 只在已消费部分超过一半时整体前移：
            // 旧写法每块都 `Data(buffer[start...])`，解析 2.3GB 文件约 2.3GB 无谓 memcpy；
            // 改成按需压缩后，单次拷贝量减半，且半行（超长行）仍能继续累积。
            if consumed >= buffer.count / 2 {
                buffer.removeSubrange(buffer.startIndex..<(base + consumed))
                consumed = 0
            }
        }
    }

    private func emit(_ line: Data, where keep: ((UnsafeRawBufferPointer) -> Bool)?, _ body: (String) -> Void) {
        if let keep {
            let wanted = line.withUnsafeBytes { keep($0) }
            guard wanted else { return }
        }
        body(String(decoding: line, as: UTF8.self))
    }
}

public enum Zstd {
    public static func zstdPath() -> String? {
        #if os(Windows)
        // Windows 依赖 PATH 解析 zstd.exe（CreateProcess 会搜索 PATH）
        return "zstd.exe"
        #else
        #if os(Linux)
        let candidates = ["/usr/bin/zstd", "/usr/local/bin/zstd"]
        #else
        let candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
        #endif
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        return nil
        #endif
    }

    static let frameMagic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]

    /// zstd 流式写入会把每次 flush 存成一个独立帧（同一文件内多帧拼接）。
    /// 这里返回「最后一个帧的起始偏移」——从它之前的内容都已完整落盘，可安全增量解析。
    public static func lastFrameStart(path: String) -> Int64? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd() else { return nil }
        guard size > 0 else { return nil }
        // 只需找到「最后一个帧起点」，扫尾部 4MB 足够（活跃日志可达数 MB，全读没有必要）
        let window: UInt64 = 4 * 1024 * 1024
        let start: UInt64 = size > window ? size - window : 0
        do { try fh.seek(toOffset: start) } catch { return nil }
        guard let data = try? fh.readToEnd(), !data.isEmpty else { return nil }
        // 原地扫魔数：不复制成 [UInt8]（旧写法在 4MB 窗口上多分配一份）
        var last: Int64 = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            var i = 0
            while i + 4 <= n {
                if base[i] == 0x28, base[i+1] == 0xB5, base[i+2] == 0x2F, base[i+3] == 0xFD {
                    last = Int64(start) + Int64(i)
                    i += 4
                } else {
                    i += 1
                }
            }
        }
        return last
    }

    /// 从尾部窗口定位候选帧，包含最后一个结构完整的帧，避免漏看 turn/end。
    public static func decompressTailFrames(path: String, window: Int64 = 512 * 1024) -> Data? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return nil }
        let start: UInt64 = size > UInt64(window) ? size - UInt64(window) : 0
        do { try fh.seek(toOffset: start) } catch { return nil }
        guard let chunk = try? fh.readToEnd(), !chunk.isEmpty else { return nil }
        var positions: [Int] = []
        chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            var i = 0
            while i + 4 <= n {
                if base[i] == 0x28, base[i+1] == 0xB5, base[i+2] == 0x2F, base[i+3] == 0xFD {
                    positions.append(i); i += 4
                } else { i += 1 }
            }
        }
        for index in positions.prefix(4) {
            let begin = Int64(start) + Int64(index)
            if let end = completeFrameEnd(path: path, from: begin, through: Int64(size)), end > begin,
               let decoded = decompressRange(path: path, from: begin, to: end) { return decoded }
        }
        return nil
    }

    /// 解压 [offset, boundary) 区间（即新追加且已完整的帧）
    public static func decompressRange(path: String, from offset: Int64, to boundary: Int64) -> Data? {
        guard boundary > offset, zstdPath() != nil else { return nil }
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let len = Int(boundary - offset)
        guard len > 0 else { return nil }
        do { try fh.seek(toOffset: UInt64(offset)) } catch { return nil }
        // 只读需要的字节数（readToEnd 会把整个尾部读进内存）
        guard let chunk = try? fh.read(upToCount: len), chunk.count == len else { return nil }
        let tail = chunk
        // 写临时文件交给 zstd 解压（进程方式最稳，支持多帧拼接）
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("tm-zstd-\(UUID().uuidString).zst")
        do {
            try tail.write(to: tmp)
        } catch { return nil }
        defer { try? FileManager.default.removeItem(at: tmp) }
        return decompress(path: tmp.path)
    }

    /// 通过管道流式解压，避免把完整会话明文写入临时目录。
    /// 只有进程和读取均成功后，调用方才能提交本次统计。
    @discardableResult
    public static func forEachDecompressedLine(path: String, handler: (String) -> Void) -> Bool {
        forEachDecompressedLine(path: path, where: nil, handler)
    }

    @discardableResult
    public static func forEachDecompressedLine(path: String,
                                               where keep: ((UnsafeRawBufferPointer) -> Bool)?,
                                               _ handler: (String) -> Void) -> Bool {
        stream(path: path, where: keep, handler) != nil
    }

    /// 成功返回是否以换行结尾。失败时必须丢弃 handler 已收到的部分结果。
    static func stream(path: String, where keep: ((UnsafeRawBufferPointer) -> Bool)?,
                       _ handler: (String) -> Void) -> Bool? {
        guard let zstd = zstdPath() else { return nil }
        let pipe = Pipe()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: zstd)
        p.arguments = ["-dc", path]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let reader = LineReader(handle: pipe.fileHandleForReading)
        reader.forEachLine(where: keep, handler)
        let status = waitForExit(p)
        guard reader.readSucceeded, status == 0 else { return nil }
        return reader.endedOnNewline
    }

    public static func decompress(path: String) -> Data? {
        guard let zstd = zstdPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: zstd)
        p.arguments = ["-dc", path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let status = waitForExit(p)
            return status == 0 ? data : nil
        } catch {
            return nil
        }
    }

    /// 只读取解压结果开头（最多到第一行或 maxBytes），读完即结束 zstd 进程。
    /// 用于实时会话卡片解析日志首行的 cwd，避免为 30MB+ 会话完整解压。
    public static func decompressHead(path: String, maxBytes: Int = 512 * 1024) -> Data? {
        guard maxBytes > 0, let zstd = zstdPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: zstd)
        p.arguments = ["-dc", path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let fh = out.fileHandleForReading
        var data = Data()
        while data.count < maxBytes {
            let want = min(16 * 1024, maxBytes - data.count)
            let chunk: Data?
            do { chunk = try fh.read(upToCount: want) } catch { chunk = nil }
            guard let chunk, !chunk.isEmpty else { break }
            data.append(chunk)
            if data.contains(0x0A) { break }
        }
        try? fh.close()
        if p.isRunning { p.terminate() }
        _ = waitForExit(p)
        return data.isEmpty ? nil : data
    }

    /// 等 zstd 子进程退出并返回 terminationStatus。
    /// 不能用 `Process.waitUntilExit()`：读完管道 EOF 之后（子进程其实已经退出）它还会空等
    /// 约 60ms —— 实测 `zstd -dc` 本身只花 5ms，poll 掉的是整个尾部分析循环的 8 成时间。
    /// 轮询 isRunning 直到退出只要 ~1ms，语义一样（stdout 已读到 EOF，没有死锁风险）。
    static func waitForExit(_ p: Process) -> Int32 {
        while p.isRunning { usleep(500) }
        return p.terminationStatus
    }
}

extension LineReader {
    /// 把整块 Data 按行切开（用于已解压的小文件）
    public static func split(_ data: Data) -> [String] {
        var out: [String] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let buf = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: raw.count)
            var start = 0
            for i in 0..<buf.count {
                if buf[i] == 0x0A {
                    if i > start { out.append(String(decoding: buf[start..<i], as: UTF8.self)) }
                    start = i + 1
                }
            }
            if start < buf.count { out.append(String(decoding: buf[start..<buf.count], as: UTF8.self)) }
        }
        return out
    }
}

public enum JSONUtil {
    /// 字节级「包含」判断，配合 LineReader.forEachLine(where:) 做解码前过滤。
    /// needle 必须是 ASCII（UTF-8 里 ASCII 字节不会出现在多字节序列内部，不会误匹配）。
    public static func bytesContain(_ buf: UnsafeRawBufferPointer, _ needle: StaticString) -> Bool {
        let n = needle.utf8CodeUnitCount
        guard n > 0, buf.count >= n, let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return false
        }
        let first = needle.utf8Start[0]
        let last = base + buf.count - n
        var p = base
        while p <= last {
            if p.pointee == first {
                var ok = true
                var k = 1
                while k < n {
                    if p[k] != needle.utf8Start[k] { ok = false; break }
                    k += 1
                }
                if ok { return true }
            }
            p += 1
        }
        return false
    }

    public static func object(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func dict(_ o: [String: Any], _ key: String) -> [String: Any]? {
        o[key] as? [String: Any]
    }

    public static func int(_ o: [String: Any], _ key: String) -> Int64 {
        switch o[key] {
        case let n as NSNumber: return n.int64Value
        case let s as String: return Int64(s) ?? 0
        default: return 0
        }
    }

    public static func intOrNil(_ o: [String: Any], _ key: String) -> Int64? {
        switch o[key] {
        case let n as NSNumber: return n.int64Value
        case let s as String: return Int64(s)
        default: return nil
        }
    }

    public static func string(_ o: [String: Any], _ key: String) -> String? {
        o[key] as? String
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let lock = NSLock()

    public static func date(_ o: [String: Any], _ key: String) -> Date? {
        guard let s = o[key] as? String else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }

    public static func dateFromMillis(_ ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }
}
