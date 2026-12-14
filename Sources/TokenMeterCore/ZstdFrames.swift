import Foundation

extension Zstd {
    /// RFC 8878 §3.1。沿帧头和块长度走到最后一个完整帧。
    /// 魔数会出现在压缩载荷内，不能用最后一次出现的位置判断上个帧是否完整。
    /// 这里只检查结构和长度，内容及校验和交给 zstd 验证。
    static func completeFrameEnd(path: String, from start: Int64, through limit: Int64) -> Int64? {
        guard start >= 0, limit >= start, let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var cursor = start
        var base: Int64 = -1
        var buffer = Data()
        enum ParseError: Error { case incomplete, invalid }
        func skip(_ n: Int64) throws {
            guard n <= limit - cursor else { throw ParseError.incomplete }
            cursor += n
        }
        func read(_ n: Int) throws -> Int64 {
            guard Int64(n) <= limit - cursor else { throw ParseError.incomplete }
            if base < 0 || cursor - base + Int64(n) > buffer.count {
                try file.seek(toOffset: UInt64(cursor))
                let len = Int(min(limit - cursor, 64 << 10))
                guard let bytes = try file.read(upToCount: len), bytes.count >= n else { throw ParseError.invalid }
                buffer = bytes
                base = cursor
            }
            let offset = buffer.startIndex + Int(cursor - base)
            var value: Int64 = 0
            for i in 0..<n { value |= Int64(buffer[offset + i]) << (8 * i) }
            cursor += Int64(n)
            return value
        }

        var end = start
        do {
            while cursor < limit {
                let magic = try read(4)
                if (0x184D2A50...0x184D2A5F).contains(magic) {
                    try skip(read(4))
                } else {
                    guard magic == 0xFD2FB528 else { throw ParseError.invalid }
                    let header = try read(1)
                    guard header & 8 == 0 else { throw ParseError.invalid }
                    let single = header & 32 != 0
                    let dict: [Int64] = [0, 1, 2, 4]
                    let contentSize: [Int64] = [single ? 1 : 0, 2, 4, 8]
                    try skip((single ? 0 : 1) + dict[Int(header & 3)] + contentSize[Int(header >> 6)])
                    while true {
                        let block = try read(3)
                        let type = (block >> 1) & 3
                        guard type != 3, block >> 3 <= 128 << 10 else { throw ParseError.invalid }
                        try skip(type == 1 ? 1 : block >> 3)
                        if block & 1 != 0 { break }
                    }
                    if header & 4 != 0 { try skip(4) }
                }
                end = cursor
            }
        } catch ParseError.incomplete {
            return end
        } catch {
            return nil
        }
        return end
    }

    /// 只将已确认的压缩字节交给解码器。写入方还可以继续追加，偏移与已计量内容始终一致。
    static func streamFrames(path: String, from start: Int64, to end: Int64,
                             where keep: @escaping (UnsafeRawBufferPointer) -> Bool,
                             _ handler: (String) -> Void) -> Bool? {
        guard end > start, let source = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? source.close() }
        let fm = FileManager.default
        let slice = fm.temporaryDirectory.appendingPathComponent("tm-range-\(UUID().uuidString).zst")
        guard fm.createFile(atPath: slice.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        defer { try? fm.removeItem(at: slice) }
        do {
            let out = try FileHandle(forWritingTo: slice)
            defer { try? out.close() }
            try source.seek(toOffset: UInt64(start))
            var left = end - start
            while left > 0 {
                guard let data = try source.read(upToCount: Int(min(left, 1 << 20))), !data.isEmpty else { return nil }
                try out.write(contentsOf: data)
                left -= Int64(data.count)
            }
        } catch { return nil }
        return stream(path: slice.path, where: keep, handler)
    }
}
