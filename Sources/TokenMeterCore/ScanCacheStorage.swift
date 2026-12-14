import Foundation
#if os(macOS)
import Darwin
#endif

/// 保留 v9 的主文件。用一个有界的差量文件记录变动，压实后旧差量因主文件指纹不符自动失效。
struct CacheDiskState: Sendable {
    struct Stamp: Codable, Equatable, Sendable {
        var inode: UInt64
        var size: Int64
        var modified: Double

        init?(_ url: URL) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber, let modified = attrs[.modificationDate] as? Date
            else { return nil }
            self.inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            self.size = size.int64Value
            self.modified = modified.timeIntervalSince1970
        }
    }

    var base: Stamp?
    var delta: Stamp?
    var models: [String: String]
    var root: URL

    func isCurrent(at url: URL) -> Bool {
        root == url && base == Stamp(url) && delta == Stamp(url.appendingPathExtension("changes"))
    }
}

private struct CacheDelta: Codable {
    var base: CacheDiskState.Stamp
    var timeZone: String?
    var entries: [String: ScanCache.Entry] = [:]
    var removed = Set<String>()
    var models: [String: String] = [:]
    var removedModels = Set<String>()
}

extension ScanCache {
    /// CLI 与 App 共用同一把文件锁。锁只覆盖快照的读写，不覆盖日志扫描。
    private static func withCacheLock<T>(at url: URL, exclusive: Bool, _ action: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(macOS)
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(fd) }
        guard flock(fd, exclusive ? LOCK_EX : LOCK_SH) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(fd, LOCK_UN) }
        #endif
        return try action()
    }

    public static func load(reusing cached: ScanCache? = nil) -> ScanCache {
        load(at: url, reusing: cached)
    }

    static func load(at file: URL, reusing cached: ScanCache? = nil) -> ScanCache {
        (try? withCacheLock(at: file, exclusive: false) {
            if let cached, !cached.dirty, cached.timeZone == TimeZone.current.identifier,
               cached.diskState?.isCurrent(at: file) == true {
                return cached
            }
            return readSnapshot(file)
        }) ?? ScanCache()
    }

    private static func readDelta(_ url: URL, base: CacheDiskState.Stamp) -> CacheDelta {
        if let data = try? Data(contentsOf: url),
           let delta = try? JSONDecoder().decode(CacheDelta.self, from: data), delta.base == base {
            return delta
        }
        return CacheDelta(base: base)
    }

    private static func readSnapshot(_ file: URL) -> ScanCache {
        guard let base = CacheDiskState.Stamp(file),
              let data = try? Data(contentsOf: file),
              var result = try? JSONDecoder().decode(ScanCache.self, from: data),
              result.version == 9 else { return ScanCache() }
        let sidecar = file.appendingPathExtension("changes")
        let delta = readDelta(sidecar, base: base)
        // 未记录时区的旧 v9 沿用首次读取时的本机时区，下一次保存主文件或差量时补齐。
        let currentZone = TimeZone.current.identifier
        if let stored = result.timeZone ?? delta.timeZone, stored != currentZone { return ScanCache() }
        result.timeZone = currentZone
        for p in delta.removed { result.entries.removeValue(forKey: p) }
        result.entries.merge(delta.entries) { _, new in new }
        var models = result.threadModels ?? [:]
        for key in delta.removedModels { models.removeValue(forKey: key) }
        models.merge(delta.models) { _, new in new }
        result.threadModels = models
        result.diskState = CacheDiskState(base: base, delta: .init(sidecar), models: models, root: file)
        return result
    }

    /// 首次写入和压实才编码全表。失败时保留脏标记供下一轮重试。
    @discardableResult
    public mutating func save() -> Bool {
        do { try save(at: Self.url); return true }
        catch { return false }
    }

    mutating func save(at file: URL, compactAfter: Int? = nil) throws {
        guard timeZone == nil || timeZone == TimeZone.current.identifier else { throw CocoaError(.fileWriteUnknown) }
        timeZone = TimeZone.current.identifier
        if let state = diskState, state.root == file, !dirty, changedPaths.isEmpty,
           state.models == (threadModels ?? [:]), state.isCurrent(at: file) { return }
        try Self.withCacheLock(at: file, exclusive: true) {
            let sidecar = file.appendingPathExtension("changes")
            let previousModels = diskState?.models ?? [:]
            var localModels = threadModels ?? [:]
            // 另一个进程先提交了快照。只合并本次触碰的路径，过时的结果不覆盖新指纹。
            if diskState?.isCurrent(at: file) != true, CacheDiskState.Stamp(file) != nil {
                var newer = Self.readSnapshot(file)
                if newer.diskState != nil {
                    var paths = changedPaths
                    if diskState == nil { paths.formUnion(entries.keys) }
                    for path in paths {
                        if let entry = entries[path] {
                            if let other = newer.entries[path] {
                                if other.mtime > entry.mtime || (other.mtime == entry.mtime && other.size > entry.size) { continue }
                                if other.mtime == entry.mtime, other.size == entry.size {
                                    if (other.parserRevision ?? 0) > (entry.parserRevision ?? 0) { continue }
                                    if other.parserRevision == entry.parserRevision,
                                       let known = other.lastModel, known != "unknown",
                                       entry.lastModel == "unknown" { continue }
                                }
                            } else if path.hasPrefix("/"), !FileManager.default.fileExists(atPath: path) {
                                continue
                            }
                            newer.put(entry, for: path)
                        } else if !FileManager.default.fileExists(atPath: path) {
                            newer.dropEntry(path: path)
                        }
                    }
                    var shared = newer.threadModels ?? [:]
                    for (key, value) in localModels where previousModels[key] != value && shared[key] == previousModels[key] {
                        shared[key] = value
                    }
                    for (key, value) in previousModels where localModels[key] == nil && shared[key] == value {
                        shared.removeValue(forKey: key)
                    }
                    newer.threadModels = shared
                    newer.sessionPaths = sessionPaths
                    localModels = shared
                    self = newer
                }
            }
            let encoder = JSONEncoder()
            var compact = true
            if let state = diskState, let base = state.base, state.root == file, base == CacheDiskState.Stamp(file) {
                var patch = Self.readDelta(sidecar, base: base)
                patch.timeZone = timeZone
                for path in changedPaths {
                    patch.entries[path] = entries[path]
                    if entries[path] == nil { patch.removed.insert(path) }
                    else { patch.removed.remove(path) }
                }
                if localModels != state.models {
                    for (key, value) in localModels where state.models[key] != value {
                        patch.models[key] = value
                        patch.removedModels.remove(key)
                    }
                    for key in state.models.keys where localModels[key] == nil {
                        patch.models.removeValue(forKey: key)
                        patch.removedModels.insert(key)
                    }
                }
                let data = try encoder.encode(patch)
                if data.count <= (compactAfter ?? max(512 << 10, Int(base.size / 5))) {
                    try data.write(to: sidecar, options: .atomic)
                    compact = false
                }
            }
            if compact {
                try encoder.encode(self).write(to: file, options: .atomic)
                try? FileManager.default.removeItem(at: sidecar)
            }
            diskState = CacheDiskState(base: .init(file), delta: .init(sidecar), models: localModels, root: file)
            changedPaths.removeAll(keepingCapacity: false)
            dirty = false
        }
    }
}
