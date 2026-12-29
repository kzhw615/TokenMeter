#if os(macOS)
import Foundation

/// FSEvents 目录监听：harness 日志目录有写入时触发回调（替代高频轮询 stat）
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onEvent: () -> Void
    private let hermesRoot: String

    init(paths: [String], hermesRoot: String = "", latency: TimeInterval = 3, onEvent: @escaping () -> Void) {
        self.onEvent = onEvent
        self.paths = paths
        self.hermesRoot = hermesRoot
        self.latency = latency
    }

    private let paths: [String]
    private let latency: TimeInterval
    private var watched: [String] = []

    /// 首次使用某个工具可能晚于 App 启动。只在根目录集合发生变化时重建监听。
    @discardableResult
    func startIfPathsChanged() -> Bool {
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
        guard existing != watched else { return false }
        stop()
        guard !existing.isEmpty else { return true }
        let cfPaths = existing as CFArray
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            if !watcher.hermesRoot.isEmpty,
               let arr = unsafeBitCast(eventPaths, to: CFArray.self) as? [String],
               numEvents > 0 {
                // ~/.hermes 下有十万级无关文件：只放行 state.db* 或 profiles/ 下的事件，避免误刷新
                let relevant = arr.contains { p in
                    if !p.hasPrefix(watcher.hermesRoot) { return true }
                    return p.contains("state.db") || p.contains("/profiles")
                }
                guard relevant else { return }
            }
            watcher.onEvent()
        }
        guard let s = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &ctx,
            cfPaths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes)
        ) else { return false }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        guard FSEventStreamStart(s) else { stop(); return false }
        watched = existing
        return true
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
        watched = []
    }
}
#endif
